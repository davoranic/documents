//  RepoFilesTests.swift
//  A made-up repo's skills and Markdown files, and Markdown read as a page.

import Foundation
import Testing
import DocumentsCore

/// A made-up repo, with the folders that must be left out.
private func madeUpRepo() throws -> URL {
    let repo = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("repo-\(UUID().uuidString)", isDirectory: true)
    func put(_ path: String, _ text: String) throws {
        let file = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    try put("README.md", "# Garden planner\n")
    try put("CLAUDE.md", "Rules.\n")
    try put("CHANGELOG.md", "## 1.0\n")
    try put("notes.txt", "not markdown")
    try put(".claude/skills/watering/SKILL.md", "---\nname: watering\ndescription: >\n  When to water\n  each bed.\n---\n# Watering\n")
    try put("skills/pruning/SKILL.md", "---\nname: \"pruning\"\ndescription: Cut back in spring.\n---\nBody\n")
    try put("skills/empty/notes.md", "no skill here")
    try put("docs/setup.md", "Setup")
    try put("docs/guides/beds.md", "Beds")
    try put("docs/node_modules/pkg/readme.md", "fetched")
    try put("node_modules/pkg/README.md", "fetched")
    try put(".build/x.md", "built")
    try put(".claude/worktrees/other/README.md", "a worktree")
    try put("Sources/inner.md", "deep source note")
    try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent("linked.md"),
                                               withDestinationURL: repo.appendingPathComponent("README.md"))
    return repo
}

@Test func aRepoGivesItsSkillsAndMarkdownAndNothingElse() throws {
    let repo = try madeUpRepo()
    let found = RepoFiles.scan(repo)
    #expect(found.skills.map(\.name) == ["watering", "pruning"])
    #expect(found.skills[0].summary == "When to water each bed.")
    #expect(found.skills[1].summary == "Cut back in spring.")
    #expect(found.skills[0].path == ".claude/skills/watering/SKILL.md")
    #expect(found.files.map(\.path) == ["README.md", "CLAUDE.md", "CHANGELOG.md", "docs/guides/beds.md", "docs/setup.md"])
    #expect(!found.cutOff)
}

@Test func aHugeRepoIsCutOff() throws {
    let repo = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("big-\(UUID().uuidString)/docs", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    for n in 0..<(RepoFiles.limit + 5) {
        try "x".write(to: repo.appendingPathComponent("page\(n).md"), atomically: true, encoding: .utf8)
    }
    let found = RepoFiles.scan(repo.deletingLastPathComponent())
    #expect(found.files.count == RepoFiles.limit)
    #expect(found.cutOff)
}

@Test func aMissingRepoGivesNothing() {
    let found = RepoFiles.scan(URL(fileURLWithPath: "/no/such/made-up/repo"))
    #expect(found.skills.isEmpty && found.files.isEmpty)
}

@Test func markdownBecomesAPage() {
    let page = MarkdownPage.blocks("""
    # Title
    Some **bold** and *soft* words with `code <b>` and [a link](https://example.com) and [here](docs/x.md).

    - one
    - two
      - inner
    1. first

    > quoted

    | A | B |
    |---|---|
    | 1 | 2 |

    ```
    <script>alert(1)</script>
    ```
    <img src=x onerror=alert(1)>
    """)
    #expect(page.contains("<h1>Title</h1>"))
    #expect(page.contains("<strong>bold</strong>"))
    #expect(page.contains("<em>soft</em>"))
    #expect(page.contains("<code>code &lt;b&gt;</code>"))
    #expect(page.contains("<a href=\"https://example.com\">a link</a>"))
    #expect(page.contains("<span class=\"local\">here</span>"))
    #expect(page.contains("<ul><li>one</li><li>two<ul><li>inner</li></ul></li></ul>"))
    #expect(page.contains("<ol><li>first</li></ol>"))
    #expect(page.contains("<blockquote><p>quoted</p>\n</blockquote>"))
    #expect(page.contains("<th>A</th>") && page.contains("<td>2</td>"))
    #expect(page.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
    #expect(!page.contains("<img"))
    #expect(!page.contains("<script"))
}

@Test func aSkillsFrontMatterIsShownAsATable() {
    let html = MarkdownPage.html("---\nname: watering\ndescription: When to water.\n---\n# Watering\n", title: "SKILL.md")
    #expect(html.contains("<table class=\"front\"><tr><th>name</th><td>watering</td></tr><tr><th>description</th>"))
    #expect(html.contains("<h1>Watering</h1>"))
    #expect(html.contains("default-src 'none'"))
}

@Test func aChatsRepoIsFoundAboveItsFolderAndOutsideWorktrees() throws {
    let repo = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tie-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let inner = repo.appendingPathComponent("Sources/App").path
    let worktree = repo.appendingPathComponent(".claude/worktrees/some-branch/Sources").path
    let expected = (repo.path as NSString).abbreviatingWithTildeInPath
    #expect(Filing.Book.repoFolder(ofChatFolder: inner) == expected)
    #expect(Filing.Book.repoFolder(ofChatFolder: worktree) == expected)
    #expect(Filing.Book.repoFolder(ofChatFolder: "/no/such/made-up/folder") == nil)
}
