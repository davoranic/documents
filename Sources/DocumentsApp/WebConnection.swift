//  WebConnection.swift
//  "Claude on the web and phone": pairing this Mac with the Documents
//  connector, and collecting the links Claude saved there.

import AppKit
import DocumentsCore
import SwiftUI

@MainActor
final class WebConnection: ObservableObject {
    /// One for the shelf the app is showing.
    static var shared: WebConnection?

    static func shared(for store: Store) -> WebConnection {
        if let made = shared, made.store.path == store.path { return made }
        let made = WebConnection(store: store)
        shared = made
        return made
    }

    let store: Store
    @Published private(set) var paired: Bool
    /// The code to type into Claude, while there is one.
    @Published private(set) var code: WebConnector.Code? {
        didSet {
            guard code != oldValue, !quiet else { return }
            if let code {
                CodeWindow.show(.init(
                    title: "Connect Claude on the web",
                    code: code.code,
                    steps: ["The address is copied. On the Claude page, choose Add custom connector.",
                            "Name it Documents, paste the address, and choose Connect.",
                            "Type this code on the page that opens, then press Done."],
                    extra: ("Address", code.connectorAddress),
                    expires: code.expires,
                    page: URL(string: Self.connectorsPage),
                    pageTitle: "Open Claude",
                    closed: { [weak self] in self?.doneWithCode() },
                    closeTitle: "Done"))
            } else {
                CodeWindow.close()
            }
        }
    }
    static let connectorsPage = "https://claude.ai/settings/connectors"
    /// Set for a picture, so no window opens.
    private var quiet = false
    @Published private(set) var working = false
    @Published var problem: String?
    @Published var said: String?
    /// Called after links have arrived, so the shelf shows them at once.
    var arrived: (() -> Void)?

    private var lastCollected = Date.distantPast

    init(store: Store, paired: Bool? = nil, code: WebConnector.Code? = nil) {
        self.store = store
        self.paired = paired ?? (WebConnector.readPairing(beside: store) != nil)
        self.quiet = code != nil
        self.code = code
    }

    private var client: WebConnector.Client {
        let kept = WebConnector.readPairing(beside: store)
        let address = kept.flatMap { URL(string: $0.address) } ?? WebConnector.address()
        return WebConnector.Client(address: address, deviceToken: kept?.deviceToken)
    }

    /// The address to give Claude, before a code has said it.
    var connectorAddress: String {
        code?.connectorAddress ?? client.address.appendingPathComponent("mcp").absoluteString
    }

    /// Asks for a pairing code, pairing this Mac first if it is not yet.
    func pair() {
        working = true
        problem = nil
        said = nil
        let client = client
        Task {
            defer { working = false }
            do {
                let (code, token) = try await client.pair()
                if let token {
                    try WebConnector.keep(.init(address: client.address.absoluteString, deviceToken: token), beside: store)
                }
                paired = true
                self.code = code
                // As with GitHub: what goes in first is on the clipboard and
                // the page is open, so the window only has to say what's next.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.connectorAddress, forType: .string)
                if let page = URL(string: Self.connectorsPage) { NSWorkspace.shared.open(page) }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func unpair() {
        working = true
        problem = nil
        let client = client
        Task {
            defer { working = false }
            // Forgotten here even when the connector cannot be reached: a
            // Mac that is not paired collects nothing.
            try? await client.forget()
            try? WebConnector.keep(nil, beside: store)
            paired = false
            code = nil
            said = "This Mac is no longer paired. Remove Documents from Claude's connectors too."
        }
    }

    /// Collects what Claude saved. Called when the app opens and whenever it
    /// comes forward; not more than once in half a minute.
    func collect(force: Bool = false) {
        guard paired, !working, force || Date().timeIntervalSince(lastCollected) > 30 else { return }
        lastCollected = Date()
        let client = client
        let store = store
        Task {
            do {
                let count = try await WebConnector.collect(with: client, into: store)
                if count > 0 {
                    said = count == 1 ? "1 document arrived from Claude." : "\(count) documents arrived from Claude."
                    arrived?()
                }
            } catch WebConnector.Problem.notPaired {
                try? WebConnector.keep(nil, beside: store)
                paired = false
                code = nil
            } catch {
                // Offline or the connector is down: try again next time.
            }
        }
    }
}

/// The steps to connect Claude on the web, for Settings and the empty shelf.
struct WebConnectionPanel: View {
    @ObservedObject var connection: WebConnection
    /// Narrow, for the empty shelf's list.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = connection.code {
                steps(code)
            } else if compact {
                EmptyView()
            } else if connection.paired {
                HStack {
                    Label("Paired", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("New Code") { connection.pair() }
                    Button("Unpair") { connection.unpair() }
                }
                .disabled(connection.working)
                Text("Documents Claude saves on claude.ai, in the Claude apps or on your phone arrive here when Documents opens.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("Save the documents Claude makes on claude.ai and on your phone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if connection.working {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Set Up") { connection.pair() }
                    }
                }
            }
            if let problem = connection.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let said = connection.said {
                Label(said, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func steps(_ code: WebConnector.Code) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "In Claude, open Customize → Connectors and choose Add custom connector.")
            step(2, "Name it Documents, and paste this address:")
            HStack(spacing: 6) {
                Text(code.connectorAddress)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code.connectorAddress, forType: .string)
                }
            }
            step(3, "Choose Connect, and type this code:")
            HStack(alignment: .firstTextBaseline) {
                Text(code.code)
                    .font(.system(size: compact ? 22 : 26, weight: .semibold, design: .monospaced))
                    .tracking(2)
                    .textSelection(.enabled)
                Spacer()
                (Text("Good for ") + Text(code.expires, style: .relative))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack {
                Spacer()
                Button("Done") { connection.doneWithCode() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }
}

extension WebConnection {
    func doneWithCode() {
        code = nil
        collect(force: true)
    }
}

/// Claude on the web and phone as one more connection in Settings' list:
/// a switch like the apps', with the steps under it while pairing.
struct WebConnectionRow: View {
    @ObservedObject var connection: WebConnection

    private var state: String {
        if connection.working { return "Working…" }
        if connection.code != nil { return "Finish in Claude with the code below" }
        return connection.paired ? "Connected · documents arrive when Documents opens" : "claude.ai, and the Claude app on a phone"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { connection.paired },
                set: { on in on ? connection.pair() : connection.unpair() }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude on the web and phone")
                    Text(state)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(connection.working)
            if connection.code != nil || connection.problem != nil || connection.said != nil {
                WebConnectionPanel(connection: connection, compact: true)
                    .padding(.leading, 2)
            }
        }
    }
}
