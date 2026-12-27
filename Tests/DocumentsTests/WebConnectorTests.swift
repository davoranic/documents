//  WebConnectorTests.swift
//  Links Claude saved on the web, collected onto the shelf. Made-up data only.

import Foundation
import Testing
import DocumentsCore

/// A shelf in a folder of its own, so its filing and pairing files are its own.
private func freshStore(_ name: String) -> Store {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("web-\(name)-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return Store(path: folder.appendingPathComponent("links.json"))
}

@Test func collectedLinksLandWithTheirNameProjectAndType() throws {
    let store = freshStore("deliver")
    let done = WebConnector.deliver([
        .init(id: "a", url: "https://claude.ai/artifact/MadeUp1", title: "  Seed plan ", project: "Garden", type: "plans"),
        .init(id: "b", url: "https://claude.ai/artifact/MadeUp2", title: "Shed sketch"),
        .init(id: "c", url: "not a link", title: "Broken"),
    ], to: store)
    #expect(done == ["a", "b", "c"])
    let links = try store.list()
    #expect(Set(links.map(\.title)) == ["Seed plan", "Shed sketch"])
    let seed = try #require(links.first { $0.title == "Seed plan" })
    let shed = try #require(links.first { $0.title == "Shed sketch" })
    let book = Filing(beside: store).read()
    #expect(book.project(of: seed) == "Garden")
    #expect(book.kind(of: seed) == "Plans")
    #expect(book.project(of: shed) == Filing.unfiled)
}

@Test func aCollectedLinkNamesOneAlreadyThereWithoutMovingIt() throws {
    let store = freshStore("existing")
    let (first, _) = try store.add(url: "https://claude.ai/artifact/MadeUp3", title: "")
    try Filing(beside: store).file(first.url, in: "Kitchen")
    let done = WebConnector.deliver([
        .init(id: "x", url: "https://claude.ai/artifact/MadeUp3", title: "Pantry list", project: "Garden"),
    ], to: store)
    #expect(done == ["x"])
    let links = try store.list()
    #expect(links.count == 1)
    #expect(links[0].title == "Pantry list")
    #expect(Filing(beside: store).read().project(of: links[0]) == "Kitchen")
}

@Test func pairedIsNotTheSameAsClaudeBeingConnected() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(WebConnector.Status().says(now: now) == "Claude has not used it yet")
    #expect(WebConnector.Status(seenAt: 1_799_999_990).says(now: now) == "Claude last used it just now")
    #expect(WebConnector.Status(seenAt: 1_799_999_990 - 3 * 86_400).says(now: now).hasPrefix("Claude last used it "))
}

@Test func thePairingIsKeptPrivatelyBesideTheShelf() throws {
    let store = freshStore("pairing")
    #expect(WebConnector.readPairing(beside: store) == nil)
    let kept = WebConnector.Pairing(address: "https://connector.example", deviceToken: "made-up-token")
    try WebConnector.keep(kept, beside: store)
    #expect(WebConnector.readPairing(beside: store) == kept)
    let file = WebConnector.pairingFile(beside: store)
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    try WebConnector.keep(nil, beside: store)
    #expect(WebConnector.readPairing(beside: store) == nil)
}

@Test func theConnectorsAddressCanBeChangedForTests() {
    #expect(WebConnector.address(environment: [:]) == WebConnector.usualAddress)
    #expect(WebConnector.address(environment: ["DOCUMENTS_CONNECTOR": "http://localhost:8787"]).absoluteString == "http://localhost:8787")
}

// MARK: - Talking to a stand-in connector

/// Answers the Mac's requests the way the connector does, from memory.
final class StandInConnector: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var waiting: [[String: Any]] = []
    nonisolated(unsafe) static var collected: [String] = []
    nonisolated(unsafe) static var projects: [String] = []
    nonisolated(unsafe) static var tokens: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "connector.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        Self.tokens.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
        var body: [String: Any] = [:]
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        var answer: Any = [String: Any]()
        switch path {
        case "/device/pair":
            answer = ["deviceToken": "made-up-device", "code": "K7QM-4TXP", "expiresIn": 600,
                      "address": "https://connector.test/mcp"]
        case "/device/inbox":
            answer = ["links": Self.waiting]
        case "/device/inbox/collected":
            Self.collected = body["ids"] as? [String] ?? []
        case "/device/projects":
            Self.projects = body["projects"] as? [String] ?? []
        default:
            break
        }
        let data = try! JSONSerialization.data(withJSONObject: answer)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func pairingThenCollectingPutsLinksOnTheShelf() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StandInConnector.self]
    let session = URLSession(configuration: configuration)
    let store = freshStore("collect")
    try Filing(beside: store).change { $0.projects = ["Garden"] }

    let address = URL(string: "https://connector.test")!
    let (code, token) = try await WebConnector.Client(address: address, session: session).pair()
    #expect(code.code == "K7QM-4TXP")
    #expect(code.connectorAddress == "https://connector.test/mcp")
    #expect(token == "made-up-device")

    StandInConnector.waiting = [["id": "one", "url": "https://claude.ai/artifact/MadeUp9", "title": "Bed layout", "project": "Garden"]]
    let client = WebConnector.Client(address: address, deviceToken: token, session: session)
    let count = try await WebConnector.collect(with: client, into: store)
    #expect(count == 1)
    #expect(StandInConnector.collected == ["one"])
    #expect(StandInConnector.projects == ["Garden"])
    #expect(StandInConnector.tokens.last == "Bearer made-up-device")
    #expect(try store.list().map(\.title) == ["Bed layout"])
}

/// Against the real connector run on this computer (`node connector/local.mjs`),
/// with Claude's side played by this test: pair, sign in, save, collect.
/// Runs only when DOCUMENTS_CONNECTOR_E2E names its address.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DOCUMENTS_CONNECTOR_E2E"] != nil))
func theWholeWayRoundWithTheRealConnector() async throws {
    let here = URL(string: ProcessInfo.processInfo.environment["DOCUMENTS_CONNECTOR_E2E"]!)!
    let store = freshStore("e2e")
    let (code, token) = try await WebConnector.Client(address: here).pair()
    let device = try #require(token)

    let mac = WebConnector.Client(address: here, deviceToken: device)
    #expect(try await mac.status() == WebConnector.Status())

    // Claude's side: register, type the code, swap the code for a token.
    func post(_ path: String, _ body: Data, _ type: String, bearer: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: here.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        let (data, response) = try await session.data(for: request)
        return (data, response as! HTTPURLResponse)
    }
    func form(_ fields: [String: String]) -> Data {
        var parts = URLComponents()
        parts.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }
    let back = "https://claude.ai/api/mcp/auth_callback"
    let (registered, _) = try await post("register", try JSONSerialization.data(withJSONObject: ["client_name": "Claude", "redirect_uris": [back]]), "application/json")
    let clientID = try #require((try JSONSerialization.jsonObject(with: registered) as? [String: Any])?["client_id"] as? String)
    let verifier = "made-up-verifier-0123456789-0123456789-0123456789"
    let challenge = Data(SHA256Hex.digest(verifier)).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    let (_, sent) = try await post("authorize", form([
        "client_id": clientID, "redirect_uri": back, "response_type": "code", "code_challenge": challenge,
        "code_challenge_method": "S256", "state": "s", "pairing": code.code,
    ]), "application/x-www-form-urlencoded")
    #expect(sent.statusCode == 302)
    let location = try #require(sent.value(forHTTPHeaderField: "Location"))
    let grant = try #require(URLComponents(string: location)?.queryItems?.first { $0.name == "code" }?.value)
    let (issued, _) = try await post("token", form([
        "grant_type": "authorization_code", "code": grant, "client_id": clientID, "redirect_uri": back, "code_verifier": verifier,
    ]), "application/x-www-form-urlencoded")
    let access = try #require((try JSONSerialization.jsonObject(with: issued) as? [String: Any])?["access_token"] as? String)
    let signedIn = try await mac.status()
    #expect(signedIn.signedInAt != nil && signedIn.seenAt != nil)
    // Reconnecting: a new code for the same Mac, which keeps its pairing.
    let (again, newToken) = try await mac.pair()
    #expect(newToken == nil && again.code != code.code)
    let call: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": [
        "name": "save_link", "arguments": ["url": "https://claude.ai/artifact/MadeUpE2E", "title": "Compost guide", "project": "Garden"]]]
    let (said, _) = try await post("mcp", try JSONSerialization.data(withJSONObject: call), "application/json", bearer: access)
    #expect(String(decoding: said, as: UTF8.self).contains("Saved to the shelf"))

    // The Mac's side.
    let count = try await WebConnector.collect(with: .init(address: here, deviceToken: device), into: store)
    #expect(count == 1)
    let link = try #require(try store.list().first)
    #expect(link.title == "Compost guide")
    #expect(Filing(beside: store).read().project(of: link) == "Garden")
    #expect(try await WebConnector.Client(address: here, deviceToken: device).waiting().isEmpty)
    // Leave nothing behind on the connector.
    try await WebConnector.Client(address: here, deviceToken: device).forget()
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

import CryptoKit
private enum SHA256Hex {
    static func digest(_ text: String) -> [UInt8] { Array(SHA256.hash(data: Data(text.utf8))) }
}
