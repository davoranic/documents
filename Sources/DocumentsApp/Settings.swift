//  Settings.swift
//  The app's Settings window (⌘,), in the Mac's own two-tab shape.
//
//  There is no Appearance tab. Choosing a look was the design system's job;
//  here the Mac decides, and the app follows System Settings.

import SwiftUI
import AppKit
import DocumentsCore

/// What the app remembers between launches, in the usual place for it.
enum Defaults {
    static let hidesSiteNavigation = "hidesSiteNavigation"
    static let opensInWebBrowser = "opensInWebBrowser"
    static let keepsOfflineCopies = "keepsOfflineCopies"
    /// Where the shelf sits at full size, and where it sits while small.
    static let shelfFrame = "shelfFrame"
    static let smallShelfFrame = "smallShelfFrame"

    static func register() {
        UserDefaults.standard.register(defaults: [
            hidesSiteNavigation: true,
            opensInWebBrowser: false,
            keepsOfflineCopies: true,
        ])
    }

    static var hidesSiteNavigationNow: Bool {
        UserDefaults.standard.bool(forKey: hidesSiteNavigation)
    }

    static var opensInWebBrowserNow: Bool {
        UserDefaults.standard.bool(forKey: opensInWebBrowser)
    }

    static var keepsOfflineCopiesNow: Bool {
        UserDefaults.standard.bool(forKey: keepsOfflineCopies)
    }
}

struct SettingsView: View {
    let store: Store
    let browser: BrowserController

    var body: some View {
        TabView {
            GeneralSettings(store: store, browser: browser)
                .tabItem { Label("General", systemImage: "gearshape") }
            ConnectorSettings(store: store)
                .tabItem { Label("Connectors", systemImage: "app.connected.to.app.below.fill") }
        }
        .frame(width: 480)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    let store: Store
    let browser: BrowserController
    @AppStorage(Defaults.keepsOfflineCopies) private var keepsOfflineCopies = true
    @AppStorage(Defaults.hidesSiteNavigation) private var hidesSiteNavigation = true
    @AppStorage(Defaults.opensInWebBrowser) private var opensInWebBrowser = false

    var body: some View {
        Form {
            Section {
                Picker("Open documents in:", selection: $opensInWebBrowser) {
                    Text("A window in Documents").tag(false)
                    Text("My web browser").tag(true)
                }
                .pickerStyle(.radioGroup)
            }
            Section {
                Toggle("Hide the site's own navigation", isOn: $hidesSiteNavigation)
                Text("A document window is for reading the document, so the bar the site puts above it — its title, your account, Start chat, Share — is kept out of view.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Keep an offline copy of each document I open", isOn: $keepsOfflineCopies)
                Text("A read-only copy is kept on this Mac, for reading a document with no connection. Editing and sharing still need one. Turning this off deletes the copies.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onChange(of: hidesSiteNavigation) { browser.siteNavigationSettingChanged() }
        .onChange(of: keepsOfflineCopies) { _, on in
            if !on { OfflineCopies(for: store).removeAll() }
        }
    }
}

// MARK: - Connectors

@MainActor
final class ConnectorModel: ObservableObject {
    @Published var states: [Connectors.State] = []
    /// The connector being switched over, while it is being switched.
    @Published var working: String?
    @Published var problem: String?
    @Published var said: String?

    func reload() {
        states = Connectors.list()
    }

    func set(_ id: String, on: Bool, dataPath: String) {
        working = id
        problem = nil
        said = nil
        let name = states.first { $0.id == id }?.name ?? id
        let note = states.first { $0.id == id }?.note ?? ""
        Task {
            let outcome: Result<Void, Error> = await Task.detached {
                do {
                    try Connectors.set(id, on: on, dataPath: dataPath)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            working = nil
            reload()
            switch outcome {
            case .success:
                said = on ? "\(name) is connected. \(note)." : "\(name) is no longer connected."
            case .failure(let error):
                problem = error.localizedDescription
            }
        }
    }
}

private struct ConnectorSettings: View {
    let store: Store
    @StateObject private var model = ConnectorModel()

    var body: some View {
        Form {
            Section {
                ForEach(model.states) { app in
                    ConnectionRow(app: app, model: model, dataPath: store.path.path)
                }
                WebConnectionRow(connection: WebConnection.shared(for: store))
            } header: {
                Text("A connected app can save links to this shelf with their real names, and open them in a document window.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem = model.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else if let said = model.said {
                        Label(said, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    Text("The shelf is \(store.path.path)")
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            Section {
                RepoFilesToggle()
                GitHubToggle()
            } header: {
                Text("More sources")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reload() }
    }
}

/// One app in the list of connections, as a switch: the same row in Settings
/// and on the empty shelf.
struct ConnectionRow: View {
    let app: Connectors.State
    @ObservedObject var model: ConnectorModel
    let dataPath: String

    var body: some View {
        let missing = !app.installed && !app.connected
        let state = model.working == app.id ? "Working…"
            : missing ? "Not installed on this Mac"
            : app.connected ? "Connected · \(app.note)"
            : "Not connected"
        Toggle(isOn: Binding(
            get: { app.connected },
            set: { model.set(app.id, on: $0, dataPath: dataPath) }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                Text(state)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(missing || model.working != nil)
    }
}
