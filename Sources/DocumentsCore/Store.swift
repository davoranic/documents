//  Store.swift
//  Where the shelf keeps its links: one data file, shared with the Rust apps.
//
//  This is a port of `src/store.rs`. It reads and writes the very same
//  `links.json`, takes the same `links.lock` file lock, and replaces the file
//  by writing `links.tmp` and renaming it, so the Swift shelf, the Rust shelf
//  and the Claude connector can all be running at once.

import Foundation

public enum Limits {
    public static let maxURL = 2048
    public static let maxTitle = 300
}

/// One saved document link.
public struct Document: Codable, Identifiable, Equatable, Hashable {
    public var id: UInt64
    public var url: String
    /// Empty until the document's real name is known.
    public var title: String
    /// Seconds since 1970.
    public var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, url, title
        case createdAt = "created_at"
    }

    public init(id: UInt64, url: String, title: String, createdAt: Int64) {
        self.id = id
        self.url = url
        self.title = title
        self.createdAt = createdAt
    }
}

/// The whole file. Property order is the order it is written back in, which
/// keeps the file looking the same as the one Rust writes.
private struct ShelfData: Codable {
    var nextId: UInt64 = 0
    var links: [Document] = []

    enum CodingKeys: String, CodingKey {
        case nextId = "next_id"
        case links
    }
}

public enum StoreError: LocalizedError {
    case damaged(String)
    case unreadable(String)
    case unwritable(String)

    public var errorDescription: String? {
        switch self {
        case .damaged(let why): return "the shelf file is damaged: \(why)"
        case .unreadable(let why): return why
        case .unwritable(let why): return why
        }
    }
}

/// The shelf's data file, with every change made under a shared lock.
public struct Store {
    public let path: URL

    public init(path: URL) {
        self.path = path
    }

    /// `SHELF_DATA` if it is set, else `links.json` beside the app's data.
    public static func defaultPath() -> URL {
        if let set = ProcessInfo.processInfo.environment["SHELF_DATA"], !set.isEmpty {
            return URL(fileURLWithPath: (set as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("links.json")
    }

    private var lockPath: URL { path.deletingPathExtension().appendingPathExtension("lock") }
    private var tempPath: URL { path.deletingPathExtension().appendingPathExtension("tmp") }

    /// The file that remembers where the small shelf sits.
    public var placePath: URL { path.deletingLastPathComponent().appendingPathComponent("documents-place.json") }

    private func read() throws -> ShelfData {
        guard let bytes = FileManager.default.contents(atPath: path.path) else { return ShelfData() }
        let text = String(decoding: bytes, as: UTF8.self)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ShelfData() }
        do {
            return try JSONDecoder().decode(ShelfData.self, from: bytes)
        } catch {
            throw StoreError.damaged(error.localizedDescription)
        }
    }

    /// Applies one change under the lock every program that uses the file takes.
    @discardableResult
    private func change<T>(_ apply: (inout ShelfData) -> T) throws -> T {
        let fd = open(lockPath.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw StoreError.unwritable("the shelf could not be locked: \(String(cString: strerror(errno)))")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else {
            throw StoreError.unwritable("the shelf could not be locked: \(String(cString: strerror(errno)))")
        }

        var data = try read()
        let result = apply(&data)

        // Write beside the file, then swap it in, so readers never see half a file.
        let text = Self.written(data)
        do {
            try text.write(to: tempPath, atomically: false, encoding: .utf8)
            // The shelf holds private addresses: only its owner reads it.
            Links.keepPrivate(tempPath)
        } catch {
            throw StoreError.unwritable(error.localizedDescription)
        }
        guard Darwin.rename(tempPath.path, path.path) == 0 else {
            throw StoreError.unwritable("the shelf could not be saved: \(String(cString: strerror(errno)))")
        }
        return result
    }

    /// The file as Rust writes it: two-space indent, `": "` between a name and
    /// its value, fields in the order they are declared, and a closing newline.
    /// Swift's own JSON writer puts `" : "` and orders the fields as it likes,
    /// which would churn the file every time a Swift and a Rust app took turns.
    private static func written(_ data: ShelfData) -> String {
        var out = "{\n  \"next_id\": \(data.nextId),\n  \"links\": "
        if data.links.isEmpty {
            out += "[]\n}\n"
            return out
        }
        out += "[\n"
        for (at, link) in data.links.enumerated() {
            out += "    {\n"
            out += "      \"id\": \(link.id),\n"
            out += "      \"url\": \(quoted(link.url)),\n"
            out += "      \"title\": \(quoted(link.title)),\n"
            out += "      \"created_at\": \(link.createdAt)\n"
            out += at == data.links.count - 1 ? "    }\n" : "    },\n"
        }
        out += "  ]\n}\n"
        return out
    }

    /// A JSON string, escaped the way serde_json escapes one: quotes, the
    /// backslash and the control characters, and nothing else.
    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// Every link, newest first.
    public func list() throws -> [Document] {
        try read().links.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    public func get(_ id: UInt64) throws -> Document? {
        try read().links.first { $0.id == id }
    }

    public func title(forURL url: String) throws -> String? {
        try read().links.first { $0.url == url }?.title
    }

    /// Saves a link. Returns the stored link and whether it was already there.
    @discardableResult
    public func add(url: String, title: String) throws -> (link: Document, already: Bool) {
        try change { data in
            if let existing = data.links.first(where: { $0.url == url }) { return (existing, true) }
            let id = max(data.nextId, (data.links.map(\.id).max() ?? 0) + 1)
            data.nextId = id + 1
            let link = Document(id: id, url: url, title: title, createdAt: Int64(Date().timeIntervalSince1970))
            data.links.append(link)
            return (link, false)
        }
    }

    /// Sets a link's name. Returns the updated link, or nil if there is no such link.
    @discardableResult
    public func rename(_ id: UInt64, to title: String) throws -> Document? {
        try change { data in
            guard let at = data.links.firstIndex(where: { $0.id == id }) else { return nil }
            data.links[at].title = title
            return data.links[at]
        }
    }

    /// Names a link only if it has no name yet. Returns whether anything changed.
    @discardableResult
    public func nameIfUntitled(url: String, title: String) throws -> Bool {
        guard try self.title(forURL: url) == "" else { return false }
        return try change { data in
            guard let at = data.links.firstIndex(where: { $0.url == url && $0.title.isEmpty }) else { return false }
            data.links[at].title = title
            return true
        }
    }

    /// Removes a link. Returns whether there was one to remove.
    @discardableResult
    public func remove(_ id: UInt64) throws -> Bool {
        guard try get(id) != nil else { return false }
        return try change { data in
            let before = data.links.count
            data.links.removeAll { $0.id == id }
            return data.links.count != before
        }
    }
}

// MARK: - Reading links and naming them

public enum Links {
    /// Accepts only plain http(s) links, so nothing like `javascript:` is stored.
    public static func valid(_ url: String) -> Bool {
        let rest: Substring?
        if url.hasPrefix("https://") { rest = url.dropFirst(8) }
        else if url.hasPrefix("http://") { rest = url.dropFirst(7) }
        else { rest = nil }
        guard let rest, !rest.isEmpty, url.count <= Limits.maxURL else { return false }
        return !url.contains { $0.isWhitespace || $0.unicodeScalars.allSatisfy(CharacterSet.controlCharacters.contains) }
    }

    /// Every web link found in a piece of text, in order, without repeats.
    public static func found(in text: String) -> [String] {
        var found: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace || "<>\"'".contains($0) }) {
            guard let start = word.range(of: "https://")?.lowerBound ?? word.range(of: "http://")?.lowerBound
            else { continue }
            let url = String(word[start...])
            if valid(url), !found.contains(url) { found.append(url) }
        }
        return found
    }

    public static func cleanTitle(_ raw: String) -> String {
        String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Limits.maxTitle))
    }

    /// The address without its `#…` part or a trailing slash, for comparing pages.
    public static func pageKey(_ url: String) -> String {
        var key = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// Whether an address is a document's own page — the only kind of page
    /// whose bar is worth hiding. Judged by the address alone, so that it is
    /// known before the page is drawn: anything judged from the page's title
    /// would only be known once it is already being read, and acting on it
    /// then would move the page under the reader.
    /// Makes a file readable and writable by its owner alone.
    public static func keepPrivate(_ file: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public static func isDocumentAddress(_ url: String) -> Bool {
        url.hasPrefix("https://claude.ai/artifact/")
    }

    /// Turns a page title into a document name, or nil when the title is only
    /// the site's own name or a sign-in page.
    public static func docName(fromPageTitle pageTitle: String) -> String? {
        var name = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Claude", " | Claude", " – Claude", " — Claude"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = name.lowercased()
        let generic = name.isEmpty
            || ["claude", "claude artifact", "untitled", "loading", "just a moment..."].contains(lower)
            || ["sign in", "log in", "login", "sign up"].contains { lower.contains($0) }
        return generic ? nil : cleanTitle(name)
    }

    /// What to show for a link that has no name yet.
    public static func displayName(_ link: Document) -> String {
        if !link.title.isEmpty { return link.title }
        let rest = pageKey(link.url).components(separatedBy: "://").dropFirst().first ?? ""
        var parts = rest.split(separator: "/").filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        var host = String(parts.removeFirst())
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        guard let last = parts.last else { return host }
        // An id like "Xk3mPq8RtYw2ZnB5cVd7Lh" is not a name anyone can read.
        if last.count >= 16, last.allSatisfy({ $0.isASCII && $0.isLetter || $0.isASCII && $0.isNumber }) {
            return "Untitled"
        }
        return String(last)
    }

    /// Whether a page is the document itself, rather than the site's sign-in
    /// page or something else it sent us to. Only a document page carries the
    /// bar above it that a document window hides.
    /// Whether an address is a document's own page, judged by the address
    /// alone. This is what can be known before a page has loaded, so it is

    /// The website a link points at, e.g. `claude.ai`.
    public static func host(of url: String) -> String {
        let rest = url.components(separatedBy: "://").dropFirst().first ?? ""
        var host = rest.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? ""
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }
}

// MARK: - Reaching the running app

public enum Shelf {
    /// Where the shelf app listens for the connector. The first one is the name
    /// the Rust apps use; the second is this app's own, used when one of those
    /// already holds the first.
    public static var socketPaths: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [
            home.appendingPathComponent(".documents-shelf.sock"),
            home.appendingPathComponent(".documents-shelf-swift.sock"),
        ]
    }
}
