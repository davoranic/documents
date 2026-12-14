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

    private var anyConnected: Bool { apps.contains { $0.connected } }

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            if let icon = Self.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(anyConnected ? "Connected. Waiting for a document" : "Connect Claude")
                    .font(.title2.weight(.semibold))
                Text(anyConnected
                     ? "The next document Claude makes for you is saved here, under its real name."
                     : "Connect Documents to Claude, and every document Claude makes for you is saved here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320)

            VStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { Divider().padding(.leading, 12) }
                    row(app)
                }
                // Claude on claude.ai and on a phone, by way of the connector
                // on the web: there whether or not any app is on this Mac.
                if !apps.isEmpty { Divider().padding(.leading, 12) }
                WebRow(connection: WebConnection.shared(for: store))
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: 340)

            // A source of another kind, kept apart from the Claude apps.
            VStack(alignment: .leading, spacing: 6) {
                Text("More sources")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                VStack(spacing: 0) {
                    RepoFilesToggle(compact: true)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    Divider().padding(.leading, 12)
                    GitHubToggle(compact: true)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            .frame(maxWidth: 340)

            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 340)
            } else if let said = model.said {
                Label(said, systemImage: "checkmark.circle.fill")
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
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if !still { model.reload() } }
    }

    /// Claude on the web and phone: Set Up, then the steps in place.
    private struct WebRow: View {
        @ObservedObject var connection: WebConnection

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Claude on the web and phone")
                        if !connection.paired {
                            Text("claude.ai, and the Claude app on a phone")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if connection.working {
                        ProgressView().controlSize(.small)
                    } else if connection.code == nil {
                        if connection.paired {
                            Label("Paired", systemImage: "checkmark.circle.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.callout)
                                .foregroundStyle(.green)
                        } else {
                            Button("Set Up") { connection.pair() }
                        }
                    }
                }
                if connection.code != nil || connection.problem != nil {
                    WebConnectionPanel(connection: connection, compact: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private func row(_ app: Connectors.State) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                if app.connected {
                    Text(app.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if model.working == app.id {
                ProgressView().controlSize(.small)
            } else if app.connected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                Button("Connect") {
                    model.set(app.id, on: true, dataPath: store.path.path)
                }
                .disabled(model.working != nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
