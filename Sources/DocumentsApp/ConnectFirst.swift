import DocumentsCore
import SwiftUI

/// What an empty shelf shows: the apps that can fill it. Connecting one is the
/// way documents get here, so it comes before adding a link by hand.
struct ConnectFirst: View {
    let store: Store
    /// Drawn to a picture: the list is read at once, not on appearing.
    var still = false
    let addByHand: () -> Void

    @StateObject private var model = ConnectorModel()

    private var apps: [Connectors.State] {
        let all = still ? Connectors.list() : model.states
        // Claude's own apps first; an app that is not on this Mac is left out.
        return all.filter { $0.installed || $0.connected }
    }

    /// The app's own icon, read from the bundle so that it is never the
    /// generic picture; a bare build run from the repo reads the repo's file.
    static let appIcon: NSImage? = {
        let places = [
            Bundle.main.url(forResource: "icon", withExtension: "icns"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/icon.icns"),
        ]
        for case let place? in places {
            if let image = NSImage(contentsOf: place) { return image }
        }
        return NSApp?.applicationIconImage
    }()

    private var anyConnected: Bool { apps.contains { $0.connected } || web.paired }

    var body: some View {
        // A picture cannot draw a scroll view's contents, so it gets them bare.
        if still {
            content
        } else {
            ScrollView { content }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center)
                .onAppear { model.reload() }
        }
    }

    private var content: some View {
        VStack(spacing: 14) {
            if let icon = Self.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text("Connect Claude")
                    .font(.title2.weight(.semibold))
                Text("Switch on the Claude apps you use. Every document Claude makes for you is saved here, under its real name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 340)

            // The same switches as Settings: the Claude apps on this Mac,
            // then Claude on claude.ai and on a phone.
            group(nil) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { Divider().padding(.leading, 12) }
                    ConnectionRow(app: app, model: model, dataPath: store.path.path)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                }
                if !apps.isEmpty { Divider().padding(.leading, 12) }
                WebConnectionRow(connection: web)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }

            // A source of another kind, kept apart from the Claude apps.
            group("More sources") {
                RepoFilesToggle(compact: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                Divider().padding(.leading, 12)
                GitHubToggle(compact: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }

            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 340)
            } else if anyConnected {
                // What to do next, once something is on: nothing is "waiting".
                Label("Ask Claude for a document, and it lands here.", systemImage: "sparkles")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 340)
            }

            Button(action: addByHand) {
                Text("Add a link by hand…")
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .toggleStyle(DrawnSwitch())
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private var web: WebConnection { WebConnection.shared(for: store) }

    private func group(_ title: String?, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0, content: rows)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
        .frame(maxWidth: 340)
    }
}

/// The connect screen in a window of its own, for when the shelf already
/// holds documents and so does not show it: where the welcome's "Connect
/// Claude…" leads.
@MainActor
final class ConnectWindow: NSWindowController, NSWindowDelegate {
    private static var shown: ConnectWindow?

    static func show(store: Store, addByHand: @escaping () -> Void) {
        if let shown {
            shown.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let made = ConnectWindow(store: store, addByHand: addByHand)
        shown = made
        made.window?.center()
        made.showWindow(nil)
        made.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(store: Store, addByHand: @escaping () -> Void) {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 440, height: 560),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Connect Claude"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: ConnectFirst(store: store) { [weak window] in
            window?.close()
            addByHand()
        })
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        Self.shown = nil
    }
}
