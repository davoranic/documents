//  OfflineCopy.swift
//  Keeping a read-only copy of each document a window shows, and showing it
//  when the document cannot be loaded.
//
//  After a document has loaded, its frame is saved as a web archive — unless
//  the copy already kept is of the same version, read from the address of the
//  frame that holds the document. When the document then fails to load, as
//  with no connection, the copy is laid over the page, with its own scripts
//  switched off, and the bar says it is an offline copy and when it was saved.
//
//  Nothing here changes the page being read. The canvases' pictures are read,
//  not replaced, and nothing is written into the page, since a Claude
//  document can be a live one whose every change is saved to the account.

import AppKit
import Network
import WebKit
import DocumentsCore

/// Whether this Mac has a way onto the network, as the system last said.
@MainActor
enum Connection {
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            Task { @MainActor in Connection.up = up }
        }
        monitor.start(queue: .main)
        return monitor
    }()
    private static var up = true

    /// Whether the Mac is plainly offline. `DOCUMENTS_NO_NETWORK=1` makes a
    /// test run behave as if it were, and sends its pages to a proxy that is
    /// not there, so nothing loads.
    static var offline: Bool {
        _ = monitor
        return testingWithNoNetwork || !up
    }

    static let testingWithNoNetwork = ProcessInfo.processInfo.environment["DOCUMENTS_NO_NETWORK"] == "1"

    /// For a test run with no network: every page the documents load goes to
    /// a proxy that does not answer.
    static func cutOffForTesting(_ store: WKWebsiteDataStore) {
        guard testingWithNoNetwork else { return }
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: nowhere)]
    }
}

/// One document window's offline copy.
@MainActor
final class OfflineKeeper {
    static let frameMessage = "documentsFrame"

    /// Reports, from every frame, the address of a frame holding a document.
    private static let frameWatcher = WKUserScript(source: """
        (function () {
          if (location.hostname.endsWith('.frame.claudeusercontent.com') && location.pathname.startsWith('/_f/')) {
            window.webkit.messageHandlers.\(frameMessage).postMessage(location.href);
          }
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// Reads what each canvas has drawn, as a picture. Changes nothing.
    private static let readDrawings = """
        return [...document.querySelectorAll('canvas')].map(c => {
          try { return c.width * c.height > 0 ? c.toDataURL('image/png') : null } catch (e) { return null }
        });
        """

    private let link: String
    private let copies: OfflineCopies
    private weak var web: WKWebView?
    private weak var host: NSView?
    private let bar: DocumentBarModel
    private var frame: WKFrameInfo?
    private var frameAddress: String?
    private var saving: Task<Void, Never>?
    private var shownCopy: WKWebView?
    private let refuser = Refuser()
    private var watcher: PageMessages?

    var isShowing: Bool { shownCopy != nil }
    var shownView: WKWebView? { shownCopy }
    /// Called once a copy has been put on show.
    var onShow: (() -> Void)?

    init(link: String, store: Store, web: WKWebView, host: NSView, bar: DocumentBarModel) {
        self.link = link
        self.copies = OfflineCopies(beside: store)
        self.web = web
        self.host = host
        self.bar = bar
        guard Links.isDocumentAddress(link) else { return }
        let watcher = PageMessages { [weak self] message in
            guard let self, let address = message.body as? String,
                  DocumentArchive.isDocumentFrame(address) else { return }
            self.frame = message.frameInfo
            self.frameAddress = address
        }
        self.watcher = watcher
        let content = web.configuration.userContentController
        content.add(watcher, contentWorld: .defaultClient, name: Self.frameMessage)
        content.addUserScript(Self.frameWatcher)
        Connection.cutOffForTesting(web.configuration.websiteDataStore)
    }

    // MARK: - Following the page

    /// The window is about to load its document. With no connection at all
    /// the copy is shown at once, rather than after the load gives up.
    func opening() {
        if Connection.offline { _ = show() }
    }

    /// Something new is arriving in the window: whatever it is replaces the copy.
    func committed() {
        saving?.cancel()
        frame = nil
        frameAddress = nil
        hide()
    }

    /// The window's page could not be loaded. The copy is shown in its place,
    /// if there is one. A load that was only stopped, or replaced by
    /// another, is not a failure.
    func failed(_ error: Error) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        _ = show()
    }

    /// The page has loaded: once it has settled, its document is saved,
    /// unless the copy already kept is of this same version.
    func loaded() {
        saving?.cancel()
        guard Defaults.keepsOfflineCopiesNow, Links.isDocumentAddress(link) else { return }
        saving = Task { @MainActor [weak self] in
            // Claude draws the document after the page says it has loaded.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    func close() {
        saving?.cancel()
        hide()
        web?.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.frameMessage, contentWorld: .defaultClient)
    }

    // MARK: - Saving

    private func save() async {
        guard let web, Links.pageKey(web.url?.absoluteString ?? "") == Links.pageKey(link) else { return }
        let version = frameAddress.flatMap(DocumentArchive.version(fromFrame:))
        if copies.isCurrent(link, version: version) {
            copies.touch(link)
            trace("offline copy is current (\(version ?? "-"))")
            return
        }
        var drawings: [String?] = []
        if let frame,
           let read = try? await web.callAsyncJavaScript(Self.readDrawings, in: frame, contentWorld: .defaultClient) as? [Any] {
            drawings = read.map { $0 as? String }
        }
        guard !Task.isCancelled, let whole = await archive(of: web) else { return }
        let had = copies.copy(of: link)
        do {
            if let document = DocumentArchive.documentFrame(in: whole) {
                let kept = try copies.save(document.archive, of: link,
                                           version: version ?? DocumentArchive.version(fromFrame: document.address),
                                           drawings: drawings)
                trace("offline copy saved: \(kept.bytes) bytes, version \(kept.version ?? "-")")
            } else if had == nil || had?.wholePage == true {
                // Claude's page has changed so that its document frame is not
                // found. The whole page is kept, but never over a copy of
                // the document alone, which is better.
                let kept = try copies.save(whole, of: link, version: nil, wholePage: true)
                trace("offline copy saved as the whole page: \(kept.bytes) bytes")
            } else {
                trace("offline copy kept: no document frame found this time")
            }
        } catch {
            trace("offline copy not saved: \(error.localizedDescription)")
        }
    }

    private func archive(of web: WKWebView) async -> Data? {
        await withCheckedContinuation { done in
            web.createWebArchiveData { result in
                done.resume(returning: try? result.get())
            }
        }
    }

    // MARK: - Showing

    /// Lays the copy over the page. Returns whether there was one to show.
    @discardableResult
    private func show() -> Bool {
        if shownCopy != nil { return true }
        guard Defaults.keepsOfflineCopiesNow, let host, let web,
              let copy = copies.copy(of: link), let archive = copies.archive(of: link) else { return false }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // A frozen picture: the document's own scripts would only try to
        // reach the network, and Claude's would wipe it.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let drawings = copies.drawings(of: link)
        if drawings.contains(where: { $0 != nil }),
           let json = try? JSONEncoder().encode(drawings) {
            configuration.userContentController.addUserScript(WKUserScript(source: """
                (function () {
                  const shots = \(String(decoding: json, as: UTF8.self));
                  document.querySelectorAll('canvas').forEach((c, i) => {
                    if (!shots[i]) return;
                    const r = c.getBoundingClientRect(), img = document.createElement('img');
                    img.src = shots[i];
                    img.className = c.className;
                    img.style.cssText = c.style.cssText;
                    img.style.width = (r.width || c.width) + 'px';
                    img.style.height = (r.height || c.height) + 'px';
                    c.replaceWith(img);
                  });
                })();
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let view = WKWebView(frame: host.bounds, configuration: configuration)
        view.autoresizingMask = [.width, .height]
        view.underPageBackgroundColor = .windowBackgroundColor
        view.allowsMagnification = true
        view.navigationDelegate = refuser
        refuser.loaded = false
        host.addSubview(view, positioned: .above, relativeTo: web)
        view.load(archive, mimeType: "application/x-webarchive", characterEncodingName: "utf-8",
                  baseURL: URL(string: "about:blank")!)
        shownCopy = view
        copies.touch(link)
        bar.offlineSaved = copy.saved
        onShow?()
        trace("offline copy shown, saved \(copy.saved)")
        return true
    }

    private func hide() {
        guard let view = shownCopy else { return }
        view.navigationDelegate = nil
        view.stopLoading()
        view.removeFromSuperview()
        shownCopy = nil
        bar.offlineSaved = nil
    }

    private func trace(_ said: String) {
        guard ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil else { return }
        FileHandle.standardError.write(Data((said + "\n").utf8))
    }
}

/// The copy loads once and goes nowhere: a link in it would only need the
/// connection there is not.
private final class Refuser: NSObject, WKNavigationDelegate {
    var loaded = false

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let first = !loaded && action.navigationType == .other
        if first, action.targetFrame?.isMainFrame ?? true { loaded = true }
        decisionHandler(first || !(action.targetFrame?.isMainFrame ?? true) ? .allow : .cancel)
    }
}
