//  GitHubReposTests.swift
//  A made-up repo on a stand-in GitHub: its skills and Markdown files, one
//  file read, a file that has not changed, and signing in.

import Foundation
import Testing
@testable import DocumentsCore

/// Answers as GitHub would for one made-up repo, `garden-co/beds`.
final class StandInGitHub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var tokens: [String?] = []
    nonisolated(unsafe) static var checks = 0
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let path = url.path + (url.query.map { "?" + $0 } ?? "")
        Self.lock.withLock {
            Self.asked.append(path)
            Self.tokens.append(request.value(forHTTPHeaderField: "Authorization"))
        }
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = Data()
        func json(_ object: Any) { body = try! JSONSerialization.data(withJSONObject: object) }
        switch url.path {
        case "/repos/garden-co/beds":
            json(["default_branch": "main"])
        case "/repos/garden-co/beds/git/trees/main":
            json(["truncated": false, "tree": [
                ["path": "README.md", "type": "blob", "size": 40],
                ["path": "CHANGELOG.md", "type": "blob", "size": 40],
                ["path": "CLAUDE.md", "type": "blob", "size": 40],
                ["path": "docs", "type": "tree"],
                ["path": "docs/watering.md", "type": "blob", "size": 40],
                ["path": "docs/node_modules/x.md", "type": "blob", "size": 40],
                ["path": "docs/huge.md", "type": "blob", "size": 5_000_000],
                ["path": ".claude/skills/pruning/SKILL.md", "type": "blob", "size": 80],
                ["path": "skills/seeding/SKILL.md", "type": "blob", "size": 80],
                ["path": "src/notes.md", "type": "blob", "size": 40],
            ]])
        case "/repos/garden-co/beds/contents/.claude/skills/pruning/SKILL.md":
            body = Data("---\nname: pruning\ndescription: Cut back in spring\n---\n# Pruning\n".utf8)
        case "/repos/garden-co/beds/contents/skills/seeding/SKILL.md":
            body = Data("---\nname: seeding\ndescription: Sow in rows\n---\n".utf8)
        case "/repos/garden-co/beds/contents/README.md":
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" {
                status = 304
            } else {
                headers["ETag"] = "\"v1\""
                body = Data("# Beds\n\nA made-up garden.\n".utf8)
            }
        case "/repos/garden-co/hidden":
            status = 404
        case "/login/device/code":
            json(["device_code": "made-up-device", "user_code": "ABCD-1234",
                  "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 5])
        case "/login/oauth/access_token":
            let n = Self.lock.withLock { Self.checks += 1; return Self.checks }
            json(n == 1 ? ["error": "authorization_pending"] : ["access_token": "made-up-token", "token_type": "bearer"])
        default:
            status = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func standInSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StandInGitHub.self]
    return URLSession(configuration: configuration)
}

@Suite(.serialized) struct GitHubReposTests {
    @Test func aRepoIsNamedHoweverItIsPasted() {
        #expect(GitHubRepos.repoName(from: "https://github.com/garden-co/beds") == "garden-co/beds")
        #expect(GitHubRepos.repoName(from: " github.com/garden-co/beds/tree/main/docs ") == "garden-co/beds")
        #expect(GitHubRepos.repoName(from: "git@github.com:garden-co/beds.git") == "garden-co/beds")
        #expect(GitHubRepos.repoName(from: "garden-co/beds") == "garden-co/beds")
        #expect(GitHubRepos.repoName(from: "beds") == nil)
        #expect(GitHubRepos.repoName(from: "garden co/beds") == nil)
        #expect(GitHubRepos.repoName(from: "garden-co/..") == nil)
    }

    @Test func aRepoOnGitHubGivesTheSameSkillsAndFilesAsAFolder() async throws {
        let client = GitHubRepos.Client(token: nil, session: standInSession())
        let found = try await client.scan("garden-co/beds")
        #expect(found.skills.map(\.name) == ["pruning", "seeding"])
        #expect(found.skills.first?.summary == "Cut back in spring")
        #expect(found.files.map(\.path) == ["README.md", "CLAUDE.md", "CHANGELOG.md", "docs/watering.md"])
        #expect(found.files.allSatisfy { $0.github == "garden-co/beds" })
        #expect(found.files.first?.url.absoluteString == "https://github.com/garden-co/beds/blob/main/README.md")
        #expect(!found.cutOff)
    }

    @Test func aFileIsReadAndNotFetchedAgainWhenUnchanged() async throws {
        let client = GitHubRepos.Client(token: "made-up-token", session: standInSession())
        let first = try await client.read("garden-co/beds", "README.md")
        let again = try await client.read("garden-co/beds", "README.md")
        #expect(first.hasPrefix("# Beds"))
        #expect(again == first)
        #expect(StandInGitHub.tokens.last == "Bearer made-up-token")
    }

    @Test func aMissingOrPrivateRepoSaysSo() async {
        let client = GitHubRepos.Client(token: nil, session: standInSession())
        await #expect(throws: GitHubRepos.Problem.notFound) { try await client.scan("garden-co/hidden") }
    }

    @Test func signingInWaitsForTheCodeToBeApproved() async throws {
        StandInGitHub.lock.withLock { StandInGitHub.checks = 0 }
        let signIn = GitHubRepos.SignIn(clientID: "made-up-client", session: standInSession())
        let code = try await signIn.start()
        #expect(code.user_code == "ABCD-1234")
        #expect(try await signIn.check(code) == .notYet)
        #expect(try await signIn.check(code) == .signedIn("made-up-token"))
    }

    @Test func pickingLeavesOutLargeFilesAndOtherFolders() {
        let picked = RepoFiles.pick([
            (path: "README.md", size: 10), (path: "docs/a.md", size: 10), (path: "docs/.hidden/b.md", size: 10),
            (path: "docs/build/c.md", size: 10), (path: "big.md", size: RepoFiles.largest + 1),
            (path: "skills/.x/SKILL.md", size: 10), (path: "notes.txt", size: 10),
        ])
        #expect(picked.skills.isEmpty)
        #expect(picked.files == ["README.md", "docs/a.md"])
    }
}
