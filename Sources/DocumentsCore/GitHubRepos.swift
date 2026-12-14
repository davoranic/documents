//  GitHubRepos.swift
//  Repo files read from a repo on GitHub, for a project with no folder of
//  its repo on this Mac: the same skills and Markdown files, read live.
//
//  Public repos are read without signing in (GitHub allows 60 requests an
//  hour that way). Signing in, by GitHub's device sign-in, raises that and
//  opens private repos. The app talks only to GitHub.

import Foundation

public enum GitHubRepos {
    /// The id GitHub gave Documents as an app, for signing in. Public, not a
    /// secret: Documents' OAuth app on GitHub.
    /// `DOCUMENTS_GITHUB_CLIENT_ID` names another for tests.
    public static let usualClientID = "Ov23liR8slUSLwogat79"

    public static func clientID(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let set = environment["DOCUMENTS_GITHUB_CLIENT_ID"], !set.isEmpty { return set }
        return usualClientID
    }

    /// `owner/name` from a repo's address, however it is pasted.
    public static func repoName(from typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "git@github.com:", "ssh://git@github.com/", "www."] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.lowercased().hasPrefix("github.com/") { text.removeFirst("github.com/".count) }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let (owner, name) = (parts[0], parts[1])
        guard !owner.isEmpty, !name.isEmpty,
              owner.unicodeScalars.allSatisfy(allowed.contains), name.unicodeScalars.allSatisfy(allowed.contains),
              name != ".", name != ".." else { return nil }
        return "\(owner)/\(name)"
    }

    public enum Problem: LocalizedError, Equatable {
        case notFound
        case signInNeeded
        case limitReached
        case unreachable(String)
        case refused(Int)

        public var errorDescription: String? {
            switch self {
            case .notFound: return "GitHub has no such repo, or it is private: sign in to GitHub in Settings."
            case .signInNeeded: return "GitHub asks to sign in again: Settings → Connectors → GitHub."
            case .limitReached: return "GitHub's limit for this hour is reached. Signing in to GitHub raises it."
            case .unreachable(let why): return "GitHub could not be reached: \(why)"
            case .refused(let status): return "GitHub said no (\(status))."
            }
        }
    }

    // MARK: - Reading a repo

    public final class Client: @unchecked Sendable {
        public let token: String?
        let session: URLSession
        let api: URL
        /// Answers kept with their tags, so a file that has not changed is
        /// not fetched again (and does not count against GitHub's limit).
        private var kept: [URL: (tag: String, data: Data)] = [:]
        private let lock = NSLock()

        public init(token: String?, session: URLSession = .shared, api: URL = URL(string: "https://api.github.com")!) {
            self.token = token
            self.session = session
            self.api = api
        }

        func get(_ path: String, query: String? = nil, raw: Bool = false) async throws -> Data {
            var parts = URLComponents(url: api, resolvingAgainstBaseURL: false)!
            parts.percentEncodedPath = path
            parts.percentEncodedQuery = query
            let url = parts.url!
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue(raw ? "application/vnd.github.raw" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let before = lock.withLock { kept[url] }
            if let before { request.setValue(before.tag, forHTTPHeaderField: "If-None-Match") }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw Problem.unreachable(error.localizedDescription)
            }
            let http = response as? HTTPURLResponse
            switch http?.statusCode ?? 0 {
            case 200:
                if let tag = http?.value(forHTTPHeaderField: "ETag") { lock.withLock { kept[url] = (tag, data) } }
                return data
            case 304:
                if let before { return before.data }
                throw Problem.refused(304)
            case 401: throw Problem.signInNeeded
            case 403, 429:
                if http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http?.statusCode == 429 {
                    throw Problem.limitReached
                }
                throw Problem.refused(http?.statusCode ?? 403)
            case 404: throw Problem.notFound
            case let status: throw Problem.refused(status)
            }
        }

        static func encoded(_ path: String) -> String {
            path.split(separator: "/", omittingEmptySubsequences: false).map {
                String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? String($0)
            }.joined(separator: "/")
        }

        /// The skills and Markdown files in a repo, by the same rules as a
        /// folder on this Mac. A skill's name and description are read from
        /// its file; a file is named by its path.
        public func scan(_ repo: String) async throws -> RepoFiles.Found {
            struct Info: Decodable { var default_branch: String }
            struct Tree: Decodable {
                struct Entry: Decodable { var path: String; var type: String; var size: Int? }
                var tree: [Entry]
                var truncated: Bool?
            }
            let info = try JSONDecoder().decode(Info.self, from: try await get("/repos/\(repo)"))
            let tree = try JSONDecoder().decode(Tree.self, from: try await get(
                "/repos/\(repo)/git/trees/\(Self.encoded(info.default_branch))", query: "recursive=1"))
            let blobs = tree.tree.filter { $0.type == "blob" }.map { (path: $0.path, size: $0.size ?? 0) }
            let picked = RepoFiles.pick(blobs)
            var found = RepoFiles.Found()
            found.cutOff = picked.cutOff || tree.truncated == true
            let web = URL(string: "https://github.com/\(repo)/blob/\(Self.encoded(info.default_branch))/")!
            for path in picked.skills {
                let folder = path.split(separator: "/").dropLast().last.map(String.init) ?? path
                let text = (try? await read(repo, path)) ?? ""
                let head = RepoFiles.frontMatter(text)
                found.skills.append(.init(kind: .skill, url: web.appendingPathComponent(path), path: path,
                                          name: head["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder,
                                          summary: head["description"] ?? "", github: repo))
            }
            for path in picked.files {
                let name = path.split(separator: "/").last.map(String.init) ?? path
                found.files.append(.init(kind: .file, url: web.appendingPathComponent(path), path: path, name: name, github: repo))
            }
            return found
        }

        /// One file's text.
        public func read(_ repo: String, _ path: String) async throws -> String {
            let data = try await get("/repos/\(repo)/contents/\(Self.encoded(path))", raw: true)
            guard data.count <= RepoFiles.largest else { return "_This file is too large to show here._" }
            return String(decoding: data, as: UTF8.self)
        }
    }

    // MARK: - Signing in (GitHub's device sign-in)

    public struct DeviceCode: Decodable, Equatable {
        public var device_code: String
        public var user_code: String
        public var verification_uri: String
        public var expires_in: Int
        public var interval: Int
    }

    public enum Waiting: Equatable {
        case signedIn(String)
        case notYet
        case slowDown
        case ended(String)
    }

    public struct SignIn {
        public var clientID: String
        var session: URLSession
        var site: URL

        public init(clientID: String, session: URLSession = .shared, site: URL = URL(string: "https://github.com")!) {
            self.clientID = clientID
            self.session = session
            self.site = site
        }

        private func post(_ path: String, _ fields: [String: String]) async throws -> [String: Any] {
            var request = URLRequest(url: site.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var parts = URLComponents()
            parts.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = Data((parts.percentEncodedQuery ?? "").utf8)
            let data: Data
            do {
                (data, _) = try await session.data(for: request)
            } catch {
                throw Problem.unreachable(error.localizedDescription)
            }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }

        /// A code for the person to type at github.com/login/device.
        /// `repo` reads private repos too; GitHub has no narrower choice for
        /// that in this kind of sign-in.
        public func start(scope: String = "repo") async throws -> DeviceCode {
            let answer = try await post("login/device/code", ["client_id": clientID, "scope": scope])
            guard let data = try? JSONSerialization.data(withJSONObject: answer),
                  let code = try? JSONDecoder().decode(DeviceCode.self, from: data) else {
                throw Problem.refused(400)
            }
            return code
        }

        /// Asks once whether the person has approved the code yet.
        public func check(_ code: DeviceCode) async throws -> Waiting {
            let answer = try await post("login/oauth/access_token", [
                "client_id": clientID, "device_code": code.device_code,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            if let token = answer["access_token"] as? String { return .signedIn(token) }
            switch answer["error"] as? String {
            case "authorization_pending": return .notYet
            case "slow_down": return .slowDown
            case "expired_token": return .ended("The code ran out. Try again.")
            case "access_denied": return .ended("Signing in was cancelled on GitHub.")
            case let other: return .ended(other.map { "GitHub said: \($0)" } ?? "GitHub did not answer as expected.")
            }
        }
    }
}
