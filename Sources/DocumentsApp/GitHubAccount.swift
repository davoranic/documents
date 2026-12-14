//  GitHubAccount.swift
//  GitHub as a source: the switch under "More sources", signing in with
//  GitHub's device sign-in, and the sign-in kept in the Keychain.

import AppKit
import DocumentsCore
import Security
import SwiftUI

extension Defaults {
    /// Whether projects show the skills and Markdown files of their repos on
    /// GitHub.
    static let showsGitHub = "showsGitHub"
}

@MainActor
final class GitHubAccount: ObservableObject {
    static let shared = GitHubAccount()

    @Published private(set) var token: String?
    /// The code to type at github.com while signing in.
    @Published private(set) var code: GitHubRepos.DeviceCode? {
        didSet {
            guard code != oldValue else { return }
            if let code {
                CodeWindow.show(.init(
                    title: "Sign in to GitHub",
                    code: code.user_code,
                    steps: ["The code is copied. On the GitHub page, paste it and press Continue.",
                            "Press Authorize Documents. This window closes by itself."],
                    expires: Date().addingTimeInterval(TimeInterval(code.expires_in)),
                    page: URL(string: code.verification_uri),
                    pageTitle: "Open GitHub",
                    closed: { [weak self] in self?.cancel() }))
            } else {
                CodeWindow.close()
            }
        }
    }
    @Published var problem: String?
    private var waiting: Task<Void, Never>?

    private static let service = "com.davoranic.documents.github"
    private static let account = "github"

    private init() {
        token = Self.readToken()
    }

    var signedIn: Bool { token != nil }

    /// Reads repos: signed in when there is a sign-in, else as anyone.
    var client: GitHubRepos.Client { Self.client(token: token) }

    private static var clients: [String: GitHubRepos.Client] = [:]
    private static func client(token: String?) -> GitHubRepos.Client {
        let key = token ?? ""
        if let made = clients[key] { return made }
        let made = GitHubRepos.Client(token: token)
        clients[key] = made
        return made
    }

    /// Whether Documents has an id on GitHub to sign in with.
    var canSignIn: Bool { !GitHubRepos.clientID().isEmpty }

    func signIn() {
        guard canSignIn else {
            problem = "Signing in to GitHub is not set up in this copy of Documents yet. Public repos still work."
            return
        }
        problem = nil
        waiting?.cancel()
        let signIn = GitHubRepos.SignIn(clientID: GitHubRepos.clientID())
        waiting = Task {
            do {
                let code = try await signIn.start()
                self.code = code
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.user_code, forType: .string)
                if let page = URL(string: code.verification_uri) { NSWorkspace.shared.open(page) }
                var pause = max(code.interval, 5)
                let ends = Date().addingTimeInterval(TimeInterval(code.expires_in))
                while !Task.isCancelled, Date() < ends {
                    try await Task.sleep(for: .seconds(pause))
                    switch try await signIn.check(code) {
                    case .signedIn(let token):
                        Self.keep(token)
                        self.token = token
                        self.code = nil
                        return
                    case .notYet: continue
                    case .slowDown: pause += 5
                    case .ended(let why):
                        self.problem = why
                        self.code = nil
                        return
                    }
                }
                self.code = nil
            } catch is CancellationError {
                self.code = nil
            } catch {
                self.problem = error.localizedDescription
                self.code = nil
            }
        }
    }

    func cancel() {
        waiting?.cancel()
        code = nil
    }

    func signOut() {
        waiting?.cancel()
        code = nil
        Self.keep(nil)
        token = nil
    }

    // MARK: Keychain

    private static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }

    private static func keep(_ token: String?) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(match as CFDictionary)
        guard let token else { return }
        var add = match
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrLabel as String] = "Documents: GitHub sign-in"
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// The GitHub switch under "More sources", with signing in under it.
struct GitHubToggle: View {
    @AppStorage(Defaults.showsGitHub) private var on = false
    @ObservedObject var account = GitHubAccount.shared
    var compact = false

    private var state: String {
        if account.code != nil { return "Approve the code on github.com" }
        if account.signedIn { return "Signed in · public and private repos" }
        return "Skills and Markdown files from each project's repo on GitHub"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("GitHub")
                    Text(state)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(DrawnSwitch())
            if on {
                if let code = account.code {
                    HStack(spacing: 8) {
                        Text(code.user_code)
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                        Text("copied · paste it on the GitHub page that opened")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { account.cancel() }
                            .controlSize(.small)
                    }
                } else if account.signedIn {
                    HStack {
                        Spacer()
                        Button("Sign Out of GitHub") { account.signOut() }
                            .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("Public repos work now. Sign in for private ones and a higher limit.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Sign In…") { account.signIn() }
                            .controlSize(.small)
                    }
                }
                if let problem = account.problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
