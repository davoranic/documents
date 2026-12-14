//  Shelf.swift
//  The shelf: the list of saved documents, drawn with the Mac's own controls.
//
//  Nothing here draws a control of its own. The list, the toolbar, the sheets,
//  the menus, the empty state and the text are all AppKit and SwiftUI's own,
//  so the shelf takes the system's appearance, accent colour, text sizes and
//  accessibility settings as they are set on the Mac.

import SwiftUI
import AppKit
import DocumentsCore

@MainActor
final class ShelfModel: ObservableObject {
    @Published private(set) var links: [Document] = [] { didSet { memo = Memo() } }

    /// What has been worked out from the links, the filing and the search,
    /// kept until one of them changes. The views ask for the board, the open
    /// project and its sections many times in one draw; without this each
    /// asking sorted every document into its project again.
    private struct Memo {
        var at = Date()
        var projects: [Document.ID: String] = [:]
        var names: [String]?
        var matching: [Document]?
        var everything: [ProjectGroup]?
        var groups: [ProjectGroup]?
        var current: String??
        var board: [AreaGroup]?
        var listed: [ProjectGroup]?
    }
    private var memo = Memo()
    /// Where a document stands depends on the date as well, so nothing
    /// worked out is kept for more than a minute.
    private func aging() {
        if Date().timeIntervalSince(memo.at) > 60 { memo = Memo() }
    }
    /// The projects' names in order, worked out once.
    private var names: [String] {
        if let known = memo.names { return known }
        let found = book.names
        memo.names = found
        return found
    }
    /// Why the shelf could not be read or changed, if it could not.
    @Published var problem: String?
    @Published var query: String = "" { didSet { if query != oldValue { memo = Memo() } } }
    @Published var selection: Set<Document.ID> = []
    @Published var adding = false
    @Published var renaming: Document?
    /// Whether the shelf is standing aside, with a document open.
    @Published var tucked = false

    /// Whether the shelf is standing aside, with a document open. One flag:
    /// the shelf is either drawn in full or drawn close, and the change from
    /// one to the other is one movement.

    let store: Store
    /// Which project each document is in.
    let filing: Filing
    @Published private(set) var book = Filing.Book() { didSet { memo = Memo() } }
    /// The projects whose documents are folded away.
    @Published var folded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "foldedProjects") ?? []) {
        didSet { UserDefaults.standard.set(folded.sorted(), forKey: "foldedProjects") }
    }
    /// The project whose documents are showing. Nil shows the board: every
    /// project as a card.
    @Published var opened: String? { didSet { memo = Memo() } }
    /// App icons already looked for, and when, so the folder is not read on
    /// every draw. Cleared each time the shelf is read again.
    private var icons: [String: (emblem: Emblem, at: Date)] = [:]
    /// The files looked at for icons, and when each was last changed, so the
    /// icons are read again only when one of them has changed.
    private var iconFiles: [String: Date?] = [:]
    private var iconsChecked = Date()
    private static func changed(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
    private func noting(_ files: [URL]) {
        for file in files where iconFiles[file.path] == nil { iconFiles[file.path] = Self.changed(file.path) }
    }
    /// Counts each time the search field hands the keyboard back to the list.
    @Published var leavingSearch = 0
    /// The card the keyboard is on.
    @Published var card: String?
    /// The documents waiting for the name of a new project to go in.
    @Published var filingNew: [Document] = []
    @Published var namingProject = false
    private var timer: Timer?
    weak var browser: BrowserController?

    init(store: Store) {
        self.store = store
        self.filing = Filing(beside: store)
        reload()
        // Other programs write to the same file, so look again every two seconds.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    var searching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Every document the search lets through, folded away or not.
    var matching: [Document] {
        aging()
        if let known = memo.matching { return known }
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let found = wanted.isEmpty ? links : links.filter {
            Links.displayName($0).lowercased().contains(wanted) || $0.url.lowercased().contains(wanted)
                || project(of: $0).lowercased().contains(wanted)
        }
        memo.matching = found
        return found
    }

    /// Every document the search lets through, by project.
    private var everything: [ProjectGroup] {
        let pool = matching
        if let known = memo.everything { return known }
        let found = grouping(pool)
        memo.everything = found
        return found
    }

    static let archive = "Archive"
    static let parked = "Parked"

    func state(of link: Document) -> Filing.State { book.state(of: link) }
    func standing(of link: Document) -> Filing.Standing { book.standing(of: link) }

    /// How long ago, in a few characters: "12m ago", "3w ago".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m ago"
        case ..<(60 * 24): return "\(minutes / 60)h ago"
        case ..<(60 * 24 * 14): return "\(minutes / (60 * 24))d ago"
        case ..<(60 * 24 * 61): return "\(minutes / (60 * 24 * 7))w ago"
        case ..<(60 * 24 * 365): return "\(minutes / (60 * 24 * 30))mo ago"
        default: return "\(minutes / (60 * 24 * 365))y ago"
        }
    }

    /// Where a document belongs and when it was last touched: "Studio ›
    /// Portfolio · 3 days ago".
    func trail(of link: Document) -> String {
        let project = project(of: link)
        let path = [book.area(of: project), project].compactMap { $0 }.joined(separator: " \u{203A} ")
        let last = book.lastActivity(of: link)
        let days = Calendar.current.dateComponents(
            [.day], from: Calendar.current.startOfDay(for: last), to: Calendar.current.startOfDay(for: Date())).day ?? 0
        let when: String
        switch days {
        case ..<1: when = "today"
        case 1: when = "yesterday"
        case 2..<31: when = "\(days) days ago"
        default: when = last.formatted(.dateTime.day().month(.abbreviated).year())
        }
        return path + " \u{00B7} " + when
    }

    /// The current documents by project — or, in a search, every document it
    /// finds, whatever its state.
    var groups: [ProjectGroup] {
        let pool = matching
        if let known = memo.groups { return known }
        let found = grouping(searching ? pool : pool.filter { state(of: $0) == .current })
        memo.groups = found
        return found
    }

    /// The parked or the archived documents, by project.
    func groups(in wanted: Filing.State) -> [ProjectGroup] {
        grouping(matching.filter { state(of: $0) == wanted })
    }

    /// Documents by project, in the projects' own order, unfiled last. Each
    /// project keeps the shelf's order: newest first.
    private func grouping(_ pool: [Document]) -> [ProjectGroup] {
        var byProject: [String: [Document]] = [:]
        for link in pool { byProject[project(of: link), default: []].append(link) }
        // Most recently changed or opened first.
        for name in byProject.keys {
            byProject[name]?.sort { book.lastActivity(of: $0) > book.lastActivity(of: $1) }
        }
        var order = names.filter { byProject[$0] != nil }
        order += byProject.keys.filter { !order.contains($0) && $0 != Filing.unfiled }.sorted()
        if byProject[Filing.unfiled] != nil { order.append(Filing.unfiled) }
        return order.map { ProjectGroup(name: $0, links: byProject[$0] ?? []) }
    }

    /// Whether a project's documents are showing. A search opens every project
    /// it finds something in.
    func isOpen(_ project: String) -> Bool {
        searching || !folded.contains(project)
    }

    /// Whether the shelf is drawn as projects at all: not when nothing has
    /// been filed anywhere.
    var grouped: Bool {
        !(book.names.isEmpty && book.filed.isEmpty)
    }

    /// The open project, if it still has documents to show.
    var current: String? {
        guard let opened else { return nil }
        let all = everything
        if let known = memo.current { return known }
        // A project stays a project when everything in it is archived.
        let found = all.contains(where: { $0.name == opened }) ? opened : nil
        memo.current = .some(found)
        return found
    }

    /// Whether what is listed is the archive or the parked documents, which
    /// hold several projects and so are shown under headings.
    var aside: Bool { false }

    /// The folders open inside the project being shown: its Archive, its
    /// Parked. Both start closed, and close again when the project changes.
    @Published var openFolders: Set<String> = []

    /// Whether a section of the list is showing its documents. The project's
    /// own current documents always are; its Archive and Parked folders are
    /// when they have been opened.
    func isShowing(_ group: ProjectGroup) -> Bool {
        // A type's heading is open until it is closed; Archive and Parked
        // are closed until they are opened.
        searching || !grouped || (group.symbol != nil) != openFolders.contains(group.name)
    }

    func toggleFolder(_ name: String) {
        if openFolders.contains(name) { openFolders.remove(name) } else { openFolders.insert(name) }
    }

    /// Whether the board of project cards is what is showing.
    var onBoard: Bool { grouped && !searching && current == nil }

    /// The projects whose documents are listed: every one a search finds
    /// something in, or else the open one.
    var listed: [ProjectGroup] {
        if searching || !grouped { return groups }
        let open = current
        if let known = memo.listed { return known }
        // A project shows everything in it: what is current first, then what
        // is parked and what is archived, each under its own heading.
        let mine = matching.filter { project(of: $0) == open }
        var out: [ProjectGroup] = []
        // What is current is laid out by type: build plans, plans, standards,
        // working sessions and the rest, each under its own heading.
        let active = mine.filter { state(of: $0) == .current }
        for type in book.kindNames {
            let links = active.filter { book.kind(of: $0) == type }
            if !links.isEmpty { out.append(ProjectGroup(name: type, links: links, symbol: book.symbol(ofKind: type))) }
        }
        // Sections go by use, then by priority: one with something opened
        // or changed in the last two weeks comes before one with nothing,
        // and within each the types keep their set order, build plans first.
        // "Other" is never at the top: it comes after every named type.
        func inUse(_ group: ProjectGroup) -> Bool {
            group.name != Filing.otherKind && group.links.contains { standing(of: $0) == .inUse }
        }
        let used = out.filter(inUse)
        out = used + out.filter { !inUse($0) }
        for (name, wanted) in [(Self.parked, Filing.State.parked), (Self.archive, .done)] {
            let links = mine.filter { state(of: $0) == wanted }
            if !links.isEmpty { out.append(ProjectGroup(name: name, links: links)) }
        }
        memo.listed = out
        return out
    }

    /// The documents that can be seen, top to bottom.
    var shown: [Document] {
        onBoard ? [] : listed.filter(isShowing).flatMap(\.links)
    }

    /// The board: the projects gathered under their areas.
    var board: [AreaGroup] {
        // Every project that holds anything, with its current documents and
        // a count of the rest, so an archived document still has its place.
        let groups = everything
        if let known = memo.board { return known }
        let all = groups.map { group in
            ProjectGroup(name: group.name,
                         links: group.links.filter { state(of: $0) == .current },
                         parked: group.links.filter { state(of: $0) == .parked }.count,
                         archived: group.links.filter { state(of: $0) == .done }.count)
        }
        var placed: Set<String> = []
        var out: [AreaGroup] = []
        for area in book.areas {
            let inside = area.projects.compactMap { name in all.first { $0.name == name } }
            placed.formUnion(inside.map(\.name))
            if !inside.isEmpty { out.append(AreaGroup(name: area.name, groups: inside)) }
        }
        let rest = all.filter { !placed.contains($0.name) }
        if !rest.isEmpty { out.append(AreaGroup(name: out.isEmpty ? "" : "Other", groups: rest)) }
        memo.board = out
        return out
    }

    /// What a project's card shows where its app icon goes.
    enum Emblem {
        /// The app's own icon.
        case picture(NSImage)
        /// No icon yet: the project's initials.
        case placeholder
        /// The project is tied to a repo folder that is not there.
        case broken(String)
    }

    /// A project's app icon, read from where it lives: `AppIcon/icon-light.png`
    /// and `AppIcon/icon-dark.png` in the project's repo. Nothing is copied,
    /// so a card whose repo has moved or gone says so instead of showing an
    /// old picture. A project with no repo, or a repo with no icon yet, may
    /// still have a picture named after it in `shelf-icons` beside the shelf
    /// file ("Ledger.png", "Ledger~dark.png"); failing that, a placeholder.
    func emblem(of project: String, dark: Bool = false) -> Emblem {
        let key = project + (dark ? "~dark" : "")
        if let known = icons[key] { return known.emblem }
        var found = Emblem.placeholder
        let repo = book.repo(of: project)
        if let repo, !FileManager.default.fileExists(atPath: repo.path) {
            found = .broken(repo.path)
        } else {
            var files: [URL] = []
            if let repo {
                let folder = repo.appendingPathComponent("AppIcon", isDirectory: true)
                files += (dark ? ["icon-dark.png", "icon-light.png"] : ["icon-light.png"]).map(folder.appendingPathComponent)
            }
            let spare = store.path.deletingLastPathComponent().appendingPathComponent("shelf-icons", isDirectory: true)
            for name in (dark ? [project + "~dark", project] : [project]) {
                files += ["png", "icns", "jpg"].map { spare.appendingPathComponent(name).appendingPathExtension($0) }
            }
            noting(files)
            for file in files {
                if let image = NSImage(contentsOf: file) {
                    found = .picture(image)
                    break
                }
            }
        }
        if let repo { noting([repo]) }
        icons[key] = (found, Date())
        return found
    }

    /// The pieces of a project's icon, for a card's cover: the icon without
    /// its badge (`AppIcon/main-light.png`, `main-dark.png`) and the badge
    /// alone (`badge-light.png`, `badge-dark.png`). A repo that has only the
    /// whole icon gives that, and no badge.
    func cover(of project: String, dark: Bool = false) -> Emblem {
        if let main = piece("main", of: project, dark: dark), piece("badge", of: project, dark: dark) != nil {
            return .picture(main)
        }
        return emblem(of: project, dark: dark)
    }

    func badge(of project: String, dark: Bool = false) -> NSImage? {
        guard piece("main", of: project, dark: dark) != nil else { return nil }
        return piece("badge", of: project, dark: dark)
    }

    private func piece(_ name: String, of project: String, dark: Bool) -> NSImage? {
        let key = project + "/" + name + (dark ? "~dark" : "")
        if let known = icons[key] {
            if case .picture(let image) = known.emblem { return image }
            return nil
        }
        var found: NSImage?
        if let repo = book.repo(of: project) {
            let folder = repo.appendingPathComponent("AppIcon", isDirectory: true)
            let files = (dark ? ["\(name)-dark.png", "\(name)-light.png"] : ["\(name)-light.png"])
            noting(files.map(folder.appendingPathComponent))
            for file in files {
                if let image = NSImage(contentsOf: folder.appendingPathComponent(file)) {
                    found = image
                    break
                }
            }
        }
        icons[key] = (found.map { .picture($0) } ?? .placeholder, Date())
        return found
    }

    /// Where a project stands among all of them, for giving it a colour.
    func place(of project: String) -> Int {
        names.firstIndex(of: project) ?? names.count
    }

    func show(_ project: String?) {
        opened = project
        openFolders = []
        card = project ?? card
        selection = []
        if project != nil { query = "" }
    }

    /// Moves the keyboard's card along the board.
    func moveCard(_ by: Int) {
        let names = board.flatMap(\.groups).map(\.name)
        guard !names.isEmpty else { return }
        guard let card, let at = names.firstIndex(of: card) else {
            self.card = by > 0 ? names[0] : names[names.count - 1]
            return
        }
        self.card = names[min(max(at + by, 0), names.count - 1)]
    }

    func toggle(_ project: String) {
        if folded.contains(project) { folded.remove(project) } else { folded.insert(project) }
    }

    func project(of link: Document) -> String {
        if let known = memo.projects[link.id] { return known }
        let found = book.project(of: link)
        memo.projects[link.id] = found
        return found
    }

    /// Puts documents in a project, which is made if it is new.
    func move(_ moved: [Document], to project: String, undo: UndoManager? = nil) {
        let was = moved.map { ($0, book.filed[Links.pageKey($0.url)]) }
        guard after({ () throws -> Bool in
            for link in moved { try filing.file(link.url, in: project) }
            return true
        }) != nil else { return }
        folded.remove(book.spelling(of: project))
        undo?.setActionName(moved.count == 1 ? "Move Document" : "Move Documents")
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                _ = model.after { () throws -> Bool in
                    try model.filing.change { book in
                        for (link, put) in was { book.filed[Links.pageKey(link.url)] = put }
                    }
                    return true
                }
            }
        }
    }

    func reload() {
        do {
            let fresh = try store.list()
            if fresh != links {
                links = fresh
                // A document's offline copy goes when its link does.
                OfflineCopies(for: store).keepOnly(fresh.map(\.url))
            }
            let filed = filing.read()
            if filed != book { book = filed }
            // Look again for icons now and then, so a new one shows up. The
            // pictures are read again, and the shelf redrawn, only when one
            // of their files has changed, appeared or gone.
            if Date().timeIntervalSince(iconsChecked) > 10 {
                iconsChecked = Date()
                let stale = iconFiles.contains { path, was in Self.changed(path) != was }
                if stale {
                    icons = [:]
                    iconFiles = [:]
                    objectWillChange.send()
                }
            }
            problem = nil
        } catch {
            problem = "The shelf could not be read: \(error.localizedDescription)"
        }
    }

    /// Records the outcome of a change to the shelf, then reads it again.
    @discardableResult
    private func after<T>(_ work: () throws -> T) -> T? {
        do {
            let value = try work()
            reload()
            return value
        } catch {
            problem = "The shelf could not be changed: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - What the shelf can do

    /// Saves a link. Returns what to say about it, or nil if it was not a link.
    @discardableResult
    func add(_ typed: String, undo: UndoManager? = nil) -> String? {
        let url = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Links.valid(url) else { return nil }
        guard let result = after({ try store.add(url: url, title: "") }) else { return nil }
        selection = [result.link.id]
        if !result.already {
            let id = result.link.id
            undo?.setActionName("Add Document")
            undo?.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated { model.remove(id: id, undo: undo) }
            }
            browser?.lookUpName(of: url)
        }
        return result.already ? "Already on the shelf" : "Added"
    }

    func open(_ link: Document) {
        browser?.open(link.url)
        // Opening a document is using it: it counts as current from now,
        // unless it was parked or archived by hand.
        try? filing.change { $0.seen[Links.pageKey(link.url)] = Int64(Date().timeIntervalSince1970) }
        reload()
    }

    /// Sets where documents stand: current, parked or done.
    /// Gives documents a type by hand, or with nil lets their names decide.
    func setKind(_ wanted: String?, for changed: [Document], undo: UndoManager? = nil) {
        let was = changed.map { ($0, book.kind[Links.pageKey($0.url)]) }
        guard after({ () throws -> Bool in
            try filing.change { book in
                for link in changed { book.kind[Links.pageKey(link.url)] = wanted }
            }
            return true
        }) != nil else { return }
        undo?.setActionName("Change Type")
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                _ = model.after { () throws -> Bool in
                    try model.filing.change { book in
                        for (link, set) in was { book.kind[Links.pageKey(link.url)] = set }
                    }
                    return true
                }
            }
        }
    }

    func set(_ wanted: Filing.State, for moved: [Document], undo: UndoManager? = nil) {
        let was = moved.map { ($0, book.status[Links.pageKey($0.url)]) }
        guard after({ () throws -> Bool in
            try filing.change { book in
                for link in moved { book.status[Links.pageKey(link.url)] = wanted }
            }
            return true
        }) != nil else { return }
        selection.subtract(moved.map(\.id))
        undo?.setActionName(wanted == .done ? "Archive" : wanted == .parked ? "Park" : "Make Current")
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                _ = model.after { () throws -> Bool in
                    try model.filing.change { book in
                        for (link, set) in was { book.status[Links.pageKey(link.url)] = set }
                    }
                    return true
                }
            }
        }
    }

    /// Counts up each time Find is chosen, so the shelf can put the cursor in
    /// its search field.
    @Published var finding = 0
    /// Whether the search field is showing in the title bar. It opens from
    /// the search button or Command-F, and closes when left empty.
    @Published var searchOpen = false

    /// Moves the selection up or down the list, as the arrow keys do.
    func move(_ by: Int) {
        if onBoard { return moveCard(by) }
        let rows = shown
        guard !rows.isEmpty else { return }
        guard let at = rows.firstIndex(where: { selection.contains($0.id) }) else {
            selection = [(by > 0 ? rows[0] : rows[rows.count - 1]).id]
            return
        }
        selection = [rows[min(max(at + by, 0), rows.count - 1)].id]
    }

    func openSelected() {
        for link in links where selection.contains(link.id) { open(link) }
    }

    func copyLink(_ link: Document) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url, forType: .string)
    }

    func rename(_ link: Document, to name: String, undo: UndoManager? = nil) {
        let wanted = Links.cleanTitle(name)
        guard !wanted.isEmpty, wanted != link.title else { return }
        let was = link.title
        guard after({ try store.rename(link.id, to: wanted) }) != nil else { return }
        undo?.setActionName("Rename Document")
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                var back = link
                back.title = was
                model.rename(link, to: was.isEmpty ? Links.displayName(back) : was, undo: undo)
            }
        }
    }

    /// Removing is done at once and offered back through Undo; a question first
    /// would be for something that cannot be undone.
    func remove(_ link: Document, undo: UndoManager? = nil) {
        guard after({ try store.remove(link.id) }) != nil else { return }
        selection.remove(link.id)
        undo?.setActionName("Remove Document")
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                guard model.after({ try model.store.add(url: link.url, title: link.title) }) != nil else { return }
                undo?.setActionName("Remove Document")
                undo?.registerUndo(withTarget: model) { again in
                    MainActor.assumeIsolated { again.remove(link, undo: undo) }
                }
            }
        }
    }

    private func remove(id: UInt64, undo: UndoManager?) {
        guard let link = links.first(where: { $0.id == id }) else { return }
        remove(link, undo: undo)
    }

    func removeSelected(undo: UndoManager? = nil) {
        for link in links where selection.contains(link.id) { remove(link, undo: undo) }
    }
}

// MARK: - The shelf's window

struct ShelfView: View {
    @ObservedObject var model: ShelfModel

    // The shelf has one form. While a document is open it is drawn more
    // closely — tighter rows, and the site under each name given up — but it
    // is the same window, the same title bar, the same toolbar and search
    // field and the same list throughout. Nothing is built or taken away when
    // the shelf changes size, which is what lets the change be watched: see
    // `AppDelegate.documentsOpen` for the order it happens in.
    var body: some View {
        ShelfContents(model: model)
    }
}

/// The shelf: search, the list, and everything that can be done with it.
/// Search sits in the title bar as the app's own field, not the system's
/// search item. The system's was swapped for a button below about 500 wide,
/// which made the title bar rearrange itself while the shelf shrank. This one
/// only gets narrower, down to a width that still fits beside the add button
/// in the shelf's smallest window.
///
/// It keeps its own focus: a title bar's contents are outside the window's
/// view, and focus state does not reach across. Find (Command-F) comes in
/// through the model, and leaving the field goes back out the same way.
private struct SearchField: View {
    @ObservedObject var model: ShelfModel
    @FocusState private var focused: Bool

    private func leave() {
        focused = false
        // Take the keyboard out of the title bar before the list asks for it.
        NSApp.keyWindow?.makeFirstResponder(nil)
        model.leavingSearch += 1
        if model.query.isEmpty {
            withAnimation(Motion.curve(Motion.reshaping)) { model.searchOpen = false }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.callout)
            TextField(Self.prompt, text: $model.query)
                .textFieldStyle(.plain)
                .focused($focused)
                // Return goes down into the results; Escape clears the search.
                .onSubmit {
                    if !model.shown.contains(where: { model.selection.contains($0.id) }),
                       let first = model.shown.first {
                        model.selection = [first.id]
                    }
                    leave()
                }
                .onExitCommand {
                    model.query = ""
                    leave()
                }
                // In the title bar the exit command does not always arrive.
                .onKeyPress(.escape) {
                    model.query = ""
                    leave()
                    return .handled
                }
                // Down leaves the field for the results, as Return does.
                .onKeyPress(.downArrow) {
                    if model.shown.contains(where: { model.selection.contains($0.id) }) {
                        model.move(1)
                    } else if let first = model.shown.first {
                        model.selection = [first.id]
                    }
                    leave()
                    return .handled
                }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 90, idealWidth: 260, maxWidth: 360)
    }

    static let prompt = "Search Documents"

    /// Puts the keyboard in the search field. The field lives in the title
    /// bar, where focus state set from the window's view does not arrive, so
    /// this finds the field in the window's frame and hands it the keyboard.
    static func takeKeyboard() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let frame = window.contentView?.superview else { return }
        func field(in view: NSView) -> NSTextField? {
            if let found = view as? NSTextField, found.isEditable, found.placeholderString == prompt { return found }
            for inner in view.subviews {
                if let found = field(in: inner) { return found }
            }
            return nil
        }
        if let found = field(in: frame) { window.makeFirstResponder(found) }
    }
}

private struct ShelfContents: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.undoManager) private var undo
    @Environment(\.colorScheme) private var scheme
    @State private var typed = ""

    private var inProject: Bool { !model.onBoard && !model.searching && model.current != nil }
    /// The board and an open project both sit on the page's own colour.
    private var paged: Bool { inProject || (model.onBoard && !model.searching) }

    private enum Field { case search, list }
    @FocusState private var focus: Field?

    var body: some View {
        list
            .frame(minWidth: 240, minHeight: 200)
            // Inside a project the page takes the site's background colour,
            // and the cards on it are white.
            .background(paged ? Skin.page(scheme) : Color.clear)
            .onChange(of: model.leavingSearch) { focus = .list }
            .onChange(of: model.finding) {
                // The field is put in the title bar first, then given the keyboard.
                withAnimation(Motion.curve(Motion.reshaping)) { model.searchOpen = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    SearchField.takeKeyboard()
                }
            }
            // The shelf opens with the list holding the keyboard, so the
            // arrows work at once. Left alone, the search field takes it, as
            // the first thing in the window that can.
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                focus = .list
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // The list scrolls underneath, so this has a blurred backing of
                // its own: without one the rows show through the search field.
                VStack(spacing: 0) {
                    problemBar
                    if !model.onBoard, !model.searching, let project = model.current {
                        projectBar(project)
                            .padding(.top, 8)
                    }
                }
                .background(paged ? AnyShapeStyle(Skin.page(scheme)) : AnyShapeStyle(.regularMaterial))
            }
            // Search is the window's header: it takes the title's place in the
            // title bar when the search button beside the add button opens it.
            .toolbar(removing: .title)
            .toolbar {
                // The search and add buttons sit together at the right. The
                // search field opens beside them and stretches to the left.
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible)
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 6) {
                        if model.searchOpen || !model.query.isEmpty {
                            SearchField(model: model)
                                .frame(width: 240, height: 26)
                                .background(.quaternary, in: .capsule)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                        Button {
                            if model.searchOpen, model.query.isEmpty {
                                withAnimation(Motion.curve(Motion.reshaping)) { model.searchOpen = false }
                            } else {
                                model.finding += 1
                            }
                        } label: {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .help("Search (Command-F)")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        typed = pasteboardLink() ?? ""
                        model.adding = true
                    } label: {
                        Label("Add Document", systemImage: "plus")
                    }
                    .help("Add a document link to the shelf")
                }
                ToolbarItem(placement: .primaryAction) {
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .help("Settings (Command-Comma)")
                }
            }
            .navigationTitle("Documents")
            .sheet(isPresented: $model.adding) { AddSheet(model: model, typed: $typed, undo: undo) }
            .sheet(item: $model.renaming) { link in RenameSheet(model: model, link: link, undo: undo) }
            .sheet(isPresented: $model.namingProject) { ProjectSheet(model: model, undo: undo) }
            .dropDestination(for: URL.self) { urls, _ in
                var took = false
                for url in urls where model.add(url.absoluteString, undo: undo) != nil { took = true }
                return took
            }
    }

    private func projectBar(_ project: String) -> some View {
        ProjectHero(model: model, project: project)
    }

    @ViewBuilder private var problemBar: some View {
        if let problem = model.problem {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(problem)
                    .font(.callout)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.5))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    @ViewBuilder private var list: some View {
        if model.links.isEmpty {
            ConnectFirst(store: model.store) {
                typed = pasteboardLink() ?? ""
                model.adding = true
            }
        } else if model.matching.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else {
            // Not a `List`. A list on the Mac is a table underneath, and a
            // table does not animate the height of its rows: asked to make a
            // row shorter it simply draws it shorter on the next frame, so the
            // sub-line would fade away nicely and then the row would snap. The
            // rows are laid out here instead, where a change of height is an
            // ordinary piece of layout and moves like one.
            ScrollViewReader { scroller in
                ScrollView {
                    if model.onBoard {
                        ProjectBoard(model: model, compact: model.tucked)
                    } else if model.grouped, !model.searching, model.current != nil {
                        // Inside a project: its documents as bento cards.
                        ProjectBento(model: model, narrow: model.tucked) { link in
                            model.selection = [link.id]
                            focus = .list
                        } menu: { link in
                            menuItems(for: model.selection.contains(link.id) ? model.selection : [link.id])
                        }
                        .frame(maxWidth: .infinity)
                        // Then the skills and Markdown files in its repo.
                        if let project = model.current {
                            RepoShelf(model: model, project: project)
                        }
                    } else {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(model.listed) { group in
                                Section {
                                    if model.isShowing(group) {
                                        rows(of: group)
                                            .padding(.horizontal, 8)
                                    }
                                } header: {
                                    // Headings only where there is more than one
                                    // project to tell apart: in search results.
                                    if model.grouped, model.searching || model.aside || group.name != model.current {
                                        ProjectHeader(name: group.name, count: group.links.count,
                                                      open: model.isShowing(group),
                                                      folder: !model.searching, symbol: group.symbol) {
                                            withAnimation(Motion.curve(Motion.reshaping)) {
                                                // In a search a heading goes to its project; inside
                                                // a project it opens or closes that folder.
                                                if model.searching { model.show(group.name) } else { model.toggleFolder(group.name) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                // The list takes the keyboard like any list on the Mac: the
                // arrows move the selection, Return opens it, Delete removes it.
                .focusable(interactions: .edit)
                .focused($focus, equals: .list)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.leftArrow) {
                    guard model.onBoard else { return .ignored }
                    model.moveCard(-1)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    guard model.onBoard else { return .ignored }
                    model.moveCard(1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard !model.onBoard, !model.searching, model.current != nil else { return .ignored }
                    withAnimation(Motion.curve(Motion.reshaping)) { model.show(nil) }
                    return .handled
                }
                .onKeyPress(.return) {
                    if model.onBoard {
                        guard let card = model.card else { return .ignored }
                        withAnimation(Motion.curve(Motion.reshaping)) { model.show(card) }
                        return .handled
                    }
                    guard !model.selection.isEmpty else { return .ignored }
                    model.openSelected()
                    return .handled
                }
                .onChange(of: model.selection) { _, chosen in
                    if chosen.count == 1, let only = chosen.first { scroller.scrollTo(only) }
                }
                .onDeleteCommand { model.removeSelected(undo: undo) }
            }
        }
    }

    @ViewBuilder private func rows(of group: ProjectGroup) -> some View {
        ForEach(Array(group.links.enumerated()), id: \.element.id) { at, link in
            DocumentRow(model: model, link: link,
                        compact: model.tucked, isFirst: at == 0,
                        selected: model.selection.contains(link.id),
                        undo: undo)
                .id(link.id)
                .contentShape(.rect)
                // The first click selects a document; a click on the one
                // already selected opens it. So a double click opens too.
                .onTapGesture {
                    focus = .list
                    if model.selection == [link.id] {
                        model.open(link)
                    } else {
                        model.selection = [link.id]
                    }
                }
                .contextMenu {
                    menuItems(for: model.selection.contains(link.id)
                              ? model.selection : [link.id])
                }
                .accessibilityAddTraits(model.selection.contains(link.id) ? .isSelected : [])
                .accessibilityAction(named: "Open") { model.open(link) }
        }
    }

    @ViewBuilder private func menuItems(for ids: Set<Document.ID>) -> some View {
        let chosen = model.links.filter { ids.contains($0.id) }
        if let only = chosen.first, chosen.count == 1 {
            Button("Open") { model.open(only) }
            Button("Rename…") { model.renaming = only }
            Button("Copy Link") { model.copyLink(only) }
            MoveMenu(model: model, links: chosen, undo: undo)
            StateMenu(model: model, links: chosen, undo: undo)
            Divider()
            Button("Remove from Shelf") { model.remove(only, undo: undo) }
        } else if !chosen.isEmpty {
            Button("Open \(chosen.count) Documents") { chosen.forEach(model.open) }
            MoveMenu(model: model, links: chosen, undo: undo)
            StateMenu(model: model, links: chosen, undo: undo)
            Divider()
            Button("Remove \(chosen.count) from Shelf") { chosen.forEach { model.remove($0, undo: undo) } }
        }
    }

    private func pasteboardLink() -> String? {
        guard let text = NSPasteboard.general.string(forType: .string) else { return nil }
        return Links.found(in: text).first
    }
}

/// One project and the documents in it.
struct ProjectGroup: Identifiable {
    let name: String
    let links: [Document]
    /// For a type of document within a project: the picture by its heading.
    var symbol: String?
    /// On the board: how many more the project holds that are not current.
    var parked = 0
    var archived = 0
    var id: String { name }
}

/// An area and the projects under it.
struct AreaGroup: Identifiable {
    let name: String
    let groups: [ProjectGroup]
    var id: String { name }
}

/// The board: every project as a card, gathered under its area. This is the
/// shelf's top level — the picture of everything there is.
struct ProjectBoard: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.colorScheme) private var scheme
    /// Drawn closely, for the shelf standing aside while a document is open.
    let compact: Bool
    /// Drawn in place, for a picture.
    var still = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 26) {
            // The app's name heads the page in a card of its own, as a
            // project's name heads its page.
            if !compact {
                BoardHero(model: model)
            }
            ForEach(model.board) { area in
                VStack(alignment: .leading, spacing: 8) {
                    if !area.name.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(area.name)
                                .font(.system(size: compact ? 14 : 20, weight: .bold))
                                .kerning(-0.4)
                                .foregroundStyle(Skin.text(scheme))
                            Text("\(area.groups.reduce(0) { $0 + $1.links.count })")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(Skin.muted(scheme))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 2)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 120 : 158), spacing: 12)],
                              alignment: .leading, spacing: 12) {
                        ForEach(Array(area.groups.enumerated()), id: \.element.id) { at, group in
                            ProjectCard(group: group, tint: ProjectCard.tint(model.place(of: group.name)),
                                        compact: compact, chosen: model.card == group.name,
                                        emblem: model.cover(of: group.name, dark: scheme == .dark),
                                        badge: model.badge(of: group.name, dark: scheme == .dark),
                                        order: area.groups.count - 1 - at, still: still) {
                                withAnimation(Motion.curve(Motion.reshaping)) { model.show(group.name) }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Skin.page(scheme))
    }
}

/// The header card of the board: the app's name, what the shelf holds, and
/// the app's own icon running off the corner.
struct BoardHero: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.colorScheme) private var scheme
    static let home = "Documents App"

    var body: some View {
        let dark = scheme == .dark
        let all = model.matching
        let current = all.filter { model.state(of: $0) == .current }.count
        let archived = all.filter { model.state(of: $0) == .done }.count
        let projects = model.board.reduce(0) { $0 + $1.groups.count }
        let badge = model.badge(of: Self.home, dark: dark)
        VStack(alignment: .leading, spacing: 0) {
            Text("DOCUMENTS")
                .font(.system(size: 34, weight: .bold))
                .kerning(-1.2)
                .foregroundStyle(Skin.text(scheme))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
            HStack(spacing: 10) {
                fact(projects, "square.grid.2x2", "projects")
                rule
                fact(current, "doc.text", "current")
                if archived > 0 {
                    rule
                    fact(archived, "archivebox", "archived")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Skin.sunk(scheme), in: .capsule)
            .fixedSize()
            }
            .padding(.top, 26)
        }
        .padding(.init(top: 30, leading: 20, bottom: 20, trailing: 200))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .trailing) {
            Color.clear.overlay(alignment: .bottomTrailing) {
                // The icon its repo gives, which follows Light and Dark; on a
                // Mac without that repo, the icon the app itself carries.
                let own: NSImage? = {
                    if case .picture(let picture) = model.cover(of: Self.home, dark: dark) { return picture }
                    return NSApp?.applicationIconImage
                }()
                if let picture = own {
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 170, height: 170)
                        .rotationEffect(.degrees(-8))
                        .offset(x: badge == nil ? 40 : -46, y: 52)
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Image(nsImage: badge)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 40, height: 40)
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                        .padding(8)
                }
            }
            .frame(width: 240)
            .accessibilityHidden(true)
        }
        .background(Skin.surface(scheme))
        .clipShape(.rect(cornerRadius: Skin.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                .strokeBorder(Skin.border(scheme))
        }
        .shadow(color: .black.opacity(dark ? 0 : 0.05), radius: 1, y: 1)
        .accessibilityElement(children: .contain)
    }

    private var rule: some View {
        Rectangle()
            .fill(Skin.border(scheme))
            .frame(width: 1, height: 14)
    }

    private func fact(_ number: Int, _ symbol: String, _ kind: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text("\(number)")
        }
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(Skin.muted(scheme))
        .help("\(number) \(kind)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(number) \(kind)")
    }
}

/// The look the shelf's cards and headers share with the portfolio site:
/// tinted tiles with no border and no shadow, one white card for a header,
/// heavy tight titles, one accent.
enum Skin {
    static let radius: CGFloat = 18

    private static func pick(_ scheme: ColorScheme, _ light: UInt32, _ dark: UInt32) -> Color {
        let hex = scheme == .dark ? dark : light
        return Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                     blue: Double(hex & 0xFF) / 255)
    }

    /// The page behind the cards.
    static func page(_ scheme: ColorScheme) -> Color { pick(scheme, 0xF7F7F9, 0x1C1C1E) }
    static func surface(_ scheme: ColorScheme) -> Color { pick(scheme, 0xFFFFFF, 0x2C2C2E) }
    static func sunk(_ scheme: ColorScheme) -> Color { pick(scheme, 0xEFEFF4, 0x242426) }
    /// A sunk tile under the pointer, and the fill behind a card's picture.
    static func sunkDeep(_ scheme: ColorScheme) -> Color { pick(scheme, 0xE4E4EA, 0x2E2E31) }
    static func border(_ scheme: ColorScheme) -> Color { pick(scheme, 0xE5E5EA, 0x3A3A3C) }
    static func text(_ scheme: ColorScheme) -> Color { pick(scheme, 0x1A1A1A, 0xF5F5F7) }
    static func muted(_ scheme: ColorScheme) -> Color { pick(scheme, 0x616161, 0xA4A4A8) }
    static func accent(_ scheme: ColorScheme) -> Color { pick(scheme, 0x0C68F0, 0x4DA3FF) }
}

/// A small rounded label: a count, a date, a place.
private struct Pill<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var filled = true
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 5) { content }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(Skin.muted(scheme))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(filled ? Skin.sunk(scheme) : Color.clear, in: .capsule)
            .overlay { if !filled { Capsule().strokeBorder(Skin.border(scheme)) } }
    }
}

/// Where a project's app icon goes on its card. With no icon yet it is a
/// placeholder in the shape of one: the project's initials on its colour.
struct ProjectIcon: View {
    static let side: CGFloat = 34
    let name: String
    let tint: Color
    let emblem: ShelfModel.Emblem
    var side: CGFloat = ProjectIcon.side

    private var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    var body: some View {
        // The corner an app icon has: a little over a fifth of its side.
        let shape = RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
        Group {
            switch emblem {
            case .picture(let picture):
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            case .broken(let path):
                // The repo this project is tied to is not where it was.
                ZStack {
                    shape.fill(Color.red.opacity(0.12))
                    shape.strokeBorder(Color.red.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                    Image(systemName: "link")
                        .font(.system(size: side * 0.41, weight: .semibold))
                        .foregroundStyle(.red)
                    Capsule()
                        .fill(Color.red)
                        .frame(width: side * 0.7, height: 2)
                        .rotationEffect(.degrees(-45))
                }
                .help("Repo not found: \(path)")
            case .placeholder:
                ZStack {
                    shape.fill(tint.opacity(0.16))
                    shape.strokeBorder(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                    Text(initials)
                        .font(.system(size: side * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// An open project's header, as the portfolio site does its own: one white
/// card with a thin border, in three rows. The way back and when the project
/// was last touched; the project's name, large, in capitals, under its area;
/// then a tray of what it holds beside its repo.
struct ProjectHero: View {
    @ObservedObject var model: ShelfModel
    let project: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mine = model.matching.filter { model.project(of: $0) == project }
        let current = mine.filter { model.state(of: $0) == .current }.count
        let parked = mine.filter { model.state(of: $0) == .parked }.count
        let archived = mine.filter { model.state(of: $0) == .done }.count
        let last = mine.map { model.book.lastActivity(of: $0) }.max()
        let first = mine.map { Date(timeIntervalSince1970: TimeInterval($0.createdAt)) }.min()
        let repo = model.book.repos[project] ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            // Row one: the way back, and the area the project sits in.
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.curve(Motion.reshaping)) { model.show(nil) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Skin.text(scheme))
                        .frame(width: 32, height: 32)
                        .background(Skin.sunk(scheme), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Back to all projects (Escape)")
                .accessibilityLabel("Back to all projects")
                if let area = model.book.area(of: project) {
                    Text(area.lowercased() + " /")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Skin.muted(scheme))
                        .padding(.leading, 4)
                }
                Spacer(minLength: 0)
            }
            // Row two: the name, with the icon where the site has its cover.
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(project.uppercased())
                        .font(.system(size: 34, weight: .bold))
                        .kerning(-1.2)
                        .foregroundStyle(Skin.text(scheme))
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 22)
            // Row three: what it holds, where it is built, and when it was
            // started and last touched.
            ViewThatFits(in: .horizontal) {
                facts(current: current, parked: parked, archived: archived, repo: repo, first: first, last: last, path: true, times: true)
                facts(current: current, parked: parked, archived: archived, repo: repo, first: first, last: last, path: false, times: true)
                facts(current: current, parked: parked, archived: archived, repo: repo, first: first, last: last, path: false, times: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 18)
        }
        // The words keep to the left; the right of the card is the icon's.
        .padding(.init(top: 14, leading: 20, bottom: 16, trailing: model.badge(of: project, dark: scheme == .dark) == nil ? 186 : 250))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .trailing) { art }
        .background(Skin.surface(scheme))
        .clipShape(.rect(cornerRadius: Skin.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                .strokeBorder(Skin.border(scheme))
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 1, y: 1)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
    }

    /// The bottom row. It is tried whole first, then without the path's
    /// words, then without the times, so it never runs under the icon.
    private func facts(current: Int, parked: Int, archived: Int, repo: String,
                       first: Date?, last: Date?, path: Bool, times: Bool) -> some View {
        HStack(spacing: 8) {
            // One pill for what it holds, with a line between the parts.
            HStack(spacing: 10) {
                fact(current, "doc.text", "current")
                if parked > 0 {
                    rule
                    fact(parked, "pause.circle", "parked")
                }
                if archived > 0 {
                    rule
                    fact(archived, "archivebox", "archived")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Skin.sunk(scheme), in: .capsule)
            .fixedSize()
            .layoutPriority(1)
            if !repo.isEmpty, path {
                Button {
                    // Only a plain folder is opened. Anything else the filing
                    // file names, an app or a script, is shown in the Finder
                    // and never started.
                    if let folder = model.book.repo(of: project) {
                        var isFolder: ObjCBool = false
                        let there = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder)
                        if there, isFolder.boolValue, !NSWorkspace.shared.isFilePackage(atPath: folder.path) {
                            NSWorkspace.shared.open(folder)
                        } else if there {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                    }
                } label: {
                    Pill(filled: false) {
                        Image(systemName: "folder")
                        Text(repo)
                            .fixedSize()
                    }
                }
                .buttonStyle(.plain)
                .help("Open the repo folder")
            }
            if times {
                if let first {
                    Pill(filled: false) {
                        Image(systemName: "calendar.badge.plus")
                        Text(ShelfModel.ago(first))
                    }
                    .help("Started " + first.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityLabel("Started " + ShelfModel.ago(first))
                    .fixedSize()
                    .layoutPriority(1)
                }
                if let last {
                    Pill(filled: false) {
                        Image(systemName: "clock")
                        Text(ShelfModel.ago(last))
                    }
                    .help("Last opened or changed " + last.formatted(date: .abbreviated, time: .shortened))
                    .accessibilityLabel("Last touched " + ShelfModel.ago(last))
                    .fixedSize()
                    .layoutPriority(1)
                }
            }
        }
    }

    /// The project's icon blown up and running off the card's corner, as it
    /// is on the project's card on the board, with its badge whole in the
    /// corner when the repo gives the two apart.
    @ViewBuilder private var art: some View {
        let dark = scheme == .dark
        let tint = ProjectCard.tint(model.place(of: project))
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            if project == Filing.unfiled {
                Image(systemName: "tray")
                    .font(.system(size: 120, weight: .light))
                    .foregroundStyle(Skin.muted(scheme).opacity(0.25))
                    .offset(x: 26, y: 30)
            } else if case .picture(let picture) = model.cover(of: project, dark: dark) {
                // With a badge the icon stops short of the corner, so the
                // badge sits beside it and not on top of it.
                let badged = model.badge(of: project, dark: dark) != nil
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: badged ? 180 : 218, height: badged ? 180 : 218)
                    .rotationEffect(.degrees(-8))
                    .offset(x: badged ? -46 : 52, y: badged ? 44 : 56)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
                if let badge = model.badge(of: project, dark: dark) {
                    Image(nsImage: badge)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 46, height: 46)
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                        .padding(8)
                }
            } else if case .broken = model.emblem(of: project, dark: dark) {
                ProjectIcon(name: project, tint: tint, emblem: model.emblem(of: project, dark: dark), side: 64)
                    .padding(18)
            } else {
                Text(ProjectHero.initials(of: project))
                    .font(.system(size: 150, weight: .heavy, design: .rounded))
                    .kerning(-8)
                    .foregroundStyle(tint.opacity(dark ? 0.6 : 0.5))
                    .fixedSize()
                    .rotationEffect(.degrees(-8))
                    .offset(x: 56, y: 44)
            }
        }
        .frame(width: 250, alignment: .bottomTrailing)
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    private func fact(_ number: Int, _ symbol: String, _ kind: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text("\(number)")
        }
        .help("\(number) \(kind)")
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(Skin.muted(scheme))
    }

    private var rule: some View {
        Rectangle()
            .fill(Skin.border(scheme))
            .frame(width: 1, height: 13)
    }
}

/// One document in a bento card: its name, and under it how it stands and
/// when it was last touched.
private struct BentoRow: View {
    @ObservedObject var model: ShelfModel
    let link: Document
    let selected: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Links.displayName(link))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.white : Skin.text(scheme))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                StandingBadge(standing: model.standing(of: link), selected: selected)
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                    Text(ShelfModel.ago(model.book.lastActivity(of: link)))
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Skin.muted(scheme))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Skin.accent(scheme) : Color.clear, in: .rect(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// An open project's documents as bento cards: one card for each type of
/// document, of unequal sizes, so the room in the window is used rather than
/// run down in one line. The first card, the section touched most recently,
/// takes the full width; the rest go two to a row, wide beside narrow.
struct ProjectBento<Menu: View>: View {
    @ObservedObject var model: ShelfModel
    /// One column, for the shelf standing aside while a document is open.
    let narrow: Bool
    let choose: (Document) -> Void
    @ViewBuilder let menu: (Document) -> Menu
    @Environment(\.colorScheme) private var scheme

    /// The cards after the first, dealt into a wide column and a narrow
    /// one: each goes to whichever is shorter so far, so neither runs long
    /// and no card is stretched to match its neighbour.
    private var columns: (wide: [ProjectGroup], slim: [ProjectGroup]) {
        var wide: [ProjectGroup] = [], slim: [ProjectGroup] = []
        var wideHeight = 0, slimHeight = 0
        for group in model.listed.dropFirst() {
            let height = 2 + (model.isShowing(group) ? group.links.count : 0)
            if wideHeight <= slimHeight {
                wide.append(group)
                wideHeight += height
            } else {
                slim.append(group)
                slimHeight += height
            }
        }
        return (wide, slim)
    }

    var body: some View {
        let all = model.listed
        VStack(spacing: 12) {
            if narrow {
                ForEach(all) { card($0, columns: 1) }
            } else {
                if let first = all.first {
                    card(first, columns: first.links.count > 1 ? 2 : 1)
                }
                let dealt = columns
                if dealt.slim.isEmpty {
                    ForEach(dealt.wide) { card($0, columns: 2) }
                } else {
                    Split(share: 0.56, gap: 12) {
                        VStack(spacing: 12) { ForEach(dealt.wide) { card($0, columns: 1) } }
                        VStack(spacing: 12) { ForEach(dealt.slim) { card($0, columns: 1) } }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 14)
    }

    private func card(_ group: ProjectGroup, columns: Int) -> some View {
        let showing = model.isShowing(group)
        let folder = group.symbol == nil
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Motion.curve(Motion.reshaping)) { model.toggleFolder(group.name) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: group.symbol ?? (group.name == ShelfModel.archive ? "archivebox" : "pause.circle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(folder ? Skin.muted(scheme) : Skin.accent(scheme))
                    Text(group.name)
                        .font(.system(size: 15, weight: .bold))
                        .kerning(-0.3)
                        .foregroundStyle(Skin.text(scheme))
                        .lineLimit(1)
                    Text("\(group.links.count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Skin.muted(scheme))
                    Spacer(minLength: 4)
                    if folder {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Skin.muted(scheme))
                            .rotationEffect(.degrees(showing ? 90 : 0))
                    }
                }
                .padding(.horizontal, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(folder)
            .accessibilityLabel("\(group.name), \(group.links.count) \(group.links.count == 1 ? "document" : "documents")")
            .accessibilityAddTraits(.isHeader)
            if showing {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: columns),
                          alignment: .leading, spacing: 2) {
                    ForEach(group.links) { link in
                        BentoRow(model: model, link: link, selected: model.selection.contains(link.id))
                            .id(link.id)
                            // The first click selects a document; a click on
                            // the one already selected opens it.
                            .onTapGesture {
                                if model.selection == [link.id] {
                                    model.open(link)
                                } else {
                                    choose(link)
                                }
                            }
                            .contextMenu { menu(link) }
                            .accessibilityAddTraits(model.selection.contains(link.id) ? .isSelected : [])
                            .accessibilityAction(named: "Open") { model.open(link) }
                    }
                }
            }
        }
        .padding(.init(top: 14, leading: 8, bottom: showing ? 10 : 14, trailing: 8))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // White cards on the page's own colour, as the site's header card is.
        .background(Skin.surface(scheme), in: .rect(cornerRadius: Skin.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                .strokeBorder(Skin.border(scheme))
        }
    }
}

/// Two views side by side, the first taking a set share of the width, each
/// as tall as it needs and both starting at the top.
private struct Split: Layout {
    let share: CGFloat
    let gap: CGFloat

    private func widths(_ whole: CGFloat) -> (CGFloat, CGFloat) {
        let first = ((whole - gap) * share).rounded()
        return (first, whole - gap - first)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = proposal.width ?? 400
        guard subviews.count == 2 else { return CGSize(width: whole, height: 0) }
        let (first, second) = widths(whole)
        let tall = max(subviews[0].sizeThatFits(ProposedViewSize(width: first, height: nil)).height,
                       subviews[1].sizeThatFits(ProposedViewSize(width: second, height: nil)).height)
        return CGSize(width: whole, height: tall)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (first, second) = widths(bounds.width)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: first, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + first + gap, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: second, height: nil))
    }
}

/// One project on the board: its name, how much is in it, and what was last
/// added to it.
struct ProjectCard: View {
    let group: ProjectGroup
    let tint: Color
    let compact: Bool
    /// Whether the keyboard is on this card.
    let chosen: Bool
    /// The project's own app icon, once it has one.
    var emblem = ShelfModel.Emblem.placeholder
    /// The icon's badge on its own, when the repo gives one.
    var badge: NSImage?
    /// Where the card comes in its row, counted from the right: the
    /// right-most card arrives first.
    var order = 0
    /// Drawn in place, with no arriving.
    var still = false
    let open: () -> Void
    @State private var hovering = false

    static func tint(_ place: Int) -> Color {
        let all: [Color] = [.blue, .purple, .orange, .green, .pink, .teal, .indigo, .brown, .mint, .red, .cyan, .yellow]
        return all[place % all.count]
    }

    private var loose: Bool {
        [Filing.unfiled, ShelfModel.archive, ShelfModel.parked].contains(group.name)
    }

    private var broken: Bool {
        if case .broken = emblem { return true }
        return false
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1, height: 11)
    }

    private func count(_ number: Int, _ symbol: String, _ kind: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text("\(number)")
        }
        .help("\(number) \(kind)")
    }

    private var symbol: String {
        switch group.name {
        case Filing.unfiled: return "tray"
        case ShelfModel.archive: return "archivebox"
        case ShelfModel.parked: return "pause.circle"
        default: return "folder.fill"
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    private var counts: some View {
        HStack(spacing: 6) {
            count(group.links.count, "doc.text", "current")
            if group.parked > 0 {
                divider
                count(group.parked, "pause.circle", "parked")
            }
            if group.archived > 0 {
                divider
                count(group.archived, "archivebox", "archived")
            }
        }
        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        .foregroundStyle(Skin.muted(scheme))
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Skin.sunk(scheme), in: .capsule)
    }

    @ViewBuilder private func icon(side: CGFloat) -> some View {
        if loose {
            Image(systemName: symbol)
                .font(.system(size: side * 0.6))
                .foregroundStyle(Skin.muted(scheme))
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            ProjectIcon(name: group.name, tint: tint, emblem: emblem, side: side)
        }
    }

    var body: some View {
        let shown = arrived || still || reduceMotion
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                if !compact {
                    // Where the site's card has its cover picture: the
                    // project's icon, on a deeper tile that fills the top.
                    if loose || broken {
                        ZStack {
                            Skin.sunkDeep(scheme)
                            icon(side: 46)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: CardBand.height)
                    } else {
                        // The icon blown up into the top of the card, running
                        // off its corner, as a cover picture would.
                        CardBand(style: .bleed, name: group.name, tint: tint, emblem: emblem, badge: badge)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if compact { icon(side: 22) }
                        Text(group.name)
                            .font(.system(size: compact ? 13 : 16, weight: .bold))
                            .kerning(-0.3)
                            .foregroundStyle(Skin.text(scheme))
                            .lineLimit(1)
                    }
                    if !compact {
                        // The newest document, as the card's one line about
                        // what is going on in the project.
                        Text(group.links.first.map(Links.displayName) ?? "Nothing current")
                            .font(.system(size: 12))
                            .foregroundStyle(Skin.muted(scheme))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    counts
                        .padding(.top, compact ? 2 : 6)
                }
                .padding(.init(top: compact ? 10 : 12, leading: 14, bottom: 14, trailing: 14))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // White under the picture, on the page's colour, with a thin
            // border as the header card has.
            // Under the pointer the card stays its own colour and lifts: a
            // card that rises and greys at once reads as pressed in, or off.
            .background(Skin.surface(scheme))
            .clipShape(.rect(cornerRadius: Skin.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                    .strokeBorder(hovering ? Skin.muted(scheme).opacity(0.45) : Skin.border(scheme))
            }
            .shadow(color: .black.opacity(hovering ? (scheme == .dark ? 0.45 : 0.12) : 0), radius: hovering ? 10 : 0, y: hovering ? 5 : 0)
            .overlay {
                if chosen {
                    RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                        .strokeBorder(Skin.accent(scheme), lineWidth: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .offset(y: hovering ? -2 : 0)
        .animation(.easeOut(duration: 0.15), value: hovering)
        // Cards drop in from the top right, one after another.
        .opacity(shown ? 1 : 0)
        .offset(x: shown ? 0 : 28, y: shown ? 0 : -24)
        .scaleEffect(shown ? 1 : 0.97)
        .onAppear {
            guard !arrived else { return }
            withAnimation(.easeOut(duration: 0.4).delay(Double(order) * 0.07 + 0.05)) { arrived = true }
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name), \(group.links.count) current"
            + (group.parked > 0 ? ", \(group.parked) parked" : "")
            + (group.archived > 0 ? ", \(group.archived) archived" : "")
            + (broken ? ", repo not found" : ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }
}

/// A project's heading. It stays at the top while its documents scroll under
/// it, so it has a blurred backing of its own.
private struct ProjectHeader: View {
    let name: String
    let count: Int
    let open: Bool
    /// Drawn as a folder inside a project: its Archive, its Parked.
    var folder = false
    /// The picture for a type of document.
    var symbol: String?
    let toggle: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if folder { section } else { bar }
    }

    /// Inside a project: a type of document, or its Archive, as a section
    /// title in the site's manner. Heavy, tight, with nothing drawn behind.
    private var section: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: symbol ?? (name == ShelfModel.archive ? "archivebox" : "pause.circle"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Skin.accent(scheme))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.system(size: 17, weight: .bold))
                    .kerning(-0.3)
                    .foregroundStyle(Skin.text(scheme))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Skin.muted(scheme))
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Skin.muted(scheme))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityLabel("\(name), \(count) \(count == 1 ? "document" : "documents")")
        .accessibilityValue(open ? "open" : "folded")
        .accessibilityAddTraits(.isHeader)
    }

    private var bar: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                if folder {
                    Image(systemName: symbol ?? (name == ShelfModel.archive ? "archivebox" : "pause.circle"))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityLabel("\(name), \(count) \(count == 1 ? "document" : "documents")")
        .accessibilityValue(open ? "open" : "folded")
        .accessibilityAddTraits(.isHeader)
    }
}

/// The projects a document can be moved to.
private struct MoveMenu: View {
    @ObservedObject var model: ShelfModel
    let links: [Document]
    let undo: UndoManager?

    var body: some View {
        Menu("Move to") {
            ForEach(model.book.names, id: \.self) { name in
                Button(name) { model.move(links, to: name, undo: undo) }
            }
            if !model.book.names.isEmpty { Divider() }
            Button("New Project…") {
                model.filingNew = links
                model.namingProject = true
            }
            Button(Filing.unfiled) { model.move(links, to: Filing.unfiled, undo: undo) }
        }
    }
}

/// A document's standing, said beside its name: a dot for in use, a word
/// for anything that is not simply current.
private struct StandingBadge: View {
    let standing: Filing.Standing
    let selected: Bool

    private var tint: Color {
        switch standing {
        case .inUse: return .green
        case .stale: return .orange
        case .parked: return .blue
        default: return .secondary
        }
    }

    var body: some View {
        switch standing {
        case .current:
            EmptyView()
        case .inUse:
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
                .help("In use: changed or opened in the last two weeks")
                .accessibilityLabel("In use")
        default:
            Text(standing.rawValue)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(tint.opacity(selected ? 0.0 : 0.16), in: .capsule)
                .overlay { if selected { Capsule().strokeBorder(.white.opacity(0.7)) } }
                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(tint))
                .fixedSize()
        }
    }
}

/// Where a document stands: current, parked or archived.
private struct StateMenu: View {
    @ObservedObject var model: ShelfModel
    let links: [Document]
    let undo: UndoManager?

    var body: some View {
        // The type: the one the name gives it, or one chosen here.
        let kinds = Set(links.map { model.book.kind(of: $0) })
        let byHand = links.contains { model.book.kind[Links.pageKey($0.url)] != nil }
        Menu("Type") {
            ForEach(model.book.kindNames, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { kinds == [name] },
                                           set: { _ in model.setKind(name, for: links, undo: undo) }))
            }
            Divider()
            Button("Decide by Name") { model.setKind(nil, for: links, undo: undo) }
                .disabled(!byHand)
        }
        let states = Set(links.map(model.state(of:)))
        if states != [.done] { Button("Archive") { model.set(.done, for: links, undo: undo) } }
        if states != [.parked] { Button("Park") { model.set(.parked, for: links, undo: undo) } }
        if states != [.current] { Button("Make Current") { model.set(.current, for: links, undo: undo) } }
    }
}

/// One document in the list: its name, the site it is on, and its menu.
private struct DocumentRow: View {
    @ObservedObject var model: ShelfModel
    let link: Document
    /// Drawn closely, for the shelf standing aside while a document is open.
    let compact: Bool
    /// The first document has no line above it.
    let isFirst: Bool
    /// Whether this row is the chosen one.
    let selected: Bool
    let undo: UndoManager?
    @State private var hovering = false

    /// The icon keeps one size and one place beside the name, at both sizes of
    /// shelf. The name sits on the same line as the icon rather than in a
    /// stack beside it, so that nothing happening below that line can move the
    /// two against one another: when the site gives up its room, the line the
    /// icon and the name share does not change height, and neither of them
    /// stirs. They used to be in separate stacks, and drifted apart for the
    /// length of the movement.
    private static let iconWidth: CGFloat = 20
    private static let gap: CGFloat = 10

    /// The sub-line's own height, given rather than left to the text, so that
    /// the row knows exactly how much room it is about to give up and can keep
    /// the name in the middle of what is left. It follows the reader's text
    /// size like any other measurement here.
    @ScaledMetric(relativeTo: .caption) private var siteLineHeight: CGFloat = 15

    /// The site under the name is worth its room at full size and is not worth
    /// it at the small one. It is drawn down to nothing rather than taken out:
    /// taking it out would rebuild the row, and a row being rebuilt in the
    /// middle of a movement is what reads as a flicker.
    private var siteHeight: CGFloat { compact ? 0 : siteLineHeight }

    // The name is not moved. It used to be brought down to the middle of the
    // row while the site was gone but the row had not yet closed, so that it
    // did not sit high in an empty box. Measured, that was a drop of eight
    // points and a rise of nine a moment later — every name bobbing down and
    // back while its neighbours did the same at overlapping times, which reads
    // as the documents moving in no order at all. The name stays where it is
    // and the row closes up under it.

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: Self.gap) {
                    Image(systemName: "doc.text")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85))
                                              : AnyShapeStyle(.secondary))
                    .frame(width: Self.iconWidth)
                    .accessibilityHidden(true)
                Text(Links.displayName(link))
                    .lineLimit(1)
                    .truncationMode(.middle)
                StandingBadge(standing: model.standing(of: link), selected: selected)
                Spacer(minLength: 8)
                Menu {
                    Button("Open") { model.open(link) }
                    Button("Rename…") { model.renaming = link }
                    Button("Copy Link") { model.copyLink(link) }
                    MoveMenu(model: model, links: [link], undo: undo)
                    StateMenu(model: model, links: [link], undo: undo)
                    Divider()
                    Button("Remove from Shelf") { model.remove(link, undo: undo) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(hovering || model.selection.contains(link.id) ? 1 : 0)
                .accessibilityLabel("Actions for \(Links.displayName(link))")
            }
            Text(model.trail(of: link))
                .font(.caption)
                .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8))
                                          : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.leading, Self.iconWidth + Self.gap)
                .opacity(compact ? 0 : 1)
                // Coming back, each row waits a little longer than the one
                // above it. Going, they all leave together: the shelf is on
                // its way out and there is nothing there to watch.
                .frame(height: siteHeight)
                .clipped()
        }
        .padding(.vertical, compact ? 3 : 4)
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                // The accent colour rather than the system's selection colour:
                // the shelf stands aside while a document is being read, so it
                // is not the window being worked in, and the system would draw
                // its selection as a grey barely darker than the shelf itself.
                .fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear))
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .overlay(alignment: .top) {
            // The line above this document. The first has nothing above it.
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .padding(.leading, Self.iconWidth + Self.gap + 8)
                .opacity(compact || isFirst ? 0 : 1)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .help(link.url)
    }
}

// MARK: - Sheets

private struct AddSheet: View {
    @ObservedObject var model: ShelfModel
    @Binding var typed: String
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    private var looksRight: Bool {
        Links.valid(typed.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a Document")
                .font(.headline)
            Text("Paste the address of a document. It is kept on the shelf until you remove it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("https://", text: $typed)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(save)
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func save() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            problem = "Paste a link first."
            return
        }
        guard looksRight else {
            problem = "That is not a web address. It should start with https://"
            return
        }
        model.add(text, undo: undo)
        typed = ""
        dismiss()
    }
}

private struct RenameSheet: View {
    @ObservedObject var model: ShelfModel
    let link: Document
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Document")
                .font(.headline)
            Text("The name shows on the shelf. The link does not change.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { name = Links.displayName(link) }
    }

    private func save() {
        model.rename(link, to: name, undo: undo)
        dismiss()
    }
}

private struct ProjectSheet: View {
    @ObservedObject var model: ShelfModel
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Project")
                .font(.headline)
            Text(model.filingNew.count == 1
                 ? "The document moves into the new project."
                 : "The \(model.filingNew.count) documents move into the new project.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func save() {
        let wanted = Links.cleanTitle(name)
        guard !wanted.isEmpty else { return }
        model.move(model.filingNew, to: wanted, undo: undo)
        model.filingNew = []
        dismiss()
    }
}

/// The open project's documents laid out without the scrolling, so that a
/// picture can be made of them: `Documents --list file.png --project Name`.
struct ProjectPicture: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            if let project = model.current {
                ProjectHero(model: model, project: project)
                    .padding(.top, 10)
            }
            ProjectBento(model: model, narrow: false) { _ in } menu: { _ in EmptyView() }
            if let project = model.current { RepoShelf(model: model, project: project, still: true) }
        }
        .background(Skin.page(scheme))
        .padding(.vertical, 4)
    }
}

/// The top of a project card, tried three ways, for choosing between:
/// `Documents --mock file.png [--dark]`.
struct CardBand: View {
    enum Style: String, CaseIterable {
        case bleed = "A  Oversized, running off the corner"
        case fill = "B  Filling the whole top"
        case glow = "C  Large, on its own blurred colour"
    }

    let style: Style
    let name: String
    let tint: Color
    let emblem: ShelfModel.Emblem
    /// The icon's badge on its own. Given one, the picture is the icon
    /// without its badge, and the badge sits whole in the corner.
    var badge: NSImage?
    @Environment(\.colorScheme) private var scheme
    static let height: CGFloat = 96

    private var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    private var picture: NSImage? {
        if case .picture(let image) = emblem { return image }
        return nil
    }

    var body: some View {
        ZStack {
            switch style {
            case .bleed:
                if let picture {
                    Skin.sunkDeep(scheme)
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 150, height: 150)
                        .rotationEffect(.degrees(-8))
                        // With a badge the icon stops short of the corner,
                        // so the badge sits beside it and not on top of it.
                        .offset(x: badge == nil ? 34 : -12, y: 26)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                } else {
                    tint.opacity(scheme == .dark ? 0.22 : 0.16)
                    Text(initials)
                        .font(.system(size: 120, weight: .heavy, design: .rounded))
                        .kerning(-6)
                        .foregroundStyle(tint.opacity(0.55))
                        .rotationEffect(.degrees(-8))
                        .offset(x: 30, y: 22)
                }
            case .fill:
                if let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(1.25)
                } else {
                    tint.opacity(scheme == .dark ? 0.3 : 0.22)
                    Text(initials)
                        .font(.system(size: 76, weight: .heavy, design: .rounded))
                        .kerning(-3)
                        .foregroundStyle(tint)
                }
            case .glow:
                if let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(2.2)
                        .blur(radius: 26)
                        .opacity(0.85)
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 78, height: 78)
                        .shadow(color: .black.opacity(0.22), radius: 9, y: 5)
                } else {
                    tint.opacity(scheme == .dark ? 0.3 : 0.22)
                    Circle()
                        .fill(tint.opacity(0.35))
                        .frame(width: 150, height: 150)
                        .blur(radius: 30)
                        .offset(x: 40, y: 20)
                    Text(initials)
                        .font(.system(size: 54, weight: .heavy, design: .rounded))
                        .kerning(-2)
                        .foregroundStyle(tint)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if let badge {
                Image(nsImage: badge)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    .padding(6)
            }
        }
    }
}

struct CardMockups: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.colorScheme) private var scheme
    let projects = ["Documents App", "Resume Builder", "Ledger"]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(CardBand.Style.allCases, id: \.self) { style in
                VStack(alignment: .leading, spacing: 8) {
                    Text(style.rawValue)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Skin.text(scheme))
                    HStack(spacing: 12) {
                        ForEach(projects, id: \.self) { project in
                            VStack(alignment: .leading, spacing: 0) {
                                CardBand(style: style, name: project,
                                         tint: ProjectCard.tint(model.place(of: project)),
                                         emblem: model.emblem(of: project, dark: scheme == .dark))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(project)
                                        .font(.system(size: 16, weight: .bold))
                                        .kerning(-0.3)
                                        .foregroundStyle(Skin.text(scheme))
                                    Text("Newest document title")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Skin.muted(scheme))
                                }
                                .padding(.init(top: 12, leading: 14, bottom: 14, trailing: 14))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .background(Skin.sunk(scheme))
                            .clipShape(.rect(cornerRadius: Skin.radius, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}
