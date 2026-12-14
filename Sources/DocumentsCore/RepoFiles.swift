//  RepoFiles.swift
//  The skills and Markdown files in a project's repo, read live from its
//  folder each time they are shown, so the shelf never holds an old copy.
//
//  What counts:
//    - skills: `SKILL.md` in `.claude/skills/<name>/` or `skills/<name>/`,
//      named by their front matter's `name` and `description`;
//    - repo files: Markdown at the top of the repo (README, CLAUDE.md,
//      AGENTS.md, CHANGELOG, …) and anywhere under `docs/`.
//  What never counts: hidden folders (other than `.claude/skills`), build
//  output, packages fetched from elsewhere, git's own folder, worktrees,
//  links to other places, files over 1 MB. A huge repo is cut off at 200 files.

import Foundation

public enum RepoFiles {
    public struct File: Identifiable, Equatable, Hashable {
        public enum Kind: String { case skill, file }
        public var kind: Kind
        /// The file itself.
        public var url: URL
        /// Where it is in the repo, e.g. `docs/setup.md`.
        public var path: String
        /// A skill's name, or the file's name.
        public var name: String
        /// A skill's description; a file's first heading.
        public var summary: String
        /// Where it is read from on GitHub, for a repo there: `owner/name`.
        public var github: String?
        public var id: String { path }

        public init(kind: Kind, url: URL, path: String, name: String, summary: String = "", github: String? = nil) {
            self.kind = kind
            self.url = url
            self.path = path
            self.name = name
            self.summary = summary
            self.github = github
        }
    }

    public struct Found: Equatable {
        public var skills: [File] = []
        public var files: [File] = []
        /// More were there than are listed.
        public var cutOff = false
        public init() {}
    }

    /// Folders never looked in.
    public static let skipped: Set<String> = [
        "node_modules", ".build", "build", "dist", "out", "DerivedData", "Pods", "Carthage", "vendor",
        "third_party", "target", ".git", ".venv", "venv", "__pycache__", "worktrees",
    ]
    public static let limit = 200
    public static let largest = 1_000_000

    /// Everything worth showing in a repo folder, in a steady order.
    public static func scan(_ repo: URL) -> Found {
        var found = Found()
        let manager = FileManager.default
        var count = 0
        func take(_ file: File) -> Bool {
            guard count < limit else {
                found.cutOff = true
                return false
            }
            count += 1
            if file.kind == .skill { found.skills.append(file) } else { found.files.append(file) }
            return true
        }

        // Skills: one folder down from each place skills live.
        for place in [".claude/skills", "skills"] {
            let folder = repo.appendingPathComponent(place, isDirectory: true)
            let names = (try? manager.contentsOfDirectory(atPath: folder.path))?.sorted() ?? []
            for name in names where !name.hasPrefix(".") {
                let skill = folder.appendingPathComponent(name, isDirectory: true).appendingPathComponent("SKILL.md")
                guard usable(skill) else { continue }
                let head = frontMatter(read(skill) ?? "")
                _ = take(File(kind: .skill, url: skill, path: "\(place)/\(name)/SKILL.md",
                              name: head["name"].flatMap { $0.isEmpty ? nil : $0 } ?? name,
                              summary: head["description"] ?? ""))
            }
        }

        // Markdown at the top of the repo.
        let top = (try? manager.contentsOfDirectory(atPath: repo.path)) ?? []
        for name in top.sorted(by: topOrder) where isMarkdown(name) {
            let file = repo.appendingPathComponent(name)
            guard usable(file) else { continue }
            if !take(File(kind: .file, url: file, path: name, name: name, summary: heading(file))) { break }
        }

        // And anything under docs/.
        let docs = repo.appendingPathComponent("docs", isDirectory: true)
        if let walker = manager.enumerator(at: docs, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            var under: [URL] = []
            for case let item as URL in walker {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true {
                    if skipped.contains(item.lastPathComponent) || walker.level > 4 { walker.skipDescendants() }
                    continue
                }
                if isMarkdown(item.lastPathComponent), usable(item) { under.append(item) }
                if under.count > limit { break }
            }
            let base = repo.standardizedFileURL.path
            for item in under.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                var path = item.standardizedFileURL.path
                if path.hasPrefix(base + "/") { path.removeFirst(base.count + 1) }
                if !take(File(kind: .file, url: item, path: path, name: item.lastPathComponent, summary: heading(item))) { break }
            }
        }
        return found
    }

    /// The same choice made from a list of paths and sizes, as a repo on
    /// GitHub gives them: which are skills, which are repo files, in order.
    public static func pick(_ entries: [(path: String, size: Int)]) -> (skills: [String], files: [String], cutOff: Bool) {
        var skills: [String] = []
        var top: [String] = []
        var docs: [String] = []
        for entry in entries where entry.size <= largest {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard let name = parts.last else { continue }
            if parts.count == 4, parts[0] == ".claude", parts[1] == "skills", name == "SKILL.md", !parts[2].hasPrefix(".") {
                skills.append(entry.path)
            } else if parts.count == 3, parts[0] == "skills", name == "SKILL.md", !parts[1].hasPrefix(".") {
                skills.append(entry.path)
            } else if parts.count == 1, isMarkdown(name) {
                top.append(entry.path)
            } else if parts.first == "docs", parts.count <= 6, isMarkdown(name),
                      !parts.dropLast().contains(where: { $0.hasPrefix(".") || skipped.contains($0) }) {
                docs.append(entry.path)
            }
        }
        func byPath(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        let claudeSkills = skills.filter { $0.hasPrefix(".claude/") }.sorted(by: byPath)
        let plainSkills = skills.filter { !$0.hasPrefix(".claude/") }.sorted(by: byPath)
        var all = (claudeSkills + plainSkills).map { ($0, true) }
            + top.sorted(by: topOrder).map { ($0, false) } + docs.sorted(by: byPath).map { ($0, false) }
        let cutOff = all.count > limit
        all = Array(all.prefix(limit))
        return (all.filter(\.1).map(\.0), all.filter { !$0.1 }.map(\.0), cutOff)
    }

    /// README first, then CLAUDE.md and AGENTS.md, then the rest by name.
    private static func topOrder(_ a: String, _ b: String) -> Bool {
        func rank(_ name: String) -> Int {
            let lower = name.lowercased()
            if lower.hasPrefix("readme") { return 0 }
            if lower == "claude.md" || lower == "agents.md" { return 1 }
            return 2
        }
        let (ra, rb) = (rank(a), rank(b))
        return ra != rb ? ra < rb : a.localizedStandardCompare(b) == .orderedAscending
    }

    /// The first heading in a file's opening lines, as its title.
    static func heading(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let start = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        let body = splitFrontMatter(start).body
        for line in body.split(separator: "\n").prefix(40) where line.hasPrefix("#") {
            let words = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { return String(words.prefix(120)) }
        }
        return ""
    }

    static func isMarkdown(_ name: String) -> Bool {
        let lower = name.lowercased()
        return !lower.hasPrefix(".") && (lower.hasSuffix(".md") || lower.hasSuffix(".markdown"))
    }

    /// A plain file of a readable size: no links elsewhere, nothing huge.
    static func usable(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0) <= largest
    }

    public static func read(_ file: URL) -> String? {
        guard usable(file), let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: - Front matter

    /// The `key: value` lines between a file's opening `---` lines.
    public static func frontMatter(_ text: String) -> [String: String] {
        let (head, _) = splitFrontMatter(text)
        var out: [String: String] = [:]
        var lastKey: String?
        for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(line)
            if let lastKey, raw.hasPrefix(" ") || raw.hasPrefix("\t") {
                // A folded value carried on to the next line.
                let more = raw.trimmingCharacters(in: .whitespaces)
                if !more.isEmpty { out[lastKey] = ((out[lastKey] ?? "") + " " + more).trimmingCharacters(in: .whitespaces) }
                continue
            }
            guard let colon = raw.firstIndex(of: ":") else { continue }
            let key = raw[..<colon].trimmingCharacters(in: .whitespaces)
            var value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value == ">" || value == "|" || value == ">-" || value == "|-" { value = "" }
            if value.count >= 2, let first = value.first, let last = value.last, first == last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            out[key] = value
            lastKey = key
        }
        return out
    }

    /// The front matter and the rest of the text.
    public static func splitFrontMatter(_ text: String) -> (head: String, body: String) {
        let normal = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normal.hasPrefix("---\n") else { return ("", normal) }
        let rest = normal.dropFirst(4)
        guard let end = rest.range(of: "\n---") else { return ("", normal) }
        let head = String(rest[..<end.lowerBound])
        var body = rest[end.upperBound...]
        if let newline = body.firstIndex(of: "\n") { body = body[body.index(after: newline)...] } else { body = "" }
        return (head, String(body))
    }
}
