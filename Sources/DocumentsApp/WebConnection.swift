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
                    steps: ["In Claude, open Connectors. If Documents is there, choose Connect on it.",
                            "If it is not, choose Add custom connector, name it Documents, paste the address below, and choose Connect.",
                            "Type this code on the page that opens."],
                    extra: ("Address", code.connectorAddress),
                    expires: code.expires,
                    page: URL(string: "https://claude.ai/customize/connectors"),
                    pageTitle: "Open Claude",
                    closed: { [weak self] in self?.doneWithCode() },
                    closeTitle: "Done"))
            } else {
                CodeWindow.close()
            }
        }
    }
    /// Set for a picture, so no window opens.
    private var quiet = false
    @Published private(set) var working = false
    @Published var problem: String?
    @Published var said: String?
    /// Called after links have arrived, so the shelf shows them at once.
    var arrived: (() -> Void)?

    /// What the connector has seen of Claude; nil until it has said.
    @Published private(set) var status: WebConnector.Status?
    private var watching: Task<Void, Never>?

    private var lastCollected = Date.distantPast

    init(store: Store, paired: Bool? = nil, code: WebConnector.Code? = nil, status: WebConnector.Status? = nil) {
        self.store = store
        self.paired = paired ?? (WebConnector.readPairing(beside: store) != nil)
        self.quiet = code != nil || status != nil
        self.status = status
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
                // Known before the code is, so that Claude signing in shows.
                let before = paired ? try? await client.status() : WebConnector.Status()
                let (code, token) = try await client.pair()
                if let token {
                    try WebConnector.keep(.init(address: client.address.absoluteString, deviceToken: token), beside: store)
                }
                paired = true
                self.code = code
                if let before { watch(for: code, since: before) }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// Waits for the code to be typed into Claude, and then says so.
    private func watch(for code: WebConnector.Code, since before: WebConnector.Status) {
        watching?.cancel()
        let client = client
        watching = Task { [weak self] in
            while !Task.isCancelled, Date() < code.expires {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let now = try? await client.status() else { continue }
                guard !Task.isCancelled, let self, self.code == code else { return }
                if now.signedInAt != before.signedInAt {
                    self.status = now
                    self.code = nil
                    self.said = "Claude is connected."
                    return
                }
            }
        }
    }

    /// Asks the connector what it has seen of Claude.
    func refreshStatus() {
        guard paired, !quiet else { return }
        let client = client
        Task {
            do {
                status = try await client.status()
            } catch WebConnector.Problem.notPaired {
                lostPairing()
            } catch {
                status = nil // cannot be reached: say only what is known here
            }
        }
    }

    private func lostPairing() {
        guard !working else { return }
        try? WebConnector.keep(nil, beside: store)
        watching?.cancel()
        paired = false
        status = nil
        code = nil
    }

    /// What is known, in a line. Paired is this Mac's side only, so it is
    /// never said as "Connected".
    var state: String {
        if working { return "Working…" }
        if code != nil { return "Finish in Claude with the code below" }
        if !paired { return "claude.ai, and the Claude app on a phone" }
        return status.map { $0.says() } ?? "Set up on this Mac"
    }

    func unpair() {
        watching?.cancel()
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
            status = nil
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
                lostPairing()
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
            step(1, "In Claude, open Connectors. If Documents is there, choose Connect on it and go to step 3.")
            step(2, "If it is not, choose Add custom connector, name it Documents, paste this address, and choose Connect:")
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
            step(3, "Type this code on the page that opens:")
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
        watching?.cancel()
        code = nil
        refreshStatus()
        collect(force: true)
    }
}

/// Claude on the web and phone as one more connection in Settings' list:
/// a switch like the apps', with the steps under it while pairing.
struct WebConnectionRow: View {
    @ObservedObject var connection: WebConnection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { connection.paired },
                set: { on in on ? connection.pair() : connection.unpair() }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude on the web and phone")
                    Text(connection.state)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(connection.working)
            if connection.paired, connection.code == nil {
                HStack(alignment: .firstTextBaseline) {
                    Text("If Claude shows Documents as disconnected, connect it again with a new code.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Reconnect…") { connection.pair() }
                }
                .disabled(connection.working)
            }
            if connection.code != nil || connection.problem != nil || connection.said != nil {
                WebConnectionPanel(connection: connection, compact: true)
                    .padding(.leading, 2)
            }
        }
        .onAppear { connection.refreshStatus() }
    }
}
