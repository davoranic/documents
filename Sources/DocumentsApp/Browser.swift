//  Browser.swift
//  The shelf's document windows.
//
//  Each saved document opens in its own ordinary Mac window, drawn by the
//  system's own web engine (WebKit). Unnamed links are given their real name
//  by loading them out of sight and reading the page's title — the same rule
//  as the Rust document browser, which is a separate program; here it is part
//  of the one app, so there is no socket and no helper process.

import AppKit
import WebKit
import DocumentsCore

/// Document windows present themselves as Safari, the engine they actually use,
/// so sites treat them like a normal browser.
private let safariUserAgent = """
Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 \
(KHTML, like Gecko) Version/18.0 Safari/605.1.15
"""

/// Height of Claude's own navigation at the top of a document page (its title,
/// the account, Start chat, Share). A document window is for reading the
/// document, so the page is shifted up by this much to keep that bar out of
/// view. Switched off in Settings, or with ⌘⇧B.
private let claudeBarHeight: CGFloat = 45

@MainActor
final class BrowserController: NSObject {
    private var open: [DocumentWindowController] = []
    /// Documents that have been made and placed but not yet shown. They are
    /// held back until the shelf has made room for them: see
    /// `AppDelegate.documentsOpen` for the order.
    private var waiting: [DocumentWindowController] = []
    private var lookups: [URL: WKWebView] = [:]
    private var lookupWatchers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private let store: Store
    /// Called whenever the number of open document windows changes.
    var countChanged: ((Int) -> Void)?
    /// The screen the shelf is on. Documents open beside the shelf, on that
    /// same screen, however many screens there are and wherever the keyboard's
    /// focus happens to be.
    var shelfScreen: (() -> NSScreen?)?
    /// Where the shelf will be standing once it has stepped aside. A document
    /// takes the room this leaves, so it has to be the place the shelf is
    /// actually going, not the corner it would go to by default.
    var shelfCorner: (() -> NSRect?)?
    /// The Documents button in a document's toolbar was pressed.
    var shelfAsked: ((NSWindow) -> Void)?

    /// Where the document opened last stands, or is about to.
    var newestFrame: NSRect? { open.last?.window?.frame }

    init(store: Store) {
        self.store = store
    }

    var count: Int { open.count }

    /// Shows a document, bringing its window forward if it is already up.
    func open(_ url: String) {
        guard Links.valid(url), let address = URL(string: url) else { return }
        if Defaults.opensInWebBrowserNow {
            NSWorkspace.shared.open(address)
            return
        }
        let key = Links.pageKey(url)
        if let already = open.first(where: { Links.pageKey($0.link) == key }) {
            already.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = DocumentWindowController(address: address, link: url, store: store)
        controller.shelfAsked = { [weak self] window in self?.shelfAsked?(window) }
        controller.closed = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.open.removeAll { $0 === controller }
            self.countChanged?(self.open.count)
        }
        open.append(controller)
        waiting.append(controller)
        // In this order: the window is given its size and place, the page is
        // started at that size, and only then does anything move.
        controller.place(besideOthers: open.count - 1,
                         on: shelfScreen?() ?? NSScreen.screens.first,
                         clearing: shelfCorner?())
        controller.beginLoading()
        // The shelf is told, and shows this document when it is ready for it.
        countChanged?(open.count)
    }

    /// Shows the documents that have been waiting for room to be made.
    func showWaiting() {
        guard !waiting.isEmpty else { return }
        let ready = waiting
        waiting.removeAll()
        for controller in ready { controller.appear() }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Tells every open document window that the setting changed.
    func siteNavigationSettingChanged() {
        for controller in open { controller.siteNavigationSettingChanged() }
    }

    func closeAll() {
        for controller in open { controller.close() }
        open.removeAll()
        waiting.removeAll()
        countChanged?(0)
    }

    /// Finds a link's real name out of sight, and writes it to the shelf if the
    /// link has none yet.
    func lookUpName(of url: String) {
        guard Links.valid(url), let address = URL(string: url) else { return }
        guard (try? store.title(forURL: url)) == "" else { return }
        guard lookups[address] == nil else { return }

        // A lookup happens out of sight, for any link another program saves.
        // Only a Claude document is read with the reader's sign-ins, which it
        // needs to show its name; any other page is loaded as a stranger
        // would see it, with no cookies kept or sent.
        let trusted = Links.isDocumentAddress(url)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768),
                            configuration: .documentConfiguration(signedIn: trusted))
        web.customUserAgent = safariUserAgent
        lookups[address] = web
        let watcher = web.observe(\.title, options: [.new]) { [weak self] web, _ in
            guard let title = web.title, let name = Links.docName(fromPageTitle: title) else { return }
            Task { @MainActor in
                _ = try? self?.store.nameIfUntitled(url: url, title: name)
                self?.endLookup(address)
            }
        }
        lookupWatchers[ObjectIdentifier(web)] = watcher
        web.load(URLRequest(url: address))
        // A lookup that has not found a name in twenty seconds is given up on.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.endLookup(address)
        }
    }

    private func endLookup(_ address: URL) {
        guard let web = lookups.removeValue(forKey: address) else { return }
        lookupWatchers.removeValue(forKey: ObjectIdentifier(web))?.invalidate()
        web.stopLoading()
    }
}

extension WKWebViewConfiguration {
    /// One shared store of cookies and sign-ins for every document window, so
    /// signing in to a site once is enough.
    static func documentConfiguration(signedIn: Bool = true) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = signedIn ? .default() : .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        return configuration
    }
}

/// One window showing a saved document.
@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    let link: String
    private let address: URL
    private let store: Store
    private let web: WKWebView
    private let page = NSView()
    private var titleWatcher: NSKeyValueObservation?
    private var progressWatcher: NSKeyValueObservation?
    private let progress = NSProgressIndicator()
    /// Whether this page is one that carries the site's own navigation.
    private var onDocument = false
    /// Set once the window has begun fading out, so it is let go the second time.
    private var leaving = false
    private var loading = false
    var closed: (() -> Void)?
    /// The Documents button was pressed in this window.
    var shelfAsked: ((NSWindow) -> Void)?

    init(address: URL, link: String, store: Store) {
        self.link = link
        self.address = address
        self.store = store
        self.web = WKWebView(frame: .zero, configuration: .documentConfiguration())

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 820),
            // Deliberately not `.fullSizeContentView`. With it, the content
            // view runs up behind the title bar, and the web engine answers by
            // insetting the page to keep it clear of the bar — an inset it
            // works out from the window, so it moves whenever the view moves.
            // The page then cannot be shifted at all: whatever is done to the
            // view, the page lands just under the toolbar. Without it, the
            // content view starts below the title bar, the inset is nothing,
            // and the page sits where the view is put.
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.title = Links.displayName(Document(id: 0, url: link, title: "", createdAt: 0))
        window.isReleasedWhenClosed = false
        // Each document gets its own window, stepped down and across from the
        // last. Letting these become tabs of one another would put a tab bar
        // above a page that is already laid out, moving it down as it appears.
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 360, height: 300)
        super.init(window: window)

        window.delegate = self
        window.toolbar = makeToolbar()
        window.toolbarStyle = .unified

        web.customUserAgent = safariUserAgent
        // What shows while a page has yet to paint. Without this a window
        // fading in is briefly a white rectangle, whatever the page looks like.
        web.underPageBackgroundColor = .windowBackgroundColor
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.navigationDelegate = self
        web.uiDelegate = self
        web.autoresizingMask = [.width, .height]

        // The page is drawn taller than this view when the site's bar is being
        // kept out of sight, and a view does not hold its children inside
        // itself here unless it is told to.
        page.clipsToBounds = true
        page.addSubview(web)
        window.contentView = page
        // Whether this address is a document is known before anything is
        // drawn, so the page is lifted into place for its very first layout
        // rather than jumping up once its title has been read.
        onDocument = Links.isDocumentAddress(link)
        layOutPage()

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            progress.topAnchor.constraint(equalTo: page.topAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
        ])

        titleWatcher = web.observe(\.title, options: [.new]) { [weak self] web, _ in
            Task { @MainActor in self?.nameChanged(web.title) }
        }
        progressWatcher = web.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
            Task { @MainActor in
                guard let self else { return }
                self.progress.doubleValue = web.estimatedProgress
                self.progress.isHidden = web.estimatedProgress >= 1 || !web.isLoading
            }
        }

    }

    /// Starts the page, once the window is the size and place it will keep. A
    /// page that starts loading into one size and is then given another lays
    /// itself out twice, and the second time its content visibly slides across
    /// the window. So this waits for `place(besideOthers:on:)`.
    func beginLoading() {
        guard !loading else { return }
        loading = true
        web.load(URLRequest(url: address))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Arriving and leaving

    /// Comes up by fading, and by nothing else. The window holds a web page,
    /// and a web page laid out at one size and then shown at another moves its
    /// content across the window to suit — so the size it fades in at is the
    /// size it was given, unchanged. Only how much of it can be seen changes.
    func appear() {
        guard let window else {
            showWindow(nil)
            return
        }
        window.alphaValue = 0
        showWindow(nil)
        Motion.run(Motion.appearing) {
            window.animator().alphaValue = 1
        }
    }

    /// Fades out instead of blinking away. The shelf is told once this window
    /// has gone, not before, so the two do not move at the same time.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !leaving else { return true }
        leaving = true
        Motion.run(Motion.leaving, {
            sender.animator().alphaValue = 0
        }, then: { [weak self] in
            self?.close()
        })
        return false
    }

    // MARK: - Where a document opens

    /// Works out how much of the screen a document actually has, and takes it.
    ///
    /// The shelf stands in one corner, so what is left is an L. A window is
    /// not an L, so the two rectangles inside it are measured — the one beside
    /// the shelf and the one below it — and the larger is used. On a wide
    /// screen that is the tall space beside the shelf; on a short one it can
    /// be the wide space underneath.
    ///
    /// Nothing is left touching anything: the same gap is kept from the edges
    /// of the screen as between the document and the shelf, and each document
    /// after the first is stepped in from the last so they do not sit exactly
    /// on top of one another.
    func place(besideOthers others: Int, on screen: NSScreen?, clearing shelf: NSRect?) {
        guard let window, let screen else { return }
        let free = screen.visibleFrame.insetBy(dx: Tuck.gap, dy: Tuck.gap)
        var room = free
        if let shelf, shelf.intersects(free) {
            let beside = NSRect(x: free.minX, y: free.minY,
                                width: max(0, shelf.minX - Tuck.gap - free.minX),
                                height: free.height)
            let below = NSRect(x: free.minX, y: free.minY,
                               width: free.width,
                               height: max(0, shelf.minY - Tuck.gap - free.minY))
            room = beside.width * beside.height >= below.width * below.height ? beside : below
        }
        let step = CGFloat(others % 6) * Tuck.gap
        let frame = Screens.keeping(
            NSRect(x: room.minX + step,
                   y: room.minY,
                   width: max(640, room.width - step),
                   height: max(400, room.height - step)),
            within: screen)
        window.setFrame(frame, display: false)
        if ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
            let asked = screen.frame
            let landed = Screens.holding(window.frame)?.frame ?? .zero
            let said = "place room=\(room) shelf=\(shelf.map { "\($0)" } ?? "-") "
                + "got \(window.frame)" + (asked == landed ? " same screen\n" : " WRONG SCREEN\n")
            FileHandle.standardError.write(Data(said.utf8))
        }
    }

    // MARK: - The window's own toolbar

    private func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "document")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        return toolbar
    }

    @objc private func showShelf() {
        if let window { shelfAsked?(window) }
    }
    @objc private func goBack() { web.goBack() }
    @objc private func goForward() { web.goForward() }
    @objc private func reload() { web.reload() }
    @objc private func openInSafari() { NSWorkspace.shared.open(web.url ?? URL(string: link)!) }

    /// Follows the setting, which the View menu and Settings both change.
    func siteNavigationSettingChanged() {
        layOutPage()
    }

    private func layOutPage() {
        let bounds = page.bounds
        let shift = (Defaults.hidesSiteNavigationNow && onDocument) ? claudeBarHeight : 0
        // The page is made taller than the window and pinned to its bottom, so
        // its own top — the site's bar — sits above the window's top edge and
        // out of sight.
        //
        // A view's y is measured upwards from the bottom here. Lifting the page
        // is therefore a taller frame, not a negative y: a negative y would
        // hang the page below the window and cut off its foot instead, leaving
        // the bar exactly where it was.
        web.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height + shift)
        // `DOCUMENTS_TRACE=1` prints each decision, for checking this by hand.
        if ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
            let said = "page \(web.url?.absoluteString ?? "-") title=\(web.title ?? "-") "
                + "onDocument=\(onDocument) setting=\(Defaults.hidesSiteNavigationNow) shift=\(shift)\n"
            FileHandle.standardError.write(Data(said.utf8))
        }
    }

    func windowDidResize(_ notification: Notification) { layOutPage() }

    // MARK: - Naming the document

    /// Names the window from the page's own title, as soon as there is one.
    ///
    /// This deliberately does not move the page. A site changes its title
    /// several times while it loads — Claude's own pages are called "Claude
    /// Artifact" before they are called anything useful — and deciding where
    /// the page sits from a title that is still settling makes the content
    /// jump up and down as it loads. Where it sits is settled once, below.
    private func nameChanged(_ pageTitle: String?) {
        guard let name = pageTitle.flatMap(Links.docName(fromPageTitle:)) else { return }
        window?.title = name
        if Links.pageKey(web.url?.absoluteString ?? "") == Links.pageKey(link) {
            _ = try? store.nameIfUntitled(url: link, title: name)
        }
    }

    /// Where the page sits is decided from its address, before it is drawn,
    /// and changed only when the address changes — at which moment the window
    /// is loading something else anyway and there is no content to disturb.
    ///
    /// It is never decided from the title. A site renames itself several times
    /// while it loads, and following that moves the page under the reader
    /// after they are already looking at it, which is the one thing a document
    /// window must not do.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let wanted = Links.isDocumentAddress(webView.url?.absoluteString ?? "")
        guard wanted != onDocument else { return }
        onDocument = wanted
        layOutPage()
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // A link meant for a new window opens in this one instead.
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        progress.isHidden = true
        nameChanged(webView.title)
        measurePage()
    }

    /// `DOCUMENTS_TRACE=1` prints what the page thinks its own window is, next
    /// to what the view actually is. If the two heights differ, something
    /// between the view and the page — the window's own safe area — is insetting
    /// the content, and moving the view cannot shift the page at all.
    private func measurePage() {
        guard ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil else { return }
        let asked = "[window.innerWidth, window.innerHeight, window.scrollY,"
            + " document.documentElement.getBoundingClientRect().top]"
        web.evaluateJavaScript(asked) { [weak self] value, error in
            guard let self else { return }
            let said = "measure page.bounds=\(self.page.bounds.size) web.frame=\(self.web.frame) "
                + "shift=\(self.onDocument ? claudeBarHeight : 0) "
                + "page says \(value.map { "\($0)" } ?? "\(error.map { "\($0)" } ?? "-")")\n"
            FileHandle.standardError.write(Data(said.utf8))
        }
    }

    func windowWillClose(_ notification: Notification) {
        titleWatcher?.invalidate()
        progressWatcher?.invalidate()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        closed?()
    }
}

private enum DocumentToolbar {
    static let shelf = NSToolbarItem.Identifier("shelf")
    static let backForward = NSToolbarItem.Identifier("backForward")
    static let reload = NSToolbarItem.Identifier("reload")
    static let safari = NSToolbarItem.Identifier("safari")
}

extension DocumentWindowController: NSToolbarDelegate {

    nonisolated func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [DocumentToolbar.shelf, DocumentToolbar.backForward, DocumentToolbar.reload, .flexibleSpace, DocumentToolbar.safari]
    }

    nonisolated func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    nonisolated func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        MainActor.assumeIsolated {
            switch identifier {
            case DocumentToolbar.shelf:
                // The shelf lives here while a document is open.
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.image = NSImage(systemSymbolName: "books.vertical", accessibilityDescription: "Documents")
                item.label = "Documents"
                item.toolTip = "Show your documents over this one"
                item.isNavigational = true
                item.target = self
                item.action = #selector(showShelf)
                return item
            case DocumentToolbar.backForward:
                let control = NSSegmentedControl(
                    images: [
                        NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back")!,
                        NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Forward")!,
                    ],
                    trackingMode: .momentary,
                    target: self,
                    action: #selector(backForwardPressed(_:))
                )
                control.segmentStyle = .separated
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.view = control
                item.label = "Back/Forward"
                return item
            case DocumentToolbar.reload:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")
                item.label = "Reload"
                item.toolTip = "Reload this document"
                item.target = self
                item.action = #selector(reload)
                return item
            case DocumentToolbar.safari:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.image = NSImage(systemSymbolName: "safari", accessibilityDescription: "Open in Safari")
                item.label = "Open in Safari"
                item.toolTip = "Open this document in your web browser"
                item.target = self
                item.action = #selector(openInSafari)
                return item
            default:
                return nil
            }
        }
    }

    @objc private func backForwardPressed(_ sender: NSSegmentedControl) {
        _ = sender.selectedSegment == 0 ? web.goBack() : web.goForward()
    }
}
