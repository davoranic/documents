//  Connectors.swift
//  Connecting the shelf to Claude and the other apps that can use it.
//
//  A connector here means registering the `documents-mcp` program with an app
//  that speaks MCP, so that app's assistant can save named links to the shelf
//  and open documents in it. Most apps keep these in a JSON file under an
//  `mcpServers` key; Claude Code is managed through its own command-line tool.

import Foundation
import DocumentsCore

enum Connectors {
    /// A test copy (its own bundle id, its own shelf) connects under a name of
    /// its own, so switching it on never takes over the real app's entry in
    /// Claude, Windsurf or Cursor.
    static let serverName = Bundle.main.bundleIdentifier == "com.davoranic.documents.test"
        ? "link-shelf-test" : "link-shelf"

    private enum Kind {
        /// Managed with the `claude mcp` command; status read from `~/.claude.json`.
        case claudeCode
        /// A JSON settings file with an `mcpServers` object.
        case jsonFile(URL)
    }

    private struct Target {
        let id: String
        let name: String
        /// What the user has to do for a change to take effect.
        let note: String
        let kind: Kind
    }

    /// One app the shelf can connect to, and where it stands.
    struct State: Identifiable, Equatable {
        let id: String
        let name: String
        let note: String
        let installed: Bool
        let connected: Bool
    }

    private static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    private static func targets() -> [Target] {
        [
            Target(id: "claude-code", name: "Claude Code", note: "Applies to new sessions", kind: .claudeCode),
            Target(
                id: "claude-desktop",
                name: "Claude desktop app",
                // Claude rewrites its settings file while running, which drops the
                // entry unless it is restarted soon after.
                note: "Quit and reopen Claude now to keep it",
                kind: .jsonFile(home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"))
            ),
            Target(
                id: "windsurf",
                name: "Windsurf",
                note: "Restart Windsurf to apply",
                kind: .jsonFile(home.appendingPathComponent(".codeium/windsurf/mcp_config.json"))
            ),
            Target(
                id: "cursor",
                name: "Cursor",
                note: "Restart Cursor to apply",
                kind: .jsonFile(home.appendingPathComponent(".cursor/mcp.json"))
            ),
        ]
    }

    private static func claudeCLI() -> URL? {
        [
            home.appendingPathComponent(".local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ].first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The connector program sits next to this app's own program.
    static func connectorProgram() throws -> URL {
        let beside = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("documents-mcp")
        if let beside, FileManager.default.isExecutableFile(atPath: beside.path) { return beside }
        // Running from the build folder rather than the app bundle.
        let built = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("documents-mcp")
        if FileManager.default.isExecutableFile(atPath: built.path) { return built }
        throw Problem("the connector program (documents-mcp) is missing; rebuild the app")
    }

    struct Problem: LocalizedError {
        let what: String
        init(_ what: String) { self.what = what }
        var errorDescription: String? { what }
    }

    // MARK: - Reading where things stand

    private static func readJSON(_ path: URL) throws -> [String: Any]? {
        guard let bytes = FileManager.default.contents(atPath: path.path) else { return nil }
        if String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        guard let root = try? JSONSerialization.jsonObject(with: bytes) else {
            throw Problem("\(path.path) is not valid JSON, so it was left alone")
        }
        guard let object = root as? [String: Any] else {
            throw Problem("\(path.path) has an unexpected layout, so it was left alone")
        }
        return object
    }

    private static func hasEntry(_ config: [String: Any]?) -> Bool {
        let servers = config?["mcpServers"] as? [String: Any]
        return servers?[serverName] is [String: Any]
    }

    private static func installed(_ kind: Kind) -> Bool {
        switch kind {
        case .claudeCode:
            return claudeCLI() != nil
        case .jsonFile(let path):
            var isDirectory: ObjCBool = false
            let there = FileManager.default.fileExists(
                atPath: path.deletingLastPathComponent().path, isDirectory: &isDirectory)
            return there && isDirectory.boolValue
        }
    }

    private static func connected(_ kind: Kind) -> Bool {
        let path: URL
        switch kind {
        case .claudeCode: path = home.appendingPathComponent(".claude.json")
        case .jsonFile(let file): path = file
        }
        return hasEntry((try? readJSON(path)) ?? nil)
    }

    /// Every app the shelf knows how to connect to, with its current state.
    static func list() -> [State] {
        targets().map {
            State(id: $0.id, name: $0.name, note: $0.note,
                  installed: installed($0.kind), connected: connected($0.kind))
        }
    }

    // MARK: - Connecting and disconnecting

    /// Adds or removes the shelf's entry in a JSON settings file, leaving the
    /// rest of the file as it is.
    static func setInJSONFile(_ path: URL, on: Bool, command: String, dataPath: String) throws {
        let existing = try readJSON(path)
        if !on && !hasEntry(existing) { return }
        var root = existing ?? [:]
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        if on {
            servers[serverName] = [
                "command": command,
                "args": [String](),
                "env": ["SHELF_DATA": dataPath],
            ]
        } else {
            servers.removeValue(forKey: serverName)
        }
        root["mcpServers"] = servers

        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Keep one copy of the file as it was before the shelf first touched it.
        let backup = path.appendingPathExtension("before-link-shelf")
        if FileManager.default.fileExists(atPath: path.path),
           !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: path, to: backup)
        }

        let text = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Write to a temporary file first so a failure cannot leave half a file.
        let tmp = path.appendingPathExtension("link-shelf-tmp")
        try (String(decoding: text, as: UTF8.self) + "\n").write(to: tmp, atomically: false, encoding: .utf8)
        // The file may hold other connectors' secrets: the new copy is never
        // more open than the one it replaces, and private if there was none.
        let was = (try? FileManager.default.attributesOfItem(atPath: path.path))?[.posixPermissions] as? NSNumber
        let wanted = (was?.intValue ?? 0o600) & 0o700 | 0o600
        try? FileManager.default.setAttributes([.posixPermissions: wanted], ofItemAtPath: tmp.path)
        guard Darwin.rename(tmp.path, path.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw Problem("could not update \(path.path)")
        }
    }

    private static func setInClaudeCode(on: Bool, command: String, dataPath: String) throws {
        guard let cli = claudeCLI() else { throw Problem("Claude Code is not installed") }
        func run(_ arguments: [String]) throws -> (ok: Bool, errors: String) {
            let task = Process()
            task.executableURL = cli
            task.arguments = arguments
            task.currentDirectoryURL = home
            let errors = Pipe()
            task.standardOutput = Pipe()
            task.standardError = errors
            do { try task.run() } catch { throw Problem("could not run Claude Code: \(error.localizedDescription)") }
            let said = errors.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return (task.terminationStatus == 0,
                    String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Remove any old entry first, so connecting twice is harmless.
        let removed = try run(["mcp", "remove", "--scope", "user", serverName])
        if !on {
            if removed.ok || !connected(.claudeCode) { return }
            throw Problem(removed.errors.isEmpty ? "Claude Code would not remove it" : removed.errors)
        }
        let added = try run(["mcp", "add", "--scope", "user", serverName, "-e", "SHELF_DATA=\(dataPath)", "--", command])
        if !added.ok {
            throw Problem(added.errors.isEmpty ? "Claude Code would not add it" : added.errors)
        }
    }

    /// Connects or disconnects one app. `dataPath` is the shelf file's full path.
    static func set(_ id: String, on: Bool, dataPath: String) throws {
        guard let target = targets().first(where: { $0.id == id }) else {
            throw Problem("unknown connector")
        }
        if on && !installed(target.kind) {
            throw Problem("\(target.name) does not seem to be installed")
        }
        let command = on ? try connectorProgram().path : ""
        switch target.kind {
        case .claudeCode: try setInClaudeCode(on: on, command: command, dataPath: dataPath)
        case .jsonFile(let path): try setInJSONFile(path, on: on, command: command, dataPath: dataPath)
        }
    }
}
