//  StoreTests.swift
//  The shelf file is shared with the Rust apps, so these are the Rust store's
//  own tests, kept in step: the same cases, and one more that the file Swift
//  writes back is the file Rust would have written.

import Foundation
import Testing
import DocumentsCore
@testable import DocumentsApp

private func tempStore(_ name: String) -> Store {
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("shelf-store-\(name)-\(ProcessInfo.processInfo.processIdentifier).json")
    try? FileManager.default.removeItem(at: path)
    return Store(path: path)
}

@Test func onlyWebLinksAreAccepted() {
    #expect(Links.valid("https://claude.ai/artifact/abc"))
    #expect(Links.valid("http://example.com"))
    #expect(!Links.valid("javascript:alert(1)"))
    #expect(!Links.valid("https://"))
    #expect(!Links.valid("https://exa mple.com"))
    #expect(!Links.valid("claude.ai/artifact/abc"))
}

@Test func linksAreFoundInText() {
    let text = "see https://a.com/x and <https://b.com> then https://a.com/x again, not ftp://c"
    #expect(Links.found(in: text) == ["https://a.com/x", "https://b.com"])
    #expect(Links.found(in: "just words").isEmpty)
}

@Test func savingTheSameLinkTwiceKeepsOne() throws {
    let store = tempStore("dup")
    let first = try store.add(url: "https://claude.ai/a", title: "Plan")
    #expect(!first.already)
    let second = try store.add(url: "https://claude.ai/a", title: "Other")
    #expect(second.already)
    #expect(first.link.id == second.link.id)
    #expect(second.link.title == "Plan")
    #expect(try store.list().count == 1)
    try? FileManager.default.removeItem(at: store.path)
}

@Test func renameRemoveAndIds() throws {
    let store = tempStore("ops")
    let a = try store.add(url: "https://x.com/1", title: "").link
    let b = try store.add(url: "https://x.com/2", title: "Two").link
    #expect(try store.nameIfUntitled(url: "https://x.com/1", title: "One"))
    #expect(try !store.nameIfUntitled(url: "https://x.com/2", title: "Nope"))
    #expect(try store.rename(b.id, to: "Second")?.title == "Second")
    #expect(try store.rename(999, to: "x") == nil)
    #expect(try store.remove(a.id))
    #expect(try !store.remove(a.id))
    // A removed id is never handed out again.
    let c = try store.add(url: "https://x.com/3", title: "").link
    #expect(c.id > b.id)
    try? FileManager.default.removeItem(at: store.path)
}

@Test func pageTitlesBecomeDocumentNames() {
    #expect(Links.docName(fromPageTitle: "Idea loop build plan - Claude") == "Idea loop build plan")
    #expect(Links.docName(fromPageTitle: "Claude Artifact") == nil)
    #expect(Links.docName(fromPageTitle: "Sign in - Claude") == nil)
    #expect(Links.pageKey("https://claude.ai/artifact/abc/#x") == "https://claude.ai/artifact/abc")
    #expect(Links.cleanTitle("  My\n doc\t name ") == "My doc name")
}

@Test func unnamedLinksGetAReadableFallback() {
    func bare(_ url: String) -> Document { Document(id: 1, url: url, title: "", createdAt: 0) }
    #expect(Links.displayName(bare("https://claude.ai/artifact/Xk3mPq8RtYw2ZnB5cVd7Lh#x")) == "Untitled")
    #expect(Links.displayName(bare("https://example.com/my-report")) == "my-report")
    #expect(Links.displayName(bare("https://www.example.com/")) == "example.com")
    #expect(Links.host(of: "https://www.claude.ai/artifact/x") == "claude.ai")
}

/// The shelf file passes back and forth between this app and the Rust ones, so
/// what Swift writes has to be, character for character, what Rust writes.
@Test func theFileIsWrittenTheWayRustWritesIt() throws {
    let rustWrote = """
    {
      "next_id": 3,
      "links": [
        {
          "id": 1,
          "url": "https://claude.ai/artifact/abc#x",
          "title": "Studio Edit – a \\"plan\\"",
          "created_at": 1794533632
        },
        {
          "id": 2,
          "url": "https://example.com/b",
          "title": "",
          "created_at": 1794533700
        }
      ]
    }

    """
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("shelf-shape-\(ProcessInfo.processInfo.processIdentifier).json")
    try? FileManager.default.removeItem(at: path)
    try rustWrote.write(to: path, atomically: true, encoding: .utf8)
    let store = Store(path: path)

    // One change that alters nothing: the file must come back as it went in.
    #expect(try store.rename(1, to: "Studio Edit – a \"plan\"") != nil)
    #expect(try String(contentsOf: path, encoding: .utf8) == rustWrote)

    // An empty shelf is written the way Rust writes one, too.
    #expect(try store.remove(1))
    #expect(try store.remove(2))
    #expect(try String(contentsOf: path, encoding: .utf8) == "{\n  \"next_id\": 3,\n  \"links\": []\n}\n")
    try? FileManager.default.removeItem(at: path)
}

// MARK: - Connecting other apps to the shelf

/// Connecting and disconnecting must leave everything else in the app's own
/// settings file exactly as it was.
@Test func connectingKeepsTheRestOfTheSettingsFile() throws {
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("conn-\(ProcessInfo.processInfo.processIdentifier)")
        .appendingPathComponent("mcp.json")
    try? FileManager.default.removeItem(at: path.deletingLastPathComponent())
    try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    let theirs = #"{"mcpServers":{"something-else":{"command":"/bin/true"}},"theme":"dark"}"#
    try theirs.write(to: path, atomically: true, encoding: .utf8)

    try Connectors.setInJSONFile(path, on: true, command: "/bin/echo", dataPath: "/tmp/links.json")
    var now = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
    var servers = now["mcpServers"] as! [String: Any]
    #expect(servers["link-shelf"] != nil)
    #expect(servers["something-else"] != nil)
    #expect(now["theme"] as? String == "dark")
    let entry = servers["link-shelf"] as! [String: Any]
    #expect(entry["command"] as? String == "/bin/echo")
    #expect((entry["env"] as! [String: Any])["SHELF_DATA"] as? String == "/tmp/links.json")

    // The file as it was before the shelf first touched it is kept.
    #expect(FileManager.default.fileExists(atPath: path.appendingPathExtension("before-link-shelf").path))

    try Connectors.setInJSONFile(path, on: false, command: "", dataPath: "")
    now = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
    servers = now["mcpServers"] as! [String: Any]
    #expect(servers["link-shelf"] == nil)
    #expect(servers["something-else"] != nil)
    #expect(now["theme"] as? String == "dark")

    try? FileManager.default.removeItem(at: path.deletingLastPathComponent())
}

/// A document window hides the bar the site puts above the document — but only
/// on the document itself, never on a sign-in page or anywhere else.
@Test func onlyADocumentAddressHasABarWorthHiding() {
    // Judged by the address alone, and so knowable before the page is drawn.
    // Anything decided later would move the page after it is being read.
    #expect(Links.isDocumentAddress("https://claude.ai/artifact/Hn4jWs9TbQe6MzK2pRf8Uy#8f2b7965-03dd"))
    #expect(Links.isDocumentAddress("https://claude.ai/artifact/Hn4jWs9TbQe6MzK2pRf8Uy"))
    // A chat, and a page reached by following a link out of a document.
    #expect(!Links.isDocumentAddress("https://claude.ai/chat/abc"))
    #expect(!Links.isDocumentAddress("https://example.com/report"))
    #expect(!Links.isDocumentAddress(""))
}

@Test func aDocumentsChatIsFoundFromItsAddress() {
    #expect(Links.editChatAddress(for: "https://claude.ai/artifact/abc")?.absoluteString
            == "https://claude.ai/artifact/abc/chat?via=edit_with_claude")
    // Its query, its `#…` part and anything after the id belong to the page.
    #expect(Links.editChatAddress(for: "https://claude.ai/artifact/abc/?x=1#top")?.absoluteString
            == "https://claude.ai/artifact/abc/chat?via=edit_with_claude")
    #expect(Links.editChatAddress(for: "https://claude.ai/chat/abc") == nil)
    #expect(Links.editChatAddress(for: "https://claude.ai/artifact/") == nil)
    #expect(Links.editChatAddress(for: "https://example.com/artifact/abc") == nil)
}

@Test func claudesButtonsAreFoundByName() {
    #expect(ClaudeButton.comment.script(press: false).contains("name === 'Comment'"))
    #expect(ClaudeButton.doneCommenting.script(press: false).contains("name === 'Done commenting'"))
    #expect(ClaudeButton.share.script(press: false).contains("name.startsWith('Share')"))
    #expect(!ClaudeButton.share.script(press: false).contains("click()"))
    #expect(ClaudeButton.share.script(press: true).contains("click()"))
}

@Test func claudesChatPagesAreToldFromDocuments() {
    #expect(Links.isClaudeChatAddress("https://claude.ai/chat/abc?artifact=def"))
    #expect(Links.isClaudeChatAddress("https://claude.ai/cowork/abc?artifact=def"))
    #expect(Links.isClaudeChatAddress("https://claude.ai/new"))
    #expect(Links.isClaudeChatAddress("https://claude.ai/artifact/abc/chat?via=edit_with_claude"))
    #expect(!Links.isClaudeChatAddress("https://claude.ai/artifact/abc"))
    #expect(!Links.isClaudeChatAddress("https://claude.ai/"))
    #expect(!Links.isClaudeChatAddress("https://example.com/chat/abc"))
}

@Test func claudesAppPagesAreKeptOutOfDocumentWindows() {
    #expect(Links.isClaudeAppPage("https://claude.ai/"))
    #expect(Links.isClaudeAppPage("https://claude.ai/recents"))
    #expect(Links.isClaudeAppPage("https://claude.ai/projects/abc"))
    #expect(!Links.isClaudeAppPage("https://claude.ai/login"))
    #expect(!Links.isClaudeAppPage("https://claude.ai/artifact/abc"))
    #expect(!Links.isClaudeAppPage("https://example.com/"))
}

@Test func pageColoursAreRead() {
    #expect(ClaudeFooter.color("rgb(255, 255, 255)") != nil)
    #expect(ClaudeFooter.color("rgba(0, 0, 0, 0)") == nil)
    #expect(ClaudeFooter.color("transparent") == nil)
}
