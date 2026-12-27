//  App.swift
//  Documents — a shelf of saved document links, written in Swift.
//
//  The same shelf as the Rust Documents app, reading and writing the same
//  `links.json`, but built only from what the Mac itself provides: SwiftUI and
//  AppKit for the windows, menus, lists and sheets, WebKit for the documents,
//  SF Symbols for the pictures. There is no design system of our own here, and
//  no colour, type size or corner radius is chosen in this app: the system's
//  appearance, accent colour, text size and accessibility settings decide how
//  it looks, in light mode and dark.
//
//  The shelf's window steps aside while documents are open: it shrinks to a
//  small panel in the top right corner of the screen and floats above the
//  document windows, then goes back to where it was when the last one closes.

import SwiftUI
import WebKit
import AppKit
import QuartzCore
import DocumentsCore

// MARK: - Where the small shelf sits

enum Tuck {
    /// The small shelf's size while documents are open.
    static let smallSize = NSSize(width: 300, height: 380)
    /// The space left between the small shelf and the edges, and the documents.
    static let gap: CGFloat = 16

    /// The top right corner of the screen, where the small shelf goes.
    static func smallFrame(on screen: NSScreen) -> NSRect {
        let free = screen.visibleFrame
        return NSRect(
            x: free.maxX - smallSize.width - gap,
            y: free.maxY - smallSize.height - gap,
            width: smallSize.width,
            height: smallSize.height
        )
    }
}

/// Brings the shelf back. Without this there is no way back: the shelf's
/// window can be closed like any other, and while a document is open closing
/// it does not quit the app — it just leaves the app with no shelf, and
/// nothing in the Window menu to ask for one.
private struct ShowShelfCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Documents") { openWindow(id: "shelf") }
            .keyboardShortcut("0", modifiers: .command)
    }
}

// MARK: - Which screen

/// Choosing a screen, on a Mac with more than one.
///
/// `NSScreen.main` is not the main display: it is the screen the keyboard is
/// attending to, which is wherever the person last clicked. Asking it where to
/// put a window means a document asked for by Claude, while another app had
/// the focus, opens on whichever screen that app happened to be on — and the
/// same shelf tucks itself onto a different screen from one time to the next.
/// So nothing here asks it.
///
/// The shelf decides. Documents belong with the shelf, on the screen the shelf
/// is on; and once a window has been given a screen, nothing here moves it to
/// another one.
enum Screens {
    /// The screen a window with this frame is on: the one holding its middle,
    /// or failing that the one it covers most of.
    static func holding(_ frame: NSRect?) -> NSScreen? {
        let screens = NSScreen.screens
        guard let frame, !screens.isEmpty else { return screens.first }
        let middle = NSPoint(x: frame.midX, y: frame.midY)
        if let found = screens.first(where: { NSPointInRect(middle, $0.frame) }) { return found }
        let covered: (NSScreen) -> CGFloat = { screen in
            let shared = screen.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return screens.max { covered($0) < covered($1) } ?? screens.first
    }

    /// Whether a frame belongs to this screen. Screens are compared by where
    /// they are, not by identity: the objects are handed out afresh each time
    /// and are not the same ones twice.
    static func isOn(_ screen: NSScreen, _ frame: NSRect) -> Bool {
        holding(frame)?.frame == screen.frame
    }

    /// A frame held inside whichever screen it is mostly on.
    static func fitting(_ frame: NSRect) -> NSRect {
        guard let screen = holding(frame) else { return frame }
        return keeping(frame, within: screen)
    }

    /// A frame held inside one screen, so that stepping a window down and
    /// across from the last one can never walk it onto the next screen.
    static func keeping(_ frame: NSRect, within screen: NSScreen) -> NSRect {
        let free = screen.visibleFrame
        var kept = frame
        kept.size.width = min(kept.width, free.width)
        kept.size.height = min(kept.height, free.height)
        kept.origin.x = min(max(kept.minX, free.minX), free.maxX - kept.width)
        kept.origin.y = min(max(kept.minY, free.minY), free.maxY - kept.height)
        return kept
    }
}

// MARK: - The app

/// The command-line side of the Settings switches, so connections can be
/// managed without the window:
///
///     Documents --connectors | --connect <id> | --disconnect <id>
///
/// It prints where every app stands and quits, without opening the shelf.
/// Returns nil when the arguments are not one of these, so the app starts.
@MainActor
func connectorCommand(_ arguments: [String]) -> Int32? {
    var outcome: Result<Void, Error> = .success(())
    if arguments == ["--connectors"] {
        // Nothing to change: just say where every app stands.
    } else if arguments.count == 2, arguments[0] == "--connect" || arguments[0] == "--disconnect" {
        let dataPath = AppDelegate.dataPath().resolvingSymlinksInPath().path
        do {
            try Connectors.set(arguments[1], on: arguments[0] == "--connect", dataPath: dataPath)
        } catch {
            outcome = .failure(error)
        }
    } else {
        return nil
    }
    for app in Connectors.list() {
        let state = app.connected ? "connected" : app.installed ? "not connected" : "not installed"
        print(app.id.padding(toLength: max(16, app.id.count), withPad: " ", startingAt: 0) + state)
    }
    if case .failure(let error) = outcome {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        return 1
    }
    return 0
}

@main
struct DocumentsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Documents", id: "shelf") {
            ShelfView(model: delegate.model)
                .background(ShelfWindowReader { window in delegate.shelfWindow = window })
        }
        .defaultSize(width: 560, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Document…") { delegate.model.adding = true }
                    .keyboardShortcut("n")
                Button("Open Document") { delegate.model.openSelected() }
                    .keyboardShortcut("o")
                    .disabled(delegate.model.selection.isEmpty)
            }
            CommandGroup(after: .textEditing) {
                Button("Find") { delegate.model.finding += 1 }
                    .keyboardShortcut("f")
            }
            CommandGroup(after: .toolbar) {
                Toggle("Hide the Site's Own Navigation", isOn: delegate.hidesSiteNavigation)
                    .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            CommandGroup(after: .singleWindowList) {
                ShowShelfCommand()
            }
            CommandGroup(replacing: .help) {
                Button("Welcome to Documents") { delegate.showWelcome(firstTime: true) }
                Button("Documents Help") {
                    NSWorkspace.shared.open(URL(string: "https://support.apple.com/mac")!)
                }
                .disabled(true)
            }
        }

        Settings {
            SettingsView(store: delegate.store, browser: delegate.browser)
        }
    }
}

/// Hands back the AppKit window the shelf is drawn in, so it can be moved.
private struct ShelfWindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { found(window) }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let window = view.window { found(window) }
    }
}

// MARK: - Starting up, and stepping aside

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: Store
    let model: ShelfModel
    let browser: BrowserController
    /// Where the Claude connector reaches this app.
    private var socket: ShelfSocket?

    /// The View menu's checkmark, kept with the setting Settings shows.
    var hidesSiteNavigation: Binding<Bool> {
        Binding(
            get: { Defaults.hidesSiteNavigationNow },
            set: { wanted in
                UserDefaults.standard.set(wanted, forKey: Defaults.hidesSiteNavigation)
                self.browser.siteNavigationSettingChanged()
            }
        )
    }

    /// The welcome cards shown when the app opens.
    let welcome = WelcomeController()
    /// Set at launch until the shelf's window exists: the welcome to show
    /// then, and whether it is the first-time one.
    private var welcomeWaiting: Bool?

    /// Shows the welcome cards over a hidden shelf, then brings the shelf in.
    /// `firstTime` shows all three cards; otherwise the Welcome card alone,
    /// for a moment.
    func showWelcome(firstTime: Bool) {
        guard !welcome.isUp else { return }
        shelfWindow?.alphaValue = 0
        welcome.show(model: model, firstTime: firstTime) { [weak self] settings in
            guard let self else { return }
            if let window = self.shelfWindow {
                window.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.appearing
                    window.animator().alphaValue = 1
                }
            }
            // "Connect Claude…" leads to the apps to connect: the shelf shows
            // them itself while it is empty, a window of their own otherwise.
            if settings, !self.model.links.isEmpty {
                ConnectWindow.show(store: self.store) { [weak self] in self?.model.adding = true }
            }
        }
    }

    /// Opens the Settings window, by way of its own menu command.
    private static func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let item = menu.items.first(where: { $0.keyEquivalent == "," }),
              let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    /// Where the shelf was before it shrank, to go back to.
    private var home: NSRect?
    /// Whether the shelf's window has been put in its place yet this launch.
    private var placed = false
    /// Whether the shelf is out of its button, showing over a document.
    private var popped = false
    /// When the shelf was last put back in its button.
    private var putAway = Date.distantPast
    private var minimumWhenHome: NSSize?
    /// The step-by-step order that opening or closing a document runs through.
    /// Only one runs at a time: a new one takes over from any still going.
    private var sequence: Task<Void, Never>?
    private let started = Date()
    /// Whether the shelf is part way between its two sizes. While it is, the
    /// frame it happens to have is not a place worth remembering.
    private var moving = false

    var shelfWindow: NSWindow? {
        didSet {
            guard shelfWindow !== oldValue, let window = shelfWindow else { return }
            // A click on the shelf while another window is in front does what
            // it was aimed at, instead of only bringing the shelf forward.
            FirstMouse.watch(window)
            // The shelf waits out of sight while the welcome cards are up. The
            // cards wait for the shelf's window to exist: put up before it,
            // they stop the shelf's window from opening at all.
            if welcome.isUp { window.alphaValue = 0 }
            if let firstTime = welcomeWaiting {
                welcomeWaiting = nil
                showWelcome(firstTime: firstTime)
            }
            window.minSize = NSSize(width: 420, height: 400)
            // The shelf's place is remembered here, not by the system: the
            // system would save the small shelf as if it were the shelf's own
            // size, and the shelf would come back small and in the corner.
            window.isRestorable = false
            guard !placed else { return }
            placed = true
            if let was = Self.savedFrame(Defaults.shelfFrame) {
                // Held to the screen it is on: a place remembered on a larger
                // screen would otherwise put the shelf partly off this one.
                window.setFrame(Screens.fitting(was), display: false)
            } else if let screen = Screens.holding(window.frame) {
                let free = screen.visibleFrame
                let size = NSSize(width: 560, height: 720)
                window.setFrame(
                    NSRect(
                        x: free.midX - size.width / 2,
                        y: free.midY - size.height / 2,
                        width: size.width,
                        height: min(size.height, free.height)
                    ),
                    display: false)
            }
        }
    }

    /// A frame remembered from last time, if it is still on a screen that exists.
    private static func savedFrame(_ key: String, on screen: NSScreen? = nil) -> NSRect? {
        guard let text = UserDefaults.standard.string(forKey: key) else { return nil }
        let frame = NSRectFromString(text)
        guard frame.width > 100, frame.height > 100 else { return nil }
        if let screen {
            // Where the shelf was last left is only of use if it was left on
            // the screen the shelf is on now. Otherwise tucking it would send
            // it to another screen, and the documents would follow it there.
            guard Screens.isOn(screen, frame) else { return nil }
        } else {
            guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) else { return nil }
        }
        return frame
    }

    private static func remember(_ frame: NSRect, as key: String) {
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: key)
    }

    override init() {
        Defaults.register()
        // Managing connections from the command line never opens the shelf.
        if let code = connectorCommand(Array(CommandLine.arguments.dropFirst())) {
            exit(code)
        }
        let store = Store(path: Self.dataPath())
        self.store = store
        self.model = ShelfModel(store: store)
        self.browser = BrowserController(store: store)
        super.init()
        model.browser = browser
        browser.countChanged = { [weak self] count in
            self?.documentsOpen(count)
        }
        browser.shelfScreen = { [weak self] in Screens.holding(self?.shelfWindow?.frame) }
        // The shelf goes into a button while documents are open, so a
        // document has the whole screen and nothing to keep clear of.
        browser.shelfCorner = { nil }
        browser.shelfAsked = { [weak self] document in self?.toggleShelf(over: document) }
        // Out of its button the shelf behaves as a pop-up: clicking away from
        // it puts it back.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, window === self.shelfWindow,
                      window.attachedSheet == nil else { return }
                self.hideShelf()
            }
        }
        socket = ShelfSocket { [weak self] url in
            self?.browser.open(url)
        }
    }

    /// Which shelf file to use: `SHELF_DATA` if it is set, else the one the app
    /// bundle names, else `links.json` in the folder the app was started from
    /// when there is one there, else the app's own folder in the Application
    /// Support library.
    ///
    /// The bundle's own `LSEnvironment` is read here as well as from the
    /// environment, because macOS only applies it when the app is opened the
    /// usual way. Running the program directly — as `--connect` does — would
    /// otherwise pick a different shelf from the one the app is showing.
    static func dataPath() -> URL {
        if let set = ProcessInfo.processInfo.environment["SHELF_DATA"], !set.isEmpty {
            return URL(fileURLWithPath: (set as NSString).expandingTildeInPath)
        }
        if let bundled = Bundle.main.object(forInfoDictionaryKey: "LSEnvironment") as? [String: Any],
           let set = bundled["SHELF_DATA"] as? String, !set.isEmpty {
            return URL(fileURLWithPath: (set as NSString).expandingTildeInPath)
        }
        let beside = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("links.json")
        if FileManager.default.fileExists(atPath: beside.path) { return beside }
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Documents Shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("links.json")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        socket?.start()
        if let file = Self.flag("--mock") {
            let dark = CommandLine.arguments.contains("--dark")
            let view = CardMockups(model: model)
                .frame(width: 560)
                .background(dark ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--list") {
            // Draws one project's documents to a picture and quits.
            model.opened = Self.flag("--project")
            if CommandLine.arguments.contains("--open-archive") { model.openFolders = [ShelfModel.archive] }
            let view = ProjectPicture(model: model)
                .frame(width: 560)
                .background(CommandLine.arguments.contains("--dark") ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, CommandLine.arguments.contains("--dark") ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--board") {
            // Draws the board of project cards to a picture and quits.
            let small = CommandLine.arguments.contains("--small")
            let view = ProjectBoard(model: model, compact: small, still: true)
                .frame(width: small ? 300 : 560)
                .background(CommandLine.arguments.contains("--dark") ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, CommandLine.arguments.contains("--dark") ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--connect-first") {
            // Draws the empty shelf's "connect Claude" screen to a picture and quits.
            let dark = CommandLine.arguments.contains("--dark")
            let view = ConnectFirst(store: model.store, still: true) {}
                .frame(width: 420, height: 520)
                .background(dark ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--code-window") {
            // Draws the GitHub sign-in code window, with a made-up code.
            let view = CodeView(content: .init(
                title: "Sign in to GitHub", code: "WDJB-MJHT",
                steps: ["The code is copied. On the GitHub page, paste it and press Continue.",
                        "Press Authorize Documents. This window closes by itself."],
                expires: Date().addingTimeInterval(14 * 60 + 30),
                page: URL(string: "https://github.com/login/device"), pageTitle: "Open GitHub",
                closed: {}), close: {})
                .background(Color(nsColor: .windowBackgroundColor))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--web-setup") {
            // Draws the "Claude on the web and phone" steps, with a made-up
            // code, to a picture and quits. With --paired, Settings' row for
            // a Mac already set up, as it is between codes.
            let dark = CommandLine.arguments.contains("--dark")
            let row = CommandLine.arguments.contains("--paired") ? WebConnection(
                store: model.store, paired: true,
                status: .init(signedInAt: 1, seenAt: Int64(Date().timeIntervalSince1970) - 3 * 86_400)) : nil
            let shown = WebConnection(store: model.store, paired: true, code: WebConnector.Code(
                code: "K7QM-4TXP", connectorAddress: WebConnector.address().appendingPathComponent("mcp").absoluteString,
                expires: Date().addingTimeInterval(9 * 60 + 41)))
            let view = VStack(alignment: .leading, spacing: 8) {
                Text("Claude on the web and phone").font(.headline)
                Group {
                    if let row { WebConnectionRow(connection: row) } else { WebConnectionPanel(connection: shown) }
                }
                    .padding(14)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
                .padding(20)
                .frame(width: 480)
                .background(dark ? Color(white: 0.12) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--repo-page"), let source = Self.flag("--source") {
            // Draws a Markdown file as its read-only window shows it, and quits.
            let web = WKWebView(frame: .init(x: 0, y: 0, width: 760, height: 900))
            if CommandLine.arguments.contains("--dark") { web.appearance = NSAppearance(named: .darkAqua) }
            // Drawn in a window kept off the screen: a web view draws only in one.
            let holder = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 760, height: 900),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            holder.contentView = web
            holder.orderBack(nil)
            let text = (try? String(contentsOfFile: source, encoding: .utf8)) ?? ""
            web.loadHTMLString(MarkdownPage.html(text, title: "page"), baseURL: nil)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                web.takeSnapshot(with: nil) { image, _ in
                    if let image, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: file))
                    }
                    exit(0)
                }
            }
            return
        }
        if let file = Self.flag("--welcome") {
            // Draws a welcome card to a picture and quits: --page 0, 1 or 2
            // for the three first-time cards, none for the card shown at launch.
            let dark = CommandLine.arguments.contains("--dark")
            let page = Self.flag("--page").flatMap(Int.init)
            let view = WelcomeView(model: model, firstTime: page != nil, startPage: page ?? 0, still: true) { _ in }
                .background(dark ? Color(white: 0.3) : Color(white: 0.82))
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: file))
            }
            exit(0)
        }
        if let file = Self.flag("--shot") {
            takePicture(into: URL(fileURLWithPath: file))
            return
        }
        // The welcome: three cards the first time, the Welcome card for a
        // moment every time after. --show-onboarding shows the three again.
        let firstTime = !WelcomeController.seen || CommandLine.arguments.contains("--show-onboarding")
        if shelfWindow != nil { showWelcome(firstTime: firstTime) } else { welcomeWaiting = firstTime }
        // `--open <link>` opens one document as the app starts, for checking a
        // document window by hand in a test run.
        // `--quiet` keeps such a test run from taking the keyboard or the
        // front of the screen away from whatever the person is doing.
        if CommandLine.arguments.contains("--quiet") {
            NSApp.setActivationPolicy(.accessory)
        }
        if let url = Self.flag("--open") {
            browser.open(url, keepingInApp: true)
            browser.showWaiting()
        }
        // Links saved by another program with no name yet get one in the background.
        for link in model.links where link.title.isEmpty {
            browser.lookUpName(of: link.url)
        }
        startCollectingFromTheWeb()
    }

    /// Links Claude saved on the web or a phone are collected as the app
    /// opens and whenever it comes forward.
    private func startCollectingFromTheWeb() {
        let web = WebConnection.shared(for: store)
        web.arrived = { [weak self] in self?.model.reload() }
        web.collect(force: true)
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { WebConnection.shared?.collect() }
        }
    }

    /// The value after a flag on the command line, as in `--shot shelf.png`.
    private static func flag(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: name), at + 1 < args.count else { return nil }
        return args[at + 1]
    }

    /// Saves a picture of the shelf's own window and quits. The app draws the
    /// picture itself, so this needs no screen recording permission.
    ///
    ///     Documents --shot shelf.png [--small] [--add] [--rename]
    private func takePicture(into file: URL) {
        let small = CommandLine.arguments.contains("--small")
        let adding = CommandLine.arguments.contains("--add")
        let renaming = CommandLine.arguments.contains("--rename")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            model.tucked = small
            model.adding = adding
            if renaming { model.renaming = model.links.first }
            if let window = shelfWindow, small {
                window.setContentSize(Tuck.smallSize)
            }
            try? await Task.sleep(for: .milliseconds(900))
            guard let window = shelfWindow, let frame = window.contentView?.superview else {
                FileHandle.standardError.write(Data("Documents has no window\n".utf8))
                exit(1)
            }
            // SwiftUI draws into layers, so the window's layer tree is what is
            // rendered here; drawing the views themselves would come out blank.
            frame.layoutSubtreeIfNeeded()
            frame.displayIfNeeded()
            CATransaction.flush()
            let scale = window.backingScaleFactor
            let pixels = NSSize(width: frame.bounds.width * scale, height: frame.bounds.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(pixels.width),
                pixelsHigh: Int(pixels.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ), let context = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
            context.cgContext.scaleBy(x: scale, y: scale)
            frame.layer?.render(in: context.cgContext)
            guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
            do {
                try png.write(to: file)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // While documents are open the shelf is in its button, not on screen,
        // and as the last one closes it is on its way back. Neither is the
        // app having been closed.
        home == nil && !moving
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting part way through a move would otherwise write down whatever
        // size the shelf had got to — a frame that is neither of its two
        // places — and it would open at that size next time. Both places are
        // already written down when a move starts, so there is nothing to do.
        if let window = shelfWindow, !moving {
            Self.remember(window.frame, as: home == nil ? Defaults.shelfFrame : Defaults.smallShelfFrame)
            if let home { Self.remember(home, as: Defaults.shelfFrame) }
        }
        socket?.stop()
        browser.closeAll()
    }

    /// Steps the shelf aside while documents are open, and brings it back after.
    ///
    /// The shelf is two layers, and they move in that order: the window first,
    /// then what is inside it. The window travels and changes size; as it comes
    /// to rest the list settles into the size it now has — rows drawing in, the
    /// site under each name giving up its room. One leads into the other, so
    /// the change reads as a single movement passing from the outside in.
    ///
    /// Nothing is taken off the window or put back on the way. The toolbar, the
    /// search field and the list are the same at both sizes, so the title bar
    /// keeps its height and no view is built or torn down while the window is
    /// moving. What is left to watch is a window resizing and its contents
    /// following it in.
    private func documentsOpen(_ count: Int) {
        guard let window = shelfWindow, let screen = Screens.holding(window.frame) else {
            model.tucked = count > 0
            browser.showWaiting()
            return
        }
        if count > 0 {
            // Already put away: another document has nothing to wait for, and
            // the shelf it was picked from goes back into its button.
            guard home == nil else {
                browser.showWaiting()
                hideShelf()
                return
            }
            home = window.frame
            Self.remember(window.frame, as: Defaults.shelfFrame)
            minimumWhenHome = window.minSize
            window.minSize = NSSize(width: 240, height: 200)
            window.level = .floating
            // The shelf goes into the Documents button at the top left of the
            // document that is opening: it draws down towards it and fades.
            let target = browser.newestFrame.map { Self.popFrame(over: $0) } ?? Tuck.smallFrame(on: screen)
            sequence?.cancel()
            moving = true
            sequence = Task { @MainActor [self] in
                defer { moving = false }
                withAnimation(Motion.curve(Motion.reshaping)) { model.tucked = true }
                let going = Task { @MainActor in
                    await Motion.settle(Motion.travelling) {
                        window.animator().setFrame(target, display: true)
                        window.animator().alphaValue = 0
                    }
                }
                await Motion.pause(max(0, Motion.travelling - Motion.lead))
                browser.showWaiting()
                await going.value
                guard home != nil else { return }
                window.orderOut(nil)
                beat("away: in its button")
            }
        } else {
            guard let was = home else { return }
            home = nil
            popped = false
            window.parent?.removeChildWindow(window)
            let back = Screens.keeping(was, within: screen)
            sequence?.cancel()
            moving = true
            sequence = Task { @MainActor [self] in
                defer { moving = false }
                // Back where it was, at its own size, and then seen again.
                window.alphaValue = 0
                window.setFrame(back, display: true)
                model.tucked = false
                window.level = .normal
                if let minimum = minimumWhenHome { window.minSize = minimum }
                window.makeKeyAndOrderFront(nil)
                await Motion.settle(Motion.appearing) { window.animator().alphaValue = 1 }
                beat("back: shelf home")
            }
        }
    }

    /// Where the shelf stands when it is called out of its button: just under
    /// the toolbar of the document, at its left edge, on top of the page.
    private static func popFrame(over document: NSRect) -> NSRect {
        let width: CGFloat = 320
        let height = min(520, max(260, document.height - 120))
        return NSRect(x: document.minX + 12, y: document.maxY - 60 - height, width: width, height: height)
    }

    /// The Documents button in a document's toolbar: brings the shelf out over
    /// that document, or puts it away again.
    func toggleShelf(over document: NSWindow) {
        guard home != nil, let window = shelfWindow else { return }
        if popped { return hideShelf() }
        // Pressing the button while the shelf is out first takes the keyboard
        // from the shelf, which puts it away; the press itself then arrives
        // here. It was a press to close, so it must not open it again.
        guard Date().timeIntervalSince(putAway) > 0.4 else { return }
        sequence?.cancel()
        popped = true
        model.tucked = true
        window.alphaValue = 0
        window.setFrame(Self.popFrame(over: document.frame), display: true)
        // A child of the document: it stays on top of it and moves with it.
        document.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        Motion.run(Motion.appearing) { window.animator().alphaValue = 1 }
    }

    /// Puts the shelf back in its button.
    func hideShelf() {
        guard home != nil, popped, let window = shelfWindow else { return }
        popped = false
        putAway = Date()
        Motion.run(Motion.leaving, { window.animator().alphaValue = 0 }, then: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.home != nil, !self.popped else { return }
                window.parent?.removeChildWindow(window)
                window.orderOut(nil)
            }
        })
    }

    /// Moves the shelf between its two forms, and its window between its two
    /// places.
    ///
    /// Opening a document: the shelf changes form where it stands, then the
    /// window travels to the corner and the document fades in beside it.
    /// Closing: the window comes home first, then the shelf changes back. The
    /// change of form is one movement — the sites, the lines and the rows all
    /// together — and it never happens while the window is moving.
    private func travel(
        _ window: NSWindow,
        to frame: NSRect,
        contentsBecoming small: Bool,
        whenClear: (() -> Void)? = nil
    ) async {
        if small {
            defer { whenClear?() }
            withAnimation(Motion.curve(Motion.reshaping)) { model.tucked = true }
            await Motion.pause(max(0, Motion.reshaping - Motion.lead))
            beat("aside: changed form")
            let moving = Task { @MainActor in
                await Motion.settle(Motion.travelling) {
                    window.animator().setFrame(frame, display: true)
                }
            }
            // The document is shown as the shelf all but arrives: it is sized
            // to sit beside the small shelf, not the full one.
            await Motion.pause(max(0, Motion.travelling - Motion.lead))
            whenClear?()
            await moving.value
            beat("aside: arrived")
        } else {
            await Motion.settle(Motion.travelling) {
                window.animator().setFrame(frame, display: true)
            }
            guard !Task.isCancelled else { return }
            beat("back: window home")
            withAnimation(Motion.curve(Motion.reshaping)) { model.tucked = false }
            await Motion.pause(Motion.reshaping)
        }
    }

    /// `DOCUMENTS_TRACE=1` prints each step of the order, for checking it.
    private func beat(_ said: String) {
        guard ProcessInfo.processInfo.environment["DOCUMENTS_TRACE"] != nil else { return }
        let at = Date().timeIntervalSince(started)
        FileHandle.standardError.write(Data(String(format: "%7.3f  %@\n", at, said).utf8))
    }
}


/// Lets the shelf take the click that brings it forward. A window normally
/// swallows that first click, so a button on the shelf needed two clicks
/// whenever a document was in front. The shelf is made the key window as the
/// click arrives, before the window looks at it, so the click is an ordinary
/// one. Nothing about the window's own views is changed.
@MainActor
enum FirstMouse {
    private static var monitor: Any?
    private static weak var watched: NSWindow?

    static func watch(_ window: NSWindow) {
        watched = window
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let window = watched, event.window === window, !window.isKeyWindow {
                window.makeKey()
            }
            return event
        }
    }
}
