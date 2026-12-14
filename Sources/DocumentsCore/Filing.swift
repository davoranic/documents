//  Filing.swift
//  Which project each document on the shelf belongs to.
//
//  The shelf file itself is shared with the Rust apps, which would drop any
//  field they do not know, so the filing is kept beside it in a file of its
//  own: `shelf-folders.json`.
//
//  A document's project is decided in this order:
//    1. where it was put — by hand, by Claude naming a project when it saved
//       the link, or by the folder of the chat that made it;
//    2. the first rule whose words appear in the document's name;
//    3. otherwise it is unfiled.
//  Only the first is written down. Rules are read fresh each time, so
//  changing a rule refiles every document that was never put anywhere.

import Foundation

public struct Filing {
    public static let unfiled = "Unfiled"

    public struct Rule: Codable, Equatable {
        public var project: String
        /// Any of these in a document's name files it under the project.
        public var words: [String]

        public init(project: String, words: [String]) {
            self.project = project
            self.words = words
        }
    }

    /// A type of document: a build plan, a standard, a working session. A
    /// document is of the first type one of whose words is in its name.
    public struct Kind: Codable, Equatable {
        public var name: String
        /// Whole words or phrases, in small letters.
        public var words: [String]
        /// The picture beside the type's heading.
        public var symbol: String

        public init(name: String, words: [String], symbol: String) {
            self.name = name
            self.words = words
            self.symbol = symbol
        }
    }

    /// The type of a document that fits none of the others.
    public static let otherKind = "Other"

    /// The types a shelf starts with, in the order they are tried. More
    /// particular types come first: a "build plan" before a "plan", a
    /// "skin review" as a review before a design.
    public static let usualKinds: [Kind] = [
        Kind(name: "Build plans",
             words: ["build plan", "building plan", "execution plan", "build and execution", "wiring plan",
                     "hardening plan", "build orchestration"],
             symbol: "hammer"),
        Kind(name: "Epics", words: ["epic"], symbol: "flag"),
        Kind(name: "Standards and guides",
             words: ["standard", "contract", "rule book", "guide", "policy", "terms", "template", "catalogue",
                     "checklist", "documentation", "walkthrough", "onboarding", "legal"],
             symbol: "checkmark.seal"),
        Kind(name: "Reviews and reports",
             words: ["review", "retro", "report", "gaps", "stress test", "fit check", "inventory", "evaluation",
                     "case study", "market scan", "progress", "cost", "costs"],
             symbol: "magnifyingglass"),
        Kind(name: "Designs and prototypes",
             words: ["mockup", "prototype", "skin", "wordmark", "illustrations", "design system", "concept",
                     "process map", "picker", "lab", "character sheet", "dashboard", "flow draft",
                     "architecture", "data model", "data map"],
             symbol: "paintbrush"),
        Kind(name: "Plans",
             words: ["plan", "proposal", "project brief", "pre work brief", "roadmap", "directions"],
             symbol: "map"),
        Kind(name: "Working sessions",
             words: ["handoff", "hand off", "note", "notes", "today", "tasks", "change list", "walk",
                     "talk track", "questions", "restart", "end to end"],
             symbol: "bubble.left"),
    ]

    /// The order the types are shown in within a project.
    public static let usualKindOrder = ["Build plans", "Plans", "Epics", "Standards and guides",
                                        "Designs and prototypes", "Reviews and reports", "Working sessions"]

    /// A group of projects: the level above them on the shelf's board.
    public struct Area: Codable, Equatable {
        public var name: String
        public var projects: [String]

        public init(name: String, projects: [String]) {
            self.name = name
            self.projects = projects
        }
    }

    /// Where a document stands. The words are the idea loop's: something is
    /// moving, parked, or done.
    public enum State: String, Codable, CaseIterable {
        /// Being worked on or still referred to.
        case current
        /// Set aside on purpose, to come back to.
        case parked
        /// Finished or superseded: kept, but out of the way.
        case done
    }

    /// A document's standing as it is shown.
    public enum Standing: String {
        case inUse = "In use"
        case current = "Current"
        case stale = "Stale"
        case parked = "Parked"
        case archived = "Archived"
    }

    public struct Book: Codable, Equatable {
        /// A document's page address and the state it was given by hand.
        public var status: [String: State] = [:]
        /// When each document was last changed or opened, in seconds since 1970.
        public var seen: [String: Int64] = [:]
        /// A document nobody has given a state goes to the archive after this
        /// many days without being changed or opened. Nought: never.
        public var archiveAfterDays: Int = 60
        /// The areas the projects are gathered under, in the order shown. A
        /// project in none of them is shown under "Other".
        public var areas: [Area] = []
        /// The projects, in the order they are shown.
        public var projects: [String] = []
        /// A chat folder's name, and the project its documents go in. An empty
        /// project means the folder says nothing about its documents.
        public var folders: [String: String] = [:]
        public var rules: [Rule] = []
        /// A document's page address, and the project it was put in.
        public var filed: [String: String] = [:]
        /// A project, and the folder of the repo it is built in ("~" stands
        /// for the home folder). The project's card takes its app icon from
        /// there, and says so when the folder is gone.
        public var repos: [String: String] = [:]
        /// A project, and its repo on GitHub as `owner/name`: where its skills
        /// and Markdown files are read from when there is no folder on this Mac.
        public var github: [String: String] = [:]
        /// The types of document, in the order they are tried.
        public var kinds: [Kind] = Filing.usualKinds
        /// The order the types are shown in. A type not named comes after.
        public var kindOrder: [String] = Filing.usualKindOrder
        /// A document's page address, and the type it was given by hand.
        public var kind: [String: String] = [:]

        public init() {}

        /// The type of a document: the one it was given, or else the first
        /// whose words are in its name, or else "Other".
        public func kind(of link: Document) -> String {
            if let given = kind[Links.pageKey(link.url)], !given.isEmpty { return given }
            // Whole words only, so that "plan" is not found in "explanation".
            let words = link.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            let name = " " + words.joined(separator: " ") + " "
            for type in kinds where type.words.contains(where: { name.contains(" " + $0 + " ") }) {
                return type.name
            }
            return Filing.otherKind
        }

        /// Every type, in the order shown, with "Other" last.
        public var kindNames: [String] {
            let known = kinds.map(\.name)
            let first = kindOrder.filter(known.contains)
            return first + known.filter { !first.contains($0) } + [Filing.otherKind]
        }

        public func symbol(ofKind name: String) -> String {
            kinds.first { $0.name == name }?.symbol ?? "doc"
        }

        /// The folder of a project's repo, if it has been given one.
        public func repo(of project: String) -> URL? {
            guard let path = repos[project], !path.isEmpty else { return nil }
            return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)
        }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            areas = try box.decodeIfPresent([Area].self, forKey: .areas) ?? []
            status = (try? box.decodeIfPresent([String: State].self, forKey: .status)) ?? [:]
            seen = try box.decodeIfPresent([String: Int64].self, forKey: .seen) ?? [:]
            archiveAfterDays = try box.decodeIfPresent(Int.self, forKey: .archiveAfterDays) ?? 60
            projects = try box.decodeIfPresent([String].self, forKey: .projects) ?? []
            folders = try box.decodeIfPresent([String: String].self, forKey: .folders) ?? [:]
            rules = try box.decodeIfPresent([Rule].self, forKey: .rules) ?? []
            filed = try box.decodeIfPresent([String: String].self, forKey: .filed) ?? [:]
            repos = try box.decodeIfPresent([String: String].self, forKey: .repos) ?? [:]
            github = (try? box.decodeIfPresent([String: String].self, forKey: .github)) ?? [:]
            kinds = try box.decodeIfPresent([Kind].self, forKey: .kinds) ?? Filing.usualKinds
            kindOrder = try box.decodeIfPresent([String].self, forKey: .kindOrder) ?? Filing.usualKindOrder
            kind = try box.decodeIfPresent([String: String].self, forKey: .kind) ?? [:]
        }

        /// Where a document stands: what it was set to by hand, or else
        /// current until it has gone untouched for too long.
        public func state(of link: Document, now: Date = Date()) -> State {
            let key = Links.pageKey(link.url)
            if let set = status[key] { return set }
            guard archiveAfterDays > 0 else { return .current }
            let last = seen[key] ?? link.createdAt
            return Int64(now.timeIntervalSince1970) - last > Int64(archiveAfterDays) * 86_400 ? .done : .current
        }

        /// When a document was last changed or opened.
        public func lastActivity(of link: Document) -> Date {
            Date(timeIntervalSince1970: TimeInterval(seen[Links.pageKey(link.url)] ?? link.createdAt))
        }

        /// How a document's standing reads on the shelf: its state, and for a
        /// current one whether it is in use right now or going stale.
        public func standing(of link: Document, now: Date = Date()) -> Standing {
            switch state(of: link, now: now) {
            case .parked: return .parked
            case .done: return .archived
            case .current:
                let days = now.timeIntervalSince(lastActivity(of: link)) / 86_400
                if days <= 14 { return .inUse }
                // Past half the time it takes to be archived, and nobody has
                // said it is to be kept: it is on its way out.
                let kept = status[Links.pageKey(link.url)] == .current
                if !kept, archiveAfterDays > 0, days > Double(archiveAfterDays) / 2 { return .stale }
                return .current
            }
        }

        /// The area a project is gathered under, if any.
        public func area(of project: String) -> String? {
            areas.first { $0.projects.contains(project) }?.name
        }

        public func project(of link: Document) -> String {
            if let put = filed[Links.pageKey(link.url)], !put.isEmpty { return put }
            let name = link.title.lowercased()
            if !name.isEmpty {
                for rule in rules where rule.words.contains(where: { !$0.isEmpty && name.contains($0.lowercased()) }) {
                    return rule.project
                }
            }
            return Filing.unfiled
        }

        /// The project for documents made by a chat running in this folder, or
        /// nil when the folder is not a project's: the home folder, a scratch
        /// workspace, or one marked as saying nothing.
        public func project(forChatFolder folder: String) -> String? {
            var path = folder
            if let worktree = path.range(of: "/.claude/worktrees/") { path = String(path[..<worktree.lowerBound]) }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty || path == "/" || path == NSHomeDirectory() { return nil }
            if path.contains("/scratch-workspaces/") { return nil }
            let name = (path as NSString).lastPathComponent
            if let known = folders.first(where: { $0.key.lowercased() == name.lowercased() }) {
                return known.value.isEmpty ? nil : known.value
            }
            // A folder nobody has named yet is a project of its own.
            let words = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            let clean = Links.cleanTitle(words)
            return clean.isEmpty ? nil : clean.prefix(1).uppercased() + clean.dropFirst()
        }

        /// The repo a chat's folder is in: the nearest folder above it with
        /// a `.git`, outside any `.claude/worktrees/` copy. Nil for a folder
        /// that is not in a repo, or for the home folder itself.
        public static func repoFolder(ofChatFolder folder: String) -> String? {
            var path = folder
            if let worktree = path.range(of: "/.claude/worktrees/") { path = String(path[..<worktree.lowerBound]) }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            let home = NSHomeDirectory()
            while !path.isEmpty, path != "/", path != home {
                if FileManager.default.fileExists(atPath: path + "/.git") {
                    return (path as NSString).abbreviatingWithTildeInPath
                }
                path = (path as NSString).deletingLastPathComponent
            }
            return nil
        }

        /// Every project there is, in order: the listed ones, then any that a
        /// rule or a filed document names. Unfiled is not one of them.
        public var names: [String] {
            var seen: [String] = []
            let extra = (rules.map(\.project) + filed.values).sorted { $0.lowercased() < $1.lowercased() }
            for name in projects + extra where !name.isEmpty && name != Filing.unfiled && !seen.contains(name) {
                seen.append(name)
            }
            return seen
        }

        /// The name as it is already spelled, if there is such a project.
        public func spelling(of name: String) -> String {
            let wanted = Links.cleanTitle(name)
            return names.first { $0.lowercased() == wanted.lowercased() } ?? wanted
        }
    }

    public let path: URL

    public init(path: URL) {
        self.path = path
    }

    public init(beside store: Store) {
        path = store.path.deletingLastPathComponent().appendingPathComponent("shelf-folders.json")
    }

    private var lockPath: URL { path.deletingPathExtension().appendingPathExtension("lock") }
    private var tempPath: URL { path.deletingPathExtension().appendingPathExtension("tmp") }

    /// The filing as it stands. A missing or unreadable file is an empty one:
    /// the shelf still shows every document, all of them unfiled.
    public func read() -> Book {
        guard let bytes = FileManager.default.contents(atPath: path.path),
              let book = try? JSONDecoder().decode(Book.self, from: bytes) else { return Book() }
        return book
    }

    public func change(_ apply: (inout Book) -> Void) throws {
        let fd = open(lockPath.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw StoreError.unwritable("the filing could not be locked: \(String(cString: strerror(errno)))")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else {
            throw StoreError.unwritable("the filing could not be locked: \(String(cString: strerror(errno)))")
        }
        // Never write over a file that is there but cannot be read: that
        // would throw away every rule in it.
        if let bytes = FileManager.default.contents(atPath: path.path), !bytes.isEmpty,
           (try? JSONDecoder().decode(Book.self, from: bytes)) == nil {
            throw StoreError.damaged("shelf-folders.json could not be read")
        }
        var book = read()
        apply(&book)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try encoder.encode(book).write(to: tempPath)
            Links.keepPrivate(tempPath)
        } catch {
            throw StoreError.unwritable(error.localizedDescription)
        }
        guard Darwin.rename(tempPath.path, path.path) == 0 else {
            throw StoreError.unwritable("the filing could not be saved: \(String(cString: strerror(errno)))")
        }
    }

    /// Puts a document in a project, making the project if it is new. Putting
    /// it in Unfiled takes it out of wherever it was.
    @discardableResult
    public func file(_ url: String, in project: String) throws -> String {
        var landed = Filing.unfiled
        try change { book in
            let key = Links.pageKey(url)
            let name = book.spelling(of: project)
            if name.isEmpty || name.lowercased() == Filing.unfiled.lowercased() {
                // Written down as unfiled, so that a rule does not take it back.
                book.filed[key] = Filing.unfiled
                return
            }
            if !book.projects.contains(name) { book.projects.append(name) }
            book.filed[key] = name
            landed = name
        }
        return landed
    }
}
