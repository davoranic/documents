//  Browser.swift
//  The shelf's document windows.
//
//  Each saved document opens in its own ordinary Mac window, drawn by the
//  system's own web engine (WebKit). Unnamed links are given their real name
//  by loading them out of sight and reading the page's title — the same rule
//  as the Rust document browser, which is a separate program; here it is part
//  of the one app, so there is no socket and no helper process.

import AppKit
import Combine
import SwiftUI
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

/// The narrowest a document window can be made, with the chat put away.
private let documentWindowMinimumWidth: CGFloat = 360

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
    /// `keepingInApp` is for links followed from inside a document window,
    /// which open here even when documents are set to open in the browser.
    func open(_ url: String, keepingInApp: Bool = false) {
        guard Links.valid(url), let address = URL(string: url) else { return }
        if Defaults.opensInWebBrowserNow && !keepingInApp {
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
        controller.openLink = { [weak self] url in self?.open(url, keepingInApp: true) }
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
        // A quiet test run (`--quiet`) is left in the background.
        if NSApp.activationPolicy() == .regular { NSApp.activate(ignoringOtherApps: true) }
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
final class DocumentWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
    NSSplitViewDelegate {
    let link: String
    private let address: URL
    private let store: Store
    private let web: WKWebView
    /// The window's whole content: the document and, while editing, the chat.
    private let root = LaidOutView()
    /// The document on the left and, while editing, Claude's chat on the right.
    private let split = NSSplitView()
    /// The document's side of the split. It clips the page, which is drawn
    /// taller than it to keep Claude's bar out of sight.
    private let page = LaidOutView()
    private let barModel = DocumentBarModel()
    /// Edit, Share, Copy link and Show latest, floating in the document's
    /// footer beside Claude's own row of tools.
    private let bar: NSHostingView<DocumentBar>
    /// Where Claude's own footer row is, as the page last reported it.
    private var footer: ClaudeFooter.Report?
    /// Claude's footer row as reported from inside the frame that holds the
    /// document's body, and which frame that was.
    private var frameFooter: (row: ClaudeFooter.Report.Row, ask: ClaudeFooter.Report.Frame?, from: String)?
    private var barWatcher: AnyCancellable?
    private var pictureTaken = false
    /// Claude's chat for this document, made the first time Edit is pressed
    /// and kept until the window closes.
    private var chat: ChatPanel?
    /// The window's frame before it was widened to make room for the chat.
    private var frameBeforeChat: NSRect?
    /// Claude's own buttons are looked for again a few times after each page
    /// load, since the page draws them after it has said it has loaded.
    private var buttonCheck: Task<Void, Never>?
    private var titleWatcher: NSKeyValueObservation?
    private var addressWatcher: NSKeyValueObservation?
    private var chatAddressWatcher: NSKeyValueObservation?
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
    /// A link from the chat panel that is not for the panel itself: it opens
    /// in a document window of its own.
    var openLink: ((String) -> Void)?
    /// The document's offline copy: saved after it loads, shown when it cannot.
    private var offline: OfflineKeeper!

    init(address: URL, link: String, store: Store) {
        self.link = link
        self.address = address
        self.store = store
        self.web = WKWebView(frame: .zero, configuration: .documentConfiguration())
        self.bar = NSHostingView(rootView: DocumentBar(model: barModel))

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
        window.minSize = NSSize(width: documentWindowMinimumWidth, height: 300)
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
        page.addSubview(bar)
        // The row's width follows what it shows ("Copied", the time), so it
        // is placed again whenever that changes.
        barWatcher = barModel.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.placeBar() }
        }
        page.onLayout = { [weak self] in self?.layOutPage() }

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addSubview(page)
        root.addSubview(split)
        root.onLayout = { [weak self] in self?.layOutRoot() }
        window.contentView = root
        setUpBar()
        // Whether this address is a document is known before anything is
        // drawn, so the page is lifted into place for its very first layout
        // rather than jumping up once its title has been read.
        onDocument = Links.isDocumentAddress(link)
        layOutRoot()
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
        // Claude's own Ask Claude and Chat with Claude buttons open the chat
        // panel instead of taking the window away from the document.
        let catcher = PageMessages { [weak self] message in
            guard message.name == ClaudeChatButtons.message, self?.onDocument == true else { return }
            self?.openChat()
        }
        web.configuration.userContentController.add(catcher, name: ClaudeChatButtons.message)
        web.configuration.userContentController.addUserScript(ClaudeChatButtons.catcher)
        let footerWatcher = PageMessages { [weak self] message in
            guard let text = message.body as? String else { return }
            self?.footerReported(text, from: message.frameInfo)
        }
        web.configuration.userContentController.add(footerWatcher, name: ClaudeFooter.message)
        web.configuration.userContentController.addUserScript(ClaudeFooter.watcher)
        offline = OfflineKeeper(link: link, store: store, web: web, host: page, bar: barModel)
        offline.onShow = { [weak self] in
            self?.placeBar()
            self?.takePictureForChecking()
        }
        addressWatcher = web.observe(\.url, options: [.new]) { [weak self] web, _ in
            Task { @MainActor in self?.addressChanged(web.url) }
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
        offline.opening()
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

    private func layOutRoot() {
        split.frame = root.bounds
    }

    /// Puts the window's row in the document's footer: just right of
    /// Claude's own row of tools, on the same line, where Claude's Ask
    /// Claude button was. With no room there it sits just above Claude's
    /// row; on a page with no such row, in the bottom right corner.
    private func placeBar() {
        bar.isHidden = !onDocument
        guard onDocument else { return }
        let size = bar.fittingSize
        let scale = web.magnification
        let pageHeight = web.frame.height
        // The row's own 8 points of margin are part of its size.
        var x = page.bounds.width - size.width - 8
        var y: CGFloat = 4
        var joined = false
        if let (row, ask) = footerRow() {
            let left = CGFloat(row.x) * scale, top = CGFloat(row.y) * scale
            let width = CGFloat(row.width) * scale, height = CGFloat(row.height) * scale
            let middle = pageHeight - top - height / 2
            // Over the place Ask Claude had, continuing Claude's row; else
            // just after Claude's row; else above it.
            // The row keeps 8 points of margin for its shadow, and its
            // buttons start 4 points inside its edge.
            let start = ask.map { CGFloat($0.x) * scale - 4 - 8 } ?? (left + width - 2)
            if start + size.width <= page.bounds.width {
                x = start
                y = middle - size.height / 2
                joined = ask != nil
            } else {
                x = (page.bounds.width - size.width) / 2
                y = pageHeight - top + 2
            }
        }
        if barModel.joined != joined { barModel.joined = joined }
        bar.frame = NSRect(x: max(0, x), y: max(0, y), width: size.width, height: size.height)
    }

    /// Claude's footer row, and where its Ask Claude button was, in the
    /// page's own terms: found in the page itself, or in the frame holding
    /// the document and moved by where that sits.
    private func footerRow() -> (row: ClaudeFooter.Report.Row, ask: ClaudeFooter.Report.Frame?)? {
        if let row = footer?.row { return (row, footer?.ask) }
        guard var row = frameFooter?.row else { return nil }
        var ask = frameFooter?.ask
        if let frame = footer?.frame {
            row.x += frame.x
            row.y += frame.y
            ask?.x += frame.x
            ask?.y += frame.y
        }
        return (row, ask)
    }

    fileprivate func footerReported(_ text: String, from frame: WKFrameInfo) {
        guard let report = try? JSONDecoder().decode(ClaudeFooter.Report.self, from: Data(text.utf8)) else { return }
        if frame.isMainFrame {
            footer = report
        } else {
            let source = frame.request.url?.absoluteString ?? ""
            if let row = report.row {
                frameFooter = (row, report.ask, source)
            } else if frameFooter?.from == source {
                frameFooter = nil
            }
        }
        if let (row, _) = footerRow() {
            barModel.height = CGFloat(row.height)
            barModel.radius = CGFloat(row.radius)
            barModel.background = ClaudeFooter.color(row.background)
        } else {
            barModel.height = 36
            barModel.radius = 12
            barModel.background = nil
        }
        placeBar()
        if ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
            FileHandle.standardError.write(Data("footer \(text) bar=\(bar.frame)\n".utf8))
        }
        takePictureForChecking()
    }

    /// `DOCUMENTS_PICTURE=<file.png>` saves a picture of the document's side
    /// of the window a few seconds after its footer is first found, for
    /// checking the footer by eye without taking over the screen.
    private func takePictureForChecking() {
        guard !pictureTaken, let file = ProcessInfo.processInfo.environment["DOCUMENTS_PICTURE"] else { return }
        pictureTaken = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self else { return }
            let shown = self.offline.shownView ?? self.web
            guard let shot = try? await shown.takeSnapshot(configuration: nil) else { return }
            let size = self.page.bounds.size
            let scale = self.window?.backingScaleFactor ?? 2
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { return }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            shot.draw(in: shown.frame)
            let renderer = ImageRenderer(content: DocumentBar(model: self.barModel)
                .environment(\.colorScheme, self.bar.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light))
            renderer.scale = scale
            renderer.nsImage?.draw(in: self.bar.frame)
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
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
        placeBar()
        // `DOCUMENTS_TRACE=1` prints each decision, for checking this by hand.
        if ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
            let said = "page \(web.url?.absoluteString ?? "-") title=\(web.title ?? "-") "
                + "onDocument=\(onDocument) setting=\(Defaults.hidesSiteNavigationNow) shift=\(shift)\n"
            FileHandle.standardError.write(Data(said.utf8))
        }
    }

    func windowDidResize(_ notification: Notification) {
        layOutRoot()
        layOutPage()
    }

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
        guard webView === web else { return }
        offline.committed()
        barModel.canComment = false
        barModel.commenting = false
        footer = nil
        frameFooter = nil
        barModel.canShare = false
        let wanted = Links.isDocumentAddress(webView.url?.absoluteString ?? "")
        guard wanted != onDocument else { return }
        onDocument = wanted
        layOutRoot()
        layOutPage()
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if webView === web {
            // A link meant for a new window opens in this one instead.
            webView.load(URLRequest(url: url))
        } else {
            // From the chat, it opens beside it, so the chat is not lost.
            followFromChat(url)
        }
        return nil
    }

    /// The chat panel keeps to Claude's own pages. A link the reader follows
    /// out of it, to anywhere else, opens in a document window of its own,
    /// still inside this app.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard let url = navigationAction.request.url, mainFrame else {
            decisionHandler(.allow)
            return
        }
        if webView === web {
            // The document page leaving for Claude's chat: the chat opens
            // beside the document instead.
            if onDocument, Links.isClaudeChatAddress(url.absoluteString) {
                decisionHandler(.cancel)
                openChat()
            } else if onDocument, Links.isClaudeAppPage(url.absoluteString) {
                // Nor does it leave the document for Claude's own app.
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
            return
        }
        // The chat panel going back to the document itself, as Claude's
        // View artifact does: the document is already on the left.
        if Links.isDocumentAddress(url.absoluteString), !Links.isClaudeChatAddress(url.absoluteString) {
            decisionHandler(.cancel)
            chatLeftForDocument()
            return
        }
        guard navigationAction.navigationType == .linkActivated, url.host != "claude.ai" else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        followFromChat(url)
    }

    /// Claude moves between its own pages without loading them, so its
    /// buttons are not always seen as navigations. Where the address ends up
    /// is watched as well.
    private func addressChanged(_ url: URL?) {
        guard let text = url?.absoluteString, Links.isDocumentAddress(link) else { return }
        let toChat = Links.isClaudeChatAddress(text)
        guard toChat || Links.isClaudeAppPage(text) else { return }
        web.stopLoading()
        if web.canGoBack { web.goBack() } else { web.load(URLRequest(url: address)) }
        if toChat { openChat() }
    }

    fileprivate func chatAddressChanged(_ url: URL?) {
        guard let chat, let text = url?.absoluteString else { return }
        if Links.isDocumentAddress(text), !Links.isClaudeChatAddress(text) {
            chatLeftForDocument()
            return
        }
        hideClaudeSidebar(in: chat)
    }

    private func chatLeftForDocument() {
        closeChat()
        chat?.reset()
    }

    /// Claude's own sidebar is put away in the panel, a few times over the
    /// seconds after a page appears, since Claude draws it late.
    fileprivate func hideClaudeSidebar(in chat: ChatPanel) {
        Task { @MainActor [weak chat] in
            for wait in [0.3, 1, 2, 4] {
                try? await Task.sleep(for: .seconds(wait))
                guard let chat, chat.superview != nil else { return }
                let pressed = (try? await chat.web.evaluateJavaScript(ClaudeSidebar.hide)) as? Bool
                if pressed == true, ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
                    FileHandle.standardError.write(Data("chat sidebar put away\n".utf8))
                }
            }
        }
    }

    private func followFromChat(_ url: URL) {
        let text = url.absoluteString
        if Links.pageKey(text) == Links.pageKey(link) {
            showLatest()
        } else if Links.valid(text) {
            openLink?(text)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView !== web {
            if let chat { hideClaudeSidebar(in: chat) }
            measureChat()
            return
        }
        lookForClaudeButtons()
        progress.isHidden = true
        nameChanged(webView.title)
        measurePage()
        offline.loaded()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }
        progress.isHidden = true
        offline.failed(error)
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
        buttonCheck?.cancel()
        if let chat {
            chat.web.stopLoading()
            chat.web.navigationDelegate = nil
            chat.web.uiDelegate = nil
        }
        titleWatcher?.invalidate()
        progressWatcher?.invalidate()
        addressWatcher?.invalidate()
        chatAddressWatcher?.invalidate()
        web.configuration.userContentController.removeScriptMessageHandler(forName: ClaudeChatButtons.message)
        web.configuration.userContentController.removeScriptMessageHandler(forName: ClaudeFooter.message)
        offline.close()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        closed?()
    }
}

// MARK: - Editing, commenting and sharing

extension DocumentWindowController {

    fileprivate func setUpBar() {
        barModel.edit = { [weak self] in self?.toggleChat() }
        barModel.comment = { [weak self] in
            guard let self else { return }
            self.press(self.barModel.commenting ? .doneCommenting : .comment)
        }
        barModel.share = { [weak self] in self?.press(.share) }
        barModel.copyLink = { [weak self] in self?.copyLink() }
        barModel.showLatest = { [weak self] in self?.showLatest() }
        refreshTouched()
    }

    /// When the document was last opened or saved, as the shelf has it. Left
    /// out when the document is not on the shelf.
    private func refreshTouched() {
        let key = Links.pageKey(link)
        guard let saved = (try? store.list())?.first(where: { Links.pageKey($0.url) == key }) else {
            barModel.touched = nil
            return
        }
        barModel.touched = Filing(beside: store).read().lastActivity(of: saved)
    }

    private func copyLink() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(link, forType: .string)
        barModel.copied = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.barModel.copied = false
        }
    }

    /// Loads the document again, to show what Claude has changed in it.
    func showLatest() {
        // After a failed load there is no page to load again, only the address.
        if offline.isShowing || web.url == nil { web.load(URLRequest(url: address)) } else { web.reload() }
    }

    // MARK: Claude's own buttons

    /// Presses one of Claude's own buttons, out of sight at the top of the
    /// page, then looks again at what Claude shows: pressing Comment turns it
    /// into Done commenting, and a button that has gone is greyed out.
    private func press(_ button: ClaudeButton) {
        web.evaluateJavaScript(button.script(press: true)) { [weak self] _, _ in
            self?.lookForClaudeButtons(after: [0.3, 1])
        }
    }

    /// Looks for Claude's Comment and Share buttons after a page has loaded,
    /// and a few times more over the next seconds, since Claude draws them
    /// after its page reports that it has loaded.
    fileprivate func lookForClaudeButtons(after waits: [Double] = [0, 1, 2, 4, 8]) {
        buttonCheck?.cancel()
        refreshTouched()
        buttonCheck = Task { @MainActor [weak self] in
            for wait in waits {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, let self else { return }
                for button in ClaudeButton.allCases {
                    let found = (try? await self.web.evaluateJavaScript(button.script(press: false))) as? Bool
                    self.set(button, available: found == true)
                }
                if ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil {
                    let names = "JSON.stringify([...document.querySelectorAll('button, [role=\"button\"], a[href]')]"
                        + ".map(b => { const r = b.getBoundingClientRect(); return [(b.getAttribute('aria-label')"
                        + " || b.textContent || '').trim().slice(0, 40), b.tagName, b.getAttribute('href'),"
                        + " Math.round(r.left), Math.round(r.top)] }).filter(n => n[0]))"
                    let said = (try? await self.web.evaluateJavaScript(names)) as? String ?? "-"
                    FileHandle.standardError.write(Data("buttons after \(wait)s: \(said)\n".utf8))
                }
            }
        }
    }

    private func set(_ button: ClaudeButton, available: Bool) {
        switch button {
        case .comment: if barModel.canComment != available { barModel.canComment = available }
        case .doneCommenting: if barModel.commenting != available { barModel.commenting = available }
        case .share: if barModel.canShare != available { barModel.canShare = available }
        }
    }

    // MARK: The chat panel

    private func toggleChat() {
        if chat?.superview != nil { closeChat() } else { openChat() }
    }

    fileprivate func openChat() {
        guard chat?.superview == nil, let window, let address = Links.editChatAddress(for: link) else { return }
        let panel = chat ?? ChatPanel(close: { [weak self] in self?.closeChat() })
        if chat == nil {
            panel.web.customUserAgent = web.customUserAgent
            panel.web.navigationDelegate = self
            panel.web.uiDelegate = self
            chatAddressWatcher = panel.web.observe(\.url, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in self?.chatAddressChanged(web.url) }
            }
            chat = panel
        }

        // Make room for the chat when the window has too little: the window
        // grows, as far as its screen allows, and gives the room back when the
        // chat closes.
        let wanted = EditLayout.documentMinimum + EditLayout.panelWidth + split.dividerThickness
        if split.bounds.width < wanted, let screen = window.screen ?? NSScreen.main {
            frameBeforeChat = window.frame
            var frame = window.frame
            frame.size.width += wanted - split.bounds.width
            window.setFrame(Screens.keeping(frame, within: screen), display: true)
        } else {
            frameBeforeChat = nil
        }

        window.minSize.width = EditLayout.documentMinimum + EditLayout.panelMinimum + split.dividerThickness
        let width = max(EditLayout.panelMinimum,
                        min(EditLayout.panelWidth,
                            split.bounds.width - EditLayout.documentMinimum - split.dividerThickness))
        panel.frame = NSRect(x: split.bounds.width - width, y: 0, width: width, height: split.bounds.height)
        split.addSubview(panel)
        split.adjustSubviews()
        split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: 0)
        barModel.editing = true
        panel.start(address)
        window.makeFirstResponder(panel.web)
    }

    /// Puts the chat away and loads the document again, so what is in view
    /// is the version Claude has just made. The chat itself is kept, so
    /// pressing Edit again brings back the same conversation.
    fileprivate func closeChat() {
        guard let panel = chat, panel.superview != nil else { return }
        panel.removeFromSuperview()
        split.adjustSubviews()
        window?.minSize.width = documentWindowMinimumWidth
        barModel.editing = false
        if let before = frameBeforeChat, let window {
            frameBeforeChat = nil
            window.setFrame(before, display: true)
        }
        showLatest()
    }

    /// `DOCUMENTS_TRACE=1` prints how Claude's chat lays itself out at the
    /// panel's width: the page's own width, and every sidebar it shows.
    fileprivate func measureChat() {
        guard ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil, let chat else { return }
        let asked = """
        JSON.stringify({url: location.href, width: innerWidth,
          bars: [...document.querySelectorAll('nav, aside, [class*="sidebar" i]')].map(e => {
            const r = e.getBoundingClientRect();
            return [e.tagName, Math.round(r.left), Math.round(r.width), getComputedStyle(e).visibility];
          }).filter(b => b[2] > 0),
          box: (() => { const t = document.querySelector('[contenteditable="true"], textarea');
            if (!t) return null; const r = t.getBoundingClientRect();
            return [Math.round(r.left), Math.round(r.width)]; })(),
          shown: [...document.querySelectorAll('button, a[href], [role="button"], h1, h2')].filter(e => {
            const r = e.getBoundingClientRect();
            return r.width > 2 && r.height > 2 && r.right > 0 && r.left < innerWidth && r.top < innerHeight
              && getComputedStyle(e).visibility !== 'hidden';
          }).map(e => { const r = e.getBoundingClientRect();
            return [(e.getAttribute('aria-label') || e.textContent || '').trim().slice(0, 40), e.tagName,
              Math.round(r.left), Math.round(r.top)]; }),
          text: document.body.innerText.slice(0, 400)})
        """
        chat.web.evaluateJavaScript(asked) { value, error in
            let said = "chat panel=\(chat.bounds.width) \(value.map { "\($0)" } ?? "\(error.map { "\($0)" } ?? "-")")\n"
            FileHandle.standardError.write(Data(said.utf8))
        }
    }

    // MARK: Split view

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat,
                   ofSubviewAt index: Int) -> CGFloat {
        max(proposed, EditLayout.documentMinimum)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat,
                   ofSubviewAt index: Int) -> CGFloat {
        min(proposed, splitView.bounds.width - EditLayout.panelMinimum - splitView.dividerThickness)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    /// When the window is resized, the document takes the change and the chat
    /// keeps the width it was given, until the document is down to its
    /// narrowest; then the chat gives way too, down to its own narrowest.
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let bounds = splitView.bounds
        guard let panel = chat, panel.superview === splitView else {
            page.frame = bounds
            return
        }
        let divider = splitView.dividerThickness
        let room = bounds.width - divider
        let width = max(EditLayout.panelMinimum,
                        min(panel.frame.width, room - EditLayout.documentMinimum))
        page.frame = NSRect(x: 0, y: 0, width: max(0, room - width), height: bounds.height)
        panel.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil else { return }
        measureChat()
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
