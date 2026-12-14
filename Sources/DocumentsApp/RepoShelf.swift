//  RepoShelf.swift
//  A project's repo on its page: the skills and Markdown files in the repo
//  folder it is tied to, read fresh from the folder each time, and a
//  read-only window to read one in.

import AppKit
import DocumentsCore
import SwiftUI
import WebKit

extension Defaults {
    /// Whether projects show the skills and Markdown files of their repos:
    /// a source of its own, switched on beside the connections.
    static let showsRepoFiles = "showsRepoFiles"
}

/// The switch for repo files, as Settings and the empty shelf show it.
struct RepoFilesToggle: View {
    @AppStorage(Defaults.showsRepoFiles) private var on = false
    var compact = false

    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Repo folders on this Mac")
                Text("Skills and Markdown files from each project's repo folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(DrawnSwitch())
    }
}

/// A switch drawn in SwiftUI rather than by AppKit, so that it looks the
/// same in the window and in a picture of it.
struct DrawnSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            Spacer(minLength: 8)
            Capsule()
                .fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.3))
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                        .padding(2)
                }
                .animation(.easeOut(duration: 0.15), value: configuration.isOn)
                .onTapGesture { configuration.isOn.toggle() }
                .accessibilityRepresentation { Toggle("Repo files", isOn: configuration.$isOn) }
        }
    }
}

/// The "Skills" and "Repo files" cards under a project's documents.
struct RepoShelf: View {
    @ObservedObject var model: ShelfModel
    let project: String
    /// Drawn to a picture: read at once, not in the background.
    var still = false
    @Environment(\.colorScheme) private var scheme
    @State private var found: RepoFiles.Found?
    /// Why the repo could not be read, to say so in place of its files.
    @State private var trouble: String?
    @State private var closed: Set<RepoFiles.File.Kind> = []
    @State private var askingGitHub = false

    @AppStorage(Defaults.showsRepoFiles) private var folders = false
    @AppStorage(Defaults.showsGitHub) private var github = false
    @ObservedObject private var account = GitHubAccount.shared

    /// Where the files come from: the folder on this Mac when there is one
    /// (fresher, and holds work not yet pushed), else the repo on GitHub.
    private enum Source: Equatable {
        case folder(URL)
        case github(String)
    }

    private var folder: URL? { model.book.repo(of: project) }
    private var githubRepo: String? { model.book.github[project].flatMap { $0.isEmpty ? nil : $0 } }

    private var source: Source? {
        if folders, let folder { return .folder(folder) }
        if github, let githubRepo { return .github(githubRepo) }
        return nil
    }

    private var lookKey: String {
        switch source {
        case .folder(let url): return "f:" + url.path
        case .github(let repo): return "g:" + repo + (account.signedIn ? "+" : "")
        case nil: return ""
        }
    }

    var body: some View {
        if folders || github || still { shelf }
    }

    private var shelf: some View {
        Group {
            if source == nil, !still {
                // Not tied to a repo yet: a quiet way to do it.
                HStack(spacing: 16) {
                    if folders {
                        linkButton("Link this project's repo folder…", symbol: "folder.badge.plus",
                                   help: "Show the skills and Markdown files from the folder its repo is cloned into") { chooseFolder() }
                    }
                    if github {
                        linkButton("Link a GitHub repo…", symbol: "link.badge.plus",
                                   help: "Show the skills and Markdown files from its repo on GitHub") { askingGitHub = true }
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }
            if let source {
                if let trouble {
                    Label(trouble, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(Skin.muted(scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 14)
                } else if let found = found ?? (still ? stillScan(source) : nil),
                          !found.skills.isEmpty || !found.files.isEmpty {
                    let from = { if case .github = source { return "from GitHub" } else { return "from the repo" } }()
                    VStack(spacing: 12) {
                        if !found.skills.isEmpty {
                            card("Skills", symbol: "wand.and.stars", kind: .skill, files: found.skills, from: from)
                        }
                        if !found.files.isEmpty {
                            card("Repo files", symbol: "doc.text", kind: .file, files: found.files, from: from,
                                 note: found.cutOff ? "Only the first \(RepoFiles.limit) are listed." : nil)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                }
                if !still { HStack(spacing: 12) {
                    Spacer()
                    if case .github(let repo) = source {
                        Text(repo)
                        Button("Change…") { askingGitHub = true }
                        Button("Unlink") { setGitHub(nil) }
                    } else {
                        Button("Change Repo Folder…") { chooseFolder() }
                        Button("Unlink") { setFolder(nil) }
                    }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Skin.muted(scheme))
                .padding(.horizontal, 20)
                .padding(.bottom, 14) }
            }
        }
        .task(id: lookKey) { await look() }
        // Read again whenever the app comes forward, so a file added or
        // changed in the repo shows without leaving the project.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await look() }
        }
        .sheet(isPresented: $askingGitHub) {
            GitHubRepoSheet(project: project, current: githubRepo) { setGitHub($0) }
        }
    }

    private func linkButton(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.callout)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Skin.accent(scheme))
        .help(help)
    }

    private func stillScan(_ source: Source) -> RepoFiles.Found? {
        if case .folder(let url) = source { return RepoFiles.scan(url) }
        return nil
    }

    /// Asks for the folder the project's repo is cloned into.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Link"
        panel.message = "Choose the folder of \(project)'s repo: the one with its README."
        if let folder { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        setFolder(chosen)
    }

    private func setFolder(_ chosen: URL?) {
        let path = chosen.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        change { $0.repos[project] = path }
    }

    private func setGitHub(_ repo: String?) {
        change { $0.github[project] = repo }
    }

    private func change(_ edit: (inout Filing.Book) -> Void) {
        do {
            try Filing(beside: model.store).change(edit)
            found = nil
            trouble = nil
            model.reload()
        } catch {
            model.problem = error.localizedDescription
        }
    }

    private func look() async {
        guard !still, let source else { return }
        switch source {
        case .folder(let url):
            let (there, scanned) = await Task.detached(priority: .utility) {
                var isFolder: ObjCBool = false
                let there = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
                return (there, there ? RepoFiles.scan(url) : RepoFiles.Found())
            }.value
            trouble = there ? nil : "The repo folder is not at \(url.path)"
            if scanned != found { found = scanned }
        case .github(let repo):
            do {
                let scanned = try await account.client.scan(repo)
                trouble = nil
                if scanned != found { found = scanned }
            } catch {
                // Keep what was shown when GitHub cannot be reached for a
                // moment; say why only when there is nothing to show.
                if found == nil { trouble = error.localizedDescription }
            }
        }
    }

    private func card(_ title: String, symbol: String, kind: RepoFiles.File.Kind, files: [RepoFiles.File],
                      from: String, note: String? = nil) -> some View {
        let showing = !closed.contains(kind)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Motion.curve(Motion.reshaping)) {
                    if showing { closed.insert(kind) } else { closed.remove(kind) }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Skin.accent(scheme))
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .kerning(-0.3)
                        .foregroundStyle(Skin.text(scheme))
                    Text("\(files.count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Skin.muted(scheme))
                    Text(from)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Skin.muted(scheme))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Skin.muted(scheme))
                        .rotationEffect(.degrees(showing ? 90 : 0))
                }
                .padding(.horizontal, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            if showing {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top),
                                         count: model.tucked ? 1 : 2),
                          alignment: .leading, spacing: 2) {
                    ForEach(files) { file in
                        RepoRow(file: file)
                    }
                }
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Skin.muted(scheme))
                        .padding(.horizontal, 8)
                }
            }
        }
        .padding(.init(top: 14, leading: 8, bottom: showing ? 10 : 14, trailing: 8))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Skin.surface(scheme), in: .rect(cornerRadius: Skin.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Skin.radius, style: .continuous)
                .strokeBorder(Skin.border(scheme))
        }
    }
}

private struct RepoRow: View {
    let file: RepoFiles.File
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    /// A skill's description; a file's title and the folder it is in.
    private var subline: String {
        if file.kind == .skill { return file.summary.isEmpty ? file.path : file.summary }
        let folder = (file.path as NSString).deletingLastPathComponent
        return [file.summary, folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(file.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Skin.text(scheme))
                .lineLimit(1)
            Text(subline)
                .font(.system(size: 11))
                .foregroundStyle(Skin.muted(scheme))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Skin.sunk(scheme) : Color.clear, in: .rect(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { RepoFileWindow.show(file) }
        .contextMenu {
            Button("Open") { RepoFileWindow.show(file) }
            if file.github != nil {
                Button("Open on GitHub") { NSWorkspace.shared.open(file.url) }
            } else {
                Button("Open in Editor") { RepoFileWindow.openInEditor(file.url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            }
        }
        .help(file.github.map { "\($0): \(file.path)" } ?? file.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open") { RepoFileWindow.show(file) }
    }
}

/// A repo file shown as a page: read-only, read again whenever the window
/// comes forward, with buttons to edit it elsewhere or find it in Finder.
@MainActor
final class RepoFileWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    private static var open: [URL: RepoFileWindow] = [:]

    static func show(_ entry: RepoFiles.File) {
        let file = entry.url
        if let shown = open[file] {
            shown.showWindow(nil)
            shown.window?.makeKeyAndOrderFront(nil)
            shown.reload()
            return
        }
        let made = RepoFileWindow(file: file, path: entry.path, github: entry.github)
        open[file] = made
        made.showWindow(nil)
        made.window?.makeKeyAndOrderFront(nil)
    }

    /// The app the Mac opens Markdown with.
    static func openInEditor(_ file: URL) {
        NSWorkspace.shared.open(file)
    }

    private let file: URL
    private let path: String
    /// The repo on GitHub it is read from, or nil for a file on this Mac.
    private let github: String?
    private let web: WKWebView
    private var shownText: String?
    private var reading: Task<Void, Never>?

    private init(file: URL, path: String, github: String?) {
        self.file = file
        self.path = path
        self.github = github
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .init(x: 0, y: 0, width: 820, height: 760), configuration: configuration)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 820, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = file.lastPathComponent
        window.subtitle = github.map { "\($0) · \(path)" } ?? path
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("RepoFile")
        window.center()
        super.init(window: window)
        window.delegate = self
        web.navigationDelegate = self
        let toolbar = NSToolbar(identifier: "RepoFile")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        reload()
    }

    required init?(coder: NSCoder) { nil }

    func reload() {
        if let github {
            reading?.cancel()
            reading = Task { [path] in
                let text: String
                do {
                    text = try await GitHubAccount.shared.client.read(github, path)
                } catch {
                    // Keep the page shown when GitHub cannot be reached.
                    guard shownText == nil else { return }
                    text = "_\(error.localizedDescription)_"
                }
                guard !Task.isCancelled else { return }
                show(text)
            }
            return
        }
        show(RepoFiles.read(file) ?? "_This file is no longer there, or cannot be read._")
    }

    private func show(_ text: String) {
        guard text != shownText else { return }
        shownText = text
        web.loadHTMLString(MarkdownPage.html(text, title: file.lastPathComponent), baseURL: nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { reload() }

    func windowWillClose(_ notification: Notification) {
        reading?.cancel()
        Self.open[file] = nil
    }

    // Links go to the web browser; the page itself never changes.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url,
           ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(action.navigationType == .other ? .allow : .cancel)
    }

    @objc fileprivate func edit() { Self.openInEditor(file) }
    @objc fileprivate func onGitHub() { NSWorkspace.shared.open(file) }
    fileprivate var fromGitHub: Bool { github != nil }
    @objc fileprivate func reveal() { NSWorkspace.shared.activateFileViewerSelecting([file]) }
}

extension RepoFileWindow: NSToolbarDelegate {
    private static let editItem = NSToolbarItem.Identifier("edit")
    private static let revealItem = NSToolbarItem.Identifier("reveal")
    private static let githubItem = NSToolbarItem.Identifier("github")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        fromGitHub ? [.flexibleSpace, Self.githubItem] : [.flexibleSpace, Self.revealItem, Self.editItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = true
        item.target = self
        if id == Self.githubItem {
            item.label = "Open on GitHub"
            item.toolTip = "Open the file on github.com"
            item.image = NSImage(systemSymbolName: "safari", accessibilityDescription: "Open on GitHub")
            item.action = #selector(onGitHub)
        } else if id == Self.editItem {
            item.label = "Open in Editor"
            item.toolTip = "Open in the app the Mac edits Markdown with"
            item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "Open in Editor")
            item.action = #selector(edit)
        } else {
            item.label = "Show in Finder"
            item.toolTip = "Show the file in Finder"
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Show in Finder")
            item.action = #selector(reveal)
        }
        return item
    }
}

/// Asks for a project's repo on GitHub, as its address or `owner/name`.
struct GitHubRepoSheet: View {
    let project: String
    let current: String?
    let chosen: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    private var repo: String? { GitHubRepos.repoName(from: typed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link \(project) to a GitHub repo")
                .font(.headline)
            Text("Paste the repo's address from github.com, or type owner/name.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("https://github.com/owner/name", text: $typed)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Link", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(repo == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { typed = current ?? "" }
    }

    private func save() {
        guard let repo else { return }
        chosen(repo)
        dismiss()
    }
}
