//  OfflineCopiesTests.swift
//  The offline copy of each opened document: where it is kept, who can read
//  it, when it is saved again, and when it is let go. Made-up addresses only.

import Foundation
import Testing
import DocumentsCore

private func tempCopies(_ name: String) -> OfflineCopies {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("offline-copies-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.removeItem(at: folder)
    return OfflineCopies(folder: folder)
}

private func permissions(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private let docA = "https://claude.ai/artifact/AAAAAAAAAAAAAAAAAAAAAA"
private let docB = "https://claude.ai/artifact/BBBBBBBBBBBBBBBBBBBBBB"
private let docC = "https://claude.ai/artifact/CCCCCCCCCCCCCCCCCCCCCC"

@Test func aSavedCopyComesBackWithItsVersion() throws {
    let copies = tempCopies("save")
    #expect(copies.copy(of: docA) == nil)
    let when = Date(timeIntervalSince1970: 1_800_000_000)
    try copies.save(Data("archive".utf8), of: docA, version: "1800000000-abcd", now: when)
    let copy = try #require(copies.copy(of: docA))
    #expect(copy.version == "1800000000-abcd")
    #expect(copy.saved == when)
    #expect(copy.bytes == 7)
    #expect(!copy.wholePage)
    #expect(copies.archive(of: docA) == Data("archive".utf8))
    // The same document, however its address is written.
    #expect(copies.copy(of: docA + "/#part") != nil)
    #expect(copies.copy(of: docB) == nil)
}

@Test func copiesAreForTheOwnerAloneAndNamedByDigest() throws {
    let copies = tempCopies("private")
    try copies.save(Data("archive".utf8), of: docA, version: "v1")
    #expect(permissions(copies.folder) == 0o700)
    let place = copies.folder.appendingPathComponent(OfflineCopies.key(docA))
    #expect(permissions(place) == 0o700)
    #expect(permissions(place.appendingPathComponent("copy.webarchive")) == 0o600)
    #expect(permissions(place.appendingPathComponent("copy.json")) == 0o600)
    // No address or title shows in a file name.
    #expect(OfflineCopies.key(docA).count == 32)
    #expect(!OfflineCopies.key(docA).contains("AAAA"))
    let values = try copies.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
}

@Test func onlyAChangedVersionIsSavedAgain() throws {
    let copies = tempCopies("current")
    try copies.save(Data("one".utf8), of: docA, version: "v1")
    #expect(copies.isCurrent(docA, version: "v1"))
    #expect(!copies.isCurrent(docA, version: "v2"))
    #expect(!copies.isCurrent(docA, version: nil))
    #expect(!copies.isCurrent(docB, version: "v1"))
    try copies.save(Data("two".utf8), of: docA, version: "v2")
    #expect(copies.archive(of: docA) == Data("two".utf8))
    #expect(copies.isCurrent(docA, version: "v2"))
    // A copy whose version was not known is saved again every time.
    try copies.save(Data("three".utf8), of: docB, version: nil)
    #expect(!copies.isCurrent(docB, version: nil))
}

@Test func tooLargeOrEmptyCopiesAreRefused() throws {
    let copies = tempCopies("limits")
    #expect(throws: OfflineCopies.Problem.empty) { try copies.save(Data(), of: docA, version: "v1") }
    let big = Data(count: OfflineCopies.largestCopy + 1)
    #expect(throws: OfflineCopies.Problem.tooLarge(big.count)) { try copies.save(big, of: docA, version: "v1") }
    #expect(copies.copy(of: docA) == nil)
}

@Test func theCopiesOpenedLongestAgoGoFirst() throws {
    let copies = tempCopies("trim")
    let kilobyte = Data(count: 1024)
    try copies.save(kilobyte, of: docA, version: "v", now: Date(timeIntervalSince1970: 100))
    try copies.save(kilobyte, of: docB, version: "v", now: Date(timeIntervalSince1970: 200))
    try copies.save(kilobyte, of: docC, version: "v", now: Date(timeIntervalSince1970: 300))
    // A was opened again lately, so B is now the one opened longest ago.
    copies.touch(docA, now: Date(timeIntervalSince1970: 400))
    copies.trim(limit: 2048)
    #expect(copies.copy(of: docA) != nil)
    #expect(copies.copy(of: docB) == nil)
    #expect(copies.copy(of: docC) != nil)
    #expect(copies.totalBytes() == 2048)
}

@Test func aCopyGoesWhenItsLinkLeavesTheShelf() throws {
    let copies = tempCopies("keep")
    try copies.save(Data("a".utf8), of: docA, version: "v")
    try copies.save(Data("b".utf8), of: docB, version: "v")
    copies.keepOnly([docB + "/"])
    #expect(copies.copy(of: docA) == nil)
    #expect(copies.copy(of: docB) != nil)
    copies.remove(docB)
    #expect(copies.copy(of: docB) == nil)
    try copies.save(Data("c".utf8), of: docC, version: "v")
    copies.removeAll()
    #expect(!FileManager.default.fileExists(atPath: copies.folder.path))
}

@Test func canvasPicturesAreKeptWithTheCopy() throws {
    let copies = tempCopies("drawings")
    try copies.save(Data("a".utf8), of: docA, version: "v", drawings: [nil, "data:image/png;base64,AAAA"])
    #expect(copies.drawings(of: docA) == [nil, "data:image/png;base64,AAAA"])
    // Saved again with none, the old pictures go.
    try copies.save(Data("a".utf8), of: docA, version: "w")
    #expect(copies.drawings(of: docA).isEmpty)
}

@Test func copiesLiveInTheLibraryNeverBesideTheShelfFile() {
    let library = URL(fileURLWithPath: "/tmp/library")
    let real = OfflineCopies(for: Store(path: URL(fileURLWithPath: "/tmp/project/links.json")), library: library)
    let test = OfflineCopies(for: Store(path: URL(fileURLWithPath: "/tmp/scratch/links.json")), library: library)
    #expect(real.folder.path.hasPrefix("/tmp/library/Offline copies/shelf-"))
    #expect(!real.folder.path.contains("project"))
    // A test shelf has copies of its own.
    #expect(real.folder != test.folder)
    #expect(real.folder == OfflineCopies(for: Store(path: URL(fileURLWithPath: "/tmp/project/./links.json")),
                                         library: library).folder)
}

// MARK: - Claude's page

@Test func theDocumentFrameAndItsVersionAreRecognised() {
    let frame = "https://0000aaaa-0000-0000-0000-000000000000.frame.claudeusercontent.com/_f/1800000000-abcd/?__frame_t=x"
    #expect(DocumentArchive.isDocumentFrame(frame))
    #expect(DocumentArchive.version(fromFrame: frame) == "1800000000-abcd")
    #expect(!DocumentArchive.isDocumentFrame("https://claude.ai/artifact/AAAA"))
    #expect(!DocumentArchive.isDocumentFrame("https://evil.example/_f/v1/?x=.frame.claudeusercontent.com"))
    #expect(!DocumentArchive.isDocumentFrame("https://x-top.frame.claudeusercontent.com/_warmup"))
    #expect(DocumentArchive.version(fromFrame: "https://x.frame.claudeusercontent.com/_f/") == nil)
}

private func resource(_ url: String, _ body: String) -> [String: Any] {
    ["WebResourceURL": url, "WebResourceData": Data(body.utf8), "WebResourceMIMEType": "text/html"]
}

@Test func theDocumentIsTakenOutOfTheWholePage() throws {
    let frameAddress = "https://0000aaaa.frame.claudeusercontent.com/_f/v7/?__frame_t=secret"
    let document: [String: Any] = [
        "WebMainResource": resource(frameAddress, "<h1>Made-up plan</h1>"),
        "WebSubresources": [resource("https://0000aaaa.frame.claudeusercontent.com/_f/v7/font.ttf", "font"),
                            ["WebResourceURL": "https://0000aaaa.frame.claudeusercontent.com/_f/v7/app.js",
                             "WebResourceData": Data("code".utf8), "WebResourceMIMEType": "text/javascript"]],
    ]
    let warmup: [String: Any] = ["WebMainResource": resource("https://x-top.frame.claudeusercontent.com/_warmup", "")]
    let page: [String: Any] = [
        "WebMainResource": resource("https://claude.ai/artifact/AAAA", "<div>shell</div>"),
        "WebSubframeArchives": [warmup, ["WebMainResource": resource("https://claude.ai/inner", "x"),
                                         "WebSubframeArchives": [document]]],
    ]
    let whole = try PropertyListSerialization.data(fromPropertyList: page, format: .binary, options: 0)
    let taken = try #require(DocumentArchive.documentFrame(in: whole))
    // The short-lived pass in the address is not kept.
    #expect(taken.address == "https://0000aaaa.frame.claudeusercontent.com/_f/v7/")
    let back = try #require(PropertyListSerialization.propertyList(from: taken.archive, format: nil) as? [String: Any])
    let main = try #require(back["WebMainResource"] as? [String: Any])
    #expect(main["WebResourceURL"] as? String == "https://0000aaaa.frame.claudeusercontent.com/_f/v7/")
    #expect(main["WebResourceData"] as? Data == Data("<h1>Made-up plan</h1>".utf8))
    // Scripts never run in a copy, so they are not kept.
    let kept = (back["WebSubresources"] as? [[String: Any]])?.compactMap { $0["WebResourceURL"] as? String }
    #expect(kept == ["https://0000aaaa.frame.claudeusercontent.com/_f/v7/font.ttf"])
    #expect(!String(decoding: taken.archive, as: UTF8.self).contains("secret"))

    let noFrame = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": resource("https://a", "b")],
                                                     format: .binary, options: 0)
    #expect(DocumentArchive.documentFrame(in: noFrame) == nil)
    #expect(DocumentArchive.documentFrame(in: Data("not an archive".utf8)) == nil)
}
