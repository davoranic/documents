//  OfflineCopies.swift
//  A read-only copy of each document that has been opened, for reading it
//  with no connection.
//
//  A copy is the document as it was last seen: a web archive of the frame
//  that holds the document on its claude.ai page, with its fonts, styles and
//  pictures. It is shown with the page's own scripts switched off, so what
//  comes back is a faithful frozen picture, not a working page.
//
//  Copies live in the app's own Application Support folder, under
//  "Offline copies", in a folder for each shelf file and within it one per
//  document, all named by digests. Never beside the shelf file: that can sit
//  in a project folder, and copies must not end up in a repository or in
//  iCloud. Everything is for the owner only, and kept out of backups: a copy
//  may hold private content and can always be fetched again.

import Foundation
import CryptoKit

public struct OfflineCopies {
    /// The most one document's copy may take.
    public static let largestCopy = 25 * 1024 * 1024
    /// The most all copies together may take. Past it, the copies opened
    /// longest ago are let go first.
    public static let mostInAll = 500 * 1024 * 1024
    /// The folder's name beside the shelf file.
    public static let folderName = "Offline copies"

    /// What is known about one saved copy.
    public struct Copy: Codable, Equatable {
        /// The document's address, as the shelf has it.
        public var url: String
        /// The document's version when it was saved: part of the address of
        /// the frame that holds it on Claude's page. Nil when it was not
        /// known, in which case the copy is saved again on every open.
        public var version: String?
        /// When the copy was saved, and when it was last opened or shown.
        public var savedAt: Double
        public var openedAt: Double
        public var bytes: Int
        /// The whole page was kept, not just the document's frame, because
        /// the frame could not be found in it.
        public var wholePage: Bool

        public var saved: Date { Date(timeIntervalSince1970: savedAt) }
    }

    public enum Problem: Error, Equatable, LocalizedError {
        case tooLarge(Int)
        case empty

        public var errorDescription: String? {
            switch self {
            case .tooLarge(let bytes): return "The copy is too large to keep (\(bytes / 1_048_576) MB)."
            case .empty: return "There was nothing to keep."
            }
        }
    }

    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// The copies that belong with a shelf file. Each shelf file has its own,
    /// so a test run with a shelf of its own never touches the real copies.
    public init(for store: Store, library: URL = OfflineCopies.library) {
        let shelf = SHA256.hash(data: Data(store.path.standardizedFileURL.path.utf8))
        self.folder = library.appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent("shelf-" + shelf.prefix(8).map { String(format: "%02x", $0) }.joined(),
                                    isDirectory: true)
    }

    /// The app's own Application Support folder.
    public static var library: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Documents Shelf", isDirectory: true)
    }

    // MARK: - Where a copy is

    /// A document's folder name: a digest of its address, so no title or
    /// address shows in the file names.
    public static func key(_ url: String) -> String {
        let digest = SHA256.hash(data: Data(Links.pageKey(url).utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func place(_ url: String) -> URL {
        folder.appendingPathComponent(Self.key(url), isDirectory: true)
    }

    private func infoFile(_ url: String) -> URL { place(url).appendingPathComponent("copy.json") }
    private func archiveFile(_ url: String) -> URL { place(url).appendingPathComponent("copy.webarchive") }
    private func drawingsFile(_ url: String) -> URL { place(url).appendingPathComponent("drawings.json") }

    // MARK: - Reading

    /// What is known about a document's copy, or nil when it has none.
    public func copy(of url: String) -> Copy? {
        guard let bytes = FileManager.default.contents(atPath: infoFile(url).path),
              let copy = try? JSONDecoder().decode(Copy.self, from: bytes),
              FileManager.default.fileExists(atPath: archiveFile(url).path) else { return nil }
        return copy
    }

    /// The saved web archive itself.
    public func archive(of url: String) -> Data? {
        guard copy(of: url) != nil else { return nil }
        return FileManager.default.contents(atPath: archiveFile(url).path)
    }

    /// Pictures of the document's canvas drawings, in the order the canvases
    /// come in the page. A web archive keeps a canvas but not what is drawn
    /// on it, so these are put back over it when the copy is shown.
    public func drawings(of url: String) -> [String?] {
        guard let bytes = FileManager.default.contents(atPath: drawingsFile(url).path),
              let list = try? JSONDecoder().decode([String?].self, from: bytes) else { return [] }
        return list
    }

    /// Whether the copy is of this version of the document, so need not be
    /// saved again. An unknown version is never current.
    public func isCurrent(_ url: String, version: String?) -> Bool {
        guard let version, let saved = copy(of: url)?.version else { return false }
        return saved == version
    }

    /// Every copy there is, by its folder's name.
    public func all() -> [String: Copy] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var found: [String: Copy] = [:]
        for name in names {
            let info = folder.appendingPathComponent(name).appendingPathComponent("copy.json")
            if let bytes = FileManager.default.contents(atPath: info.path),
               let copy = try? JSONDecoder().decode(Copy.self, from: bytes) {
                found[name] = copy
            }
        }
        return found
    }

    /// How much room all copies take.
    public func totalBytes() -> Int {
        all().values.reduce(0) { $0 + $1.bytes }
    }

    // MARK: - Writing

    /// Keeps a document's copy, in place of any it had. Copies past the
    /// overall limit are let go afterwards, the ones opened longest ago first.
    @discardableResult
    public func save(_ archive: Data, of url: String, version: String?, wholePage: Bool = false,
                     drawings: [String?] = [], now: Date = Date()) throws -> Copy {
        guard !archive.isEmpty else { throw Problem.empty }
        let pictures = drawings.contains { $0 != nil } ? (try? JSONEncoder().encode(drawings)) : nil
        let bytes = archive.count + (pictures?.count ?? 0)
        guard bytes <= Self.largestCopy else { throw Problem.tooLarge(bytes) }
        try makeFolder(folder)
        try makeFolder(place(url))
        let copy = Copy(url: Links.pageKey(url), version: version, savedAt: now.timeIntervalSince1970,
                        openedAt: now.timeIntervalSince1970, bytes: bytes, wholePage: wholePage)
        try write(archive, to: archiveFile(url))
        if let pictures {
            try write(pictures, to: drawingsFile(url))
        } else {
            try? FileManager.default.removeItem(at: drawingsFile(url))
        }
        try write(JSONEncoder().encode(copy), to: infoFile(url))
        trim(keeping: Self.key(url))
        return copy
    }

    /// Notes that a copy was opened or shown, so it is let go last.
    public func touch(_ url: String, now: Date = Date()) {
        guard var copy = copy(of: url) else { return }
        copy.openedAt = now.timeIntervalSince1970
        if let bytes = try? JSONEncoder().encode(copy) { try? write(bytes, to: infoFile(url)) }
    }

    /// Lets one document's copy go.
    public func remove(_ url: String) {
        try? FileManager.default.removeItem(at: place(url))
    }

    /// Lets go every copy whose document is no longer on the shelf.
    public func keepOnly(_ urls: [String]) {
        let wanted = Set(urls.map(Self.key))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !wanted.contains(name) && !name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Lets every copy go, as when copies are switched off.
    public func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets go the copies opened longest ago until all of them fit in
    /// `limit`. The one just saved, if named, is kept whatever happens.
    public func trim(limit: Int = OfflineCopies.mostInAll, keeping kept: String? = nil) {
        var copies = all().sorted { $0.value.openedAt < $1.value.openedAt }
        var total = copies.reduce(0) { $0 + $1.value.bytes }
        while total > limit, let oldest = copies.first {
            copies.removeFirst()
            guard oldest.key != kept else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(oldest.key))
            total -= oldest.value.bytes
        }
    }

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        if url == folder {
            // The folder above this shelf's copies too: no copy is backed up.
            for var marked in [url, url.deletingLastPathComponent()] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marked.path)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? marked.setResourceValues(values)
            }
        }
    }

    /// Writes beside the file and then moves into place, so a copy is never
    /// left half written, and leaves it readable by its owner alone.
    private func write(_ data: Data, to file: URL) throws {
        let temp = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".tmp")
        FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try data.write(to: temp)
        Links.keepPrivate(temp)
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: file)
        }
        Links.keepPrivate(file)
    }
}

// MARK: - Reading Claude's page

/// What a claude.ai document page is made of, as far as copies need to know.
///
/// The page at claude.ai/artifact/… is Claude's own frame around the
/// document. The document itself is a frame inside it, served from
/// `<id>.frame.claudeusercontent.com/_f/<version>/`, so the version of what is
/// showing can be read from that frame's address without asking for anything.
/// If Claude changes this, no frame is found: the whole page is kept instead,
/// and the copy is saved again on every open, since its version is unknown.
public enum DocumentArchive {
    /// Whether an address is the frame that holds a document's content.
    public static func isDocumentFrame(_ address: String) -> Bool {
        guard let url = URL(string: address), let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".frame.claudeusercontent.com") && url.path.hasPrefix("/_f/")
    }

    /// The document's version, from the address of the frame that holds it.
    public static func version(fromFrame address: String) -> String? {
        guard isDocumentFrame(address), let url = URL(string: address) else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "_f", !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }

    /// Takes the document's own frame out of a web archive of the whole page,
    /// so the copy is the document alone, without Claude's page around it —
    /// whose scripts would wipe the document when shown with no connection.
    ///
    /// The frame's address loses its `?…` part, which carries a short-lived
    /// pass to the content. Returns nil when the archive has no such frame.
    public static func documentFrame(in archive: Data) -> (archive: Data, address: String)? {
        guard let root = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any]
        else { return nil }
        var found: [[String: Any]] = []
        collect(root, into: &found)
        // The frame with the most in it, if a page ever holds more than one.
        guard var frame = found.max(by: { size($0) < size($1) }),
              var main = frame["WebMainResource"] as? [String: Any],
              let address = main["WebResourceURL"] as? String else { return nil }
        let bare = address.split(separator: "?", maxSplits: 1).first.map(String.init) ?? address
        main["WebResourceURL"] = bare
        frame["WebMainResource"] = main
        frame = withoutScripts(frame)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: frame, format: .binary, options: 0)
        else { return nil }
        return (data, bare)
    }

    /// A copy is shown with scripts off, so the scripts the page loaded are
    /// left out: on Claude's pages they are most of the archive's size.
    static func withoutScripts(_ archive: [String: Any]) -> [String: Any] {
        var archive = archive
        if let resources = archive["WebSubresources"] as? [[String: Any]] {
            archive["WebSubresources"] = resources.filter { resource in
                let type = (resource["WebResourceMIMEType"] as? String ?? "").lowercased()
                return !(type.contains("javascript") || type.contains("ecmascript"))
            }
        }
        if let frames = archive["WebSubframeArchives"] as? [[String: Any]] {
            archive["WebSubframeArchives"] = frames.map(withoutScripts)
        }
        return archive
    }

    private static func collect(_ archive: [String: Any], into found: inout [[String: Any]]) {
        if let main = archive["WebMainResource"] as? [String: Any],
           let address = main["WebResourceURL"] as? String, isDocumentFrame(address) {
            found.append(archive)
        }
        for sub in archive["WebSubframeArchives"] as? [[String: Any]] ?? [] {
            collect(sub, into: &found)
        }
    }

    private static func size(_ archive: [String: Any]) -> Int {
        let main = (archive["WebMainResource"] as? [String: Any])?["WebResourceData"] as? Data
        return main?.count ?? 0
    }
}
