//  WebConnector.swift
//  The Mac's side of the Documents connector on the web (`connector/`).
//
//  Claude on the claude.ai website, in its apps and on a phone cannot reach
//  this Mac, so a link it saves waits at the connector. The app pairs with
//  the connector once, then collects what is waiting whenever it opens or
//  comes forward, and puts it on the shelf the same way documents-mcp does.
//
//  What the pairing needs is kept beside the shelf file in
//  `web-connector.json`, readable by this user only, like the shelf itself.

import Foundation

public enum WebConnector {
    /// Where the connector is, unless `DOCUMENTS_CONNECTOR` names another.
    public static let usualAddress = URL(string: "https://connect.documents.davoranic.com")!

    public static func address(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let set = environment["DOCUMENTS_CONNECTOR"], let url = URL(string: set), url.scheme != nil { return url }
        return usualAddress
    }

    /// A link Claude saved, waiting to be collected.
    public struct Item: Codable, Equatable {
        public var id: String
        public var url: String
        public var title: String
        public var project: String?
        public var type: String?
        public var savedAt: Int64?

        public init(id: String, url: String, title: String, project: String? = nil, type: String? = nil, savedAt: Int64? = nil) {
            self.id = id
            self.url = url
            self.title = title
            self.project = project
            self.type = type
            self.savedAt = savedAt
        }
    }

    /// What this Mac keeps to stay paired.
    public struct Pairing: Codable, Equatable {
        public var address: String
        public var deviceToken: String
        public init(address: String, deviceToken: String) {
            self.address = address
            self.deviceToken = deviceToken
        }
    }

    /// A pairing code to type into Claude's sign-in page, and where to point Claude.
    public struct Code: Equatable {
        public var code: String
        public var connectorAddress: String
        public var expires: Date
        public init(code: String, connectorAddress: String, expires: Date) {
            self.code = code
            self.connectorAddress = connectorAddress
            self.expires = expires
        }
    }

    /// What the connector has seen of Claude. A paired Mac says nothing about
    /// Claude: it may never have signed in, or have been disconnected since,
    /// which Claude does not tell the connector.
    public struct Status: Codable, Equatable {
        /// Milliseconds; when a code was last typed into Claude.
        public var signedInAt: Int64?
        /// Seconds; when Claude last came to the connector.
        public var seenAt: Int64?
        public init(signedInAt: Int64? = nil, seenAt: Int64? = nil) {
            self.signedInAt = signedInAt
            self.seenAt = seenAt
        }

        public func says(now: Date = Date()) -> String {
            guard let seenAt else { return "Claude has not used it yet" }
            let seen = Date(timeIntervalSince1970: TimeInterval(seenAt))
            if now.timeIntervalSince(seen) < 60 { return "Claude last used it just now" }
            let words = RelativeDateTimeFormatter()
            return "Claude last used it \(words.localizedString(for: seen, relativeTo: now))"
        }
    }

    public enum Problem: LocalizedError {
        case unreachable(String)
        case refused(Int)
        case notPaired

        public var errorDescription: String? {
            switch self {
            case .unreachable(let why): return "The connector could not be reached: \(why)"
            case .refused(let status): return "The connector said no (\(status))."
            case .notPaired: return "This Mac is no longer paired. Pair it again."
            }
        }
    }

    // MARK: - Keeping the pairing

    public static func pairingFile(beside store: Store) -> URL {
        store.path.deletingLastPathComponent().appendingPathComponent("web-connector.json")
    }

    public static func readPairing(beside store: Store) -> Pairing? {
        guard let bytes = FileManager.default.contents(atPath: pairingFile(beside: store).path) else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: bytes)
    }

    public static func keep(_ pairing: Pairing?, beside store: Store) throws {
        let file = pairingFile(beside: store)
        guard let pairing else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try JSONEncoder().encode(pairing).write(to: file, options: .atomic)
        Links.keepPrivate(file)
    }

    // MARK: - Putting collected links on the shelf

    /// Puts collected links on the shelf: the link with its name, in the
    /// project Claude gave when there is one, as the type Claude gave when
    /// the shelf has it. Gives back the ids that are dealt with, including
    /// any that could never be saved, so the connector can forget them.
    public static func deliver(_ items: [Item], to store: Store) -> [String] {
        let filing = Filing(beside: store)
        var done: [String] = []
        for item in items {
            let url = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = Links.cleanTitle(item.title)
            guard Links.valid(url) else {
                done.append(item.id) // never going to fit: let it go
                continue
            }
            do {
                let (document, existing) = try store.add(url: url, title: title)
                if existing, document.title.isEmpty, !title.isEmpty {
                    _ = try store.rename(document.id, to: title)
                }
                let key = Links.pageKey(document.url)
                let project = Links.cleanTitle(item.project ?? "")
                // A project Claude named goes with a new link, or one never put anywhere.
                if !project.isEmpty, !existing || filing.read().filed[key] == nil {
                    try filing.file(document.url, in: project)
                }
                let wanted = Links.cleanTitle(item.type ?? "")
                if !wanted.isEmpty,
                   let type = filing.read().kindNames.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) {
                    try filing.change { $0.kind[key] = type }
                }
                done.append(item.id)
            } catch {
                // Left waiting, to be tried again next time.
                continue
            }
        }
        return done
    }

    // MARK: - Talking to the connector

    public struct Client {
        public var address: URL
        public var deviceToken: String?
        var session: URLSession

        public init(address: URL, deviceToken: String? = nil, session: URLSession = .shared) {
            self.address = address
            self.deviceToken = deviceToken
            self.session = session
        }

        private func send(_ path: String, method: String, body: Any? = nil) async throws -> Data {
            var request = URLRequest(url: address.appendingPathComponent(path))
            request.httpMethod = method
            request.timeoutInterval = 20
            if let deviceToken { request.setValue("Bearer \(deviceToken)", forHTTPHeaderField: "Authorization") }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw Problem.unreachable(error.localizedDescription)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { throw Problem.notPaired }
            guard (200..<300).contains(status) else { throw Problem.refused(status) }
            return data
        }

        /// A new pairing code; for a Mac not yet paired, its token as well.
        public func pair() async throws -> (code: Code, deviceToken: String?) {
            struct Answer: Decodable {
                var deviceToken: String?
                var code: String
                var expiresIn: Double
                var address: String
            }
            let answer = try JSONDecoder().decode(Answer.self, from: try await send("device/pair", method: "POST", body: [String: String]()))
            return (Code(code: answer.code, connectorAddress: answer.address,
                         expires: Date().addingTimeInterval(answer.expiresIn)), answer.deviceToken)
        }

        public func status() async throws -> Status {
            try JSONDecoder().decode(Status.self, from: try await send("device/status", method: "GET"))
        }

        public func waiting() async throws -> [Item] {
            struct Answer: Decodable { var links: [Item] }
            return try JSONDecoder().decode(Answer.self, from: try await send("device/inbox", method: "GET")).links
        }

        public func collected(_ ids: [String]) async throws {
            guard !ids.isEmpty else { return }
            _ = try await send("device/inbox/collected", method: "POST", body: ["ids": ids])
        }

        public func report(projects: [String]) async throws {
            _ = try await send("device/projects", method: "PUT", body: ["projects": projects])
        }

        public func forget() async throws {
            _ = try await send("device", method: "DELETE")
        }
    }

    /// Collects what is waiting and puts it on the shelf; tells the connector
    /// the shelf's projects so Claude can file by them. Gives back how many
    /// links arrived.
    public static func collect(with client: Client, into store: Store) async throws -> Int {
        let items = try await client.waiting()
        let done = deliver(items, to: store)
        try await client.collected(done)
        try? await client.report(projects: Filing(beside: store).read().names)
        return done.count
    }
}
