//  documents-mcp — an MCP server (a Claude connector) for the shelf.
//
//  Claude starts this program and talks to it over stdin and stdout, one
//  JSON-RPC message per line. It lets Claude put a document's link *and its
//  real name* on the shelf, and open a saved document in a document window.
//
//  It uses the same shelf file as the app. `SHELF_DATA` must name that file,
//  because Claude starts this from somewhere else entirely.

import Foundation
import Darwin
import DocumentsCore

let version = "0.1.0"
let latestProtocol = "2025-06-18"

let instructions = """
This is the user's personal document shelf, an app on their Mac called \
Documents: a small window that shows their saved document links as named \
icons. Whenever you create or publish a document, artifact or page for the \
user and have its link, or the user asks to save or add a link to their shelf, \
call save_link with the link and the document's real title as the user sees \
it. The shelf is kept in projects. A saved link files itself: under the project \
of the folder the chat is running in, or else by its name. Give save_link a \
project only when the user says where the document goes, or when it plainly \
belongs to one of the existing projects (list_projects) and the chat is not \
running in that project's folder. Use move_link to put a saved link in another \
project, and set_state when the user says a document is finished, superseded \
or parked. Use list_links to see what is saved, and rename_link to give an unnamed \
link its real title. Use open_document when the user asks to open or show one \
of their saved documents: it opens in the shelf's own document window on their \
Mac.
"""

func tools() -> [[String: Any]] {
    [
        [
            "name": "save_link",
            "description": "Save a document link to the user's shelf together with its real name. "
                + "If the link is already on the shelf without a name, this names it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "The full link, starting with http:// or https://"],
                    "title": ["type": "string", "description": "The document's name as the user sees it, e.g. \"Q3 budget plan\""],
                    "project": ["type": "string", "description": "Optional. The project to file it under, spelled as list_projects gives it. Leave out to let the shelf file it by the chat's folder and the document's name."],
                    "type": ["type": "string", "description": "Optional. What kind of document it is, one of: " + (Filing.usualKindOrder + [Filing.otherKind]).joined(separator: ", ") + ". Give it when you know; left out, the shelf decides by the document's name."],
                ],
                "required": ["url", "title"],
            ],
        ],
        [
            "name": "list_links",
            "description": "List every link on the user's shelf with its id, name and link. "
                + "Links with an empty title have not been named yet.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "list_projects",
            "description": "List the shelf's projects, how many documents each holds, and the project this chat's documents go in by default.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "move_link",
            "description": "Put a link that is already on the shelf in a project. A project that does not exist yet is made. "
                + "The project \"Unfiled\" takes it out of its project.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The link's id, from list_links"],
                    "project": ["type": "string", "description": "The project's name"],
                ],
                "required": ["id", "project"],
            ],
        ],
        [
            "name": "set_state",
            "description": "Say where a saved link stands: \"current\" (in use), \"parked\" (set aside to come back to) or "
                + "\"done\" (finished or superseded: it goes to the shelf's archive). Left alone, a link is current "
                + "until it has gone untouched for some weeks.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The link's id, from list_links"],
                    "state": ["type": "string", "enum": ["current", "parked", "done"]],
                ],
                "required": ["id", "state"],
            ],
        ],
        [
            "name": "open_document",
            "description": "Open a saved document in the Documents app's own document window on the user's Mac. "
                + "Give the link's id from list_links, or a full link. The Documents app must be running.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The link's id, from list_links"],
                    "url": ["type": "string", "description": "A full link to open, if not using an id"],
                ],
            ],
        ],
        [
            "name": "rename_link",
            "description": "Change the name shown for a link already on the shelf.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The link's id, from list_links"],
                    "title": ["type": "string", "description": "The new name"],
                ],
                "required": ["id", "title"],
            ],
        ],
    ]
}

/// Asks the running Documents app to show a link in a document window.
func openInApp(_ url: String) -> String? {
    let notRunning = "the Documents app is not running, so there is no window to open it in. "
        + "Ask the user to start the Documents app."
    for file in Shelf.socketPaths {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { continue }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &address.sun_path) { slot in
            file.path.withCString { text in
                strcpy(UnsafeMutableRawPointer(slot).assumingMemoryBound(to: CChar.self), text)
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let joined = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
        }
        guard joined == 0 else {
            close(fd)
            continue
        }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let line = "open\t\(url)\n"
        guard line.withCString({ write(fd, $0, strlen($0)) }) > 0 else {
            return "could not reach the Documents app"
        }
        var answer = [UInt8](repeating: 0, count: 16)
        let got = read(fd, &answer, 16)
        let said = got > 0 ? String(decoding: answer[0..<got], as: UTF8.self) : ""
        return said.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
            ? nil
            : "the Documents app refused the request"
    }
    return notRunning
}

/// The folder the chat that started this program is running in.
func chatFolder() -> String {
    if let set = ProcessInfo.processInfo.environment["CLAUDE_PROJECT_DIR"], !set.isEmpty { return set }
    return FileManager.default.currentDirectoryPath
}

/// Runs one tool. The text is what Claude is shown; `isError` says it failed.
func callTool(_ store: Store, _ name: String, _ arguments: [String: Any]) -> (text: String, isError: Bool) {
    func failed(_ error: Error) -> (String, Bool) {
        ("could not use the shelf file at \(store.path.path): \(error.localizedDescription)", true)
    }
    let id = (arguments["id"] as? NSNumber)?.uint64Value
    let givenURL = (arguments["url"] as? String)?.trimmingCharacters(in: .whitespaces)
    let givenTitle = Links.cleanTitle(arguments["title"] as? String ?? "")
    let givenProject = Links.cleanTitle(arguments["project"] as? String ?? "")
    let filing = Filing(beside: store)

    /// Files a link that has just been saved, and says where it went.
    func filed(_ document: Document, fresh: Bool) -> String {
        let place = placed(document, fresh: fresh)
        // The type Claude named, if it is one the shelf has.
        let wanted = Links.cleanTitle(arguments["type"] as? String ?? "")
        var book = filing.read()
        if let type = book.kindNames.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) {
            _ = try? filing.change { $0.kind[Links.pageKey(document.url)] = type }
            book = filing.read()
        }
        var named = document
        if named.title.isEmpty { named.title = givenTitle }
        tieRepo()
        return place + " Type: \(book.kind(of: named))."
    }

    /// A project that has no repo yet is tied to the repo this chat runs in,
    /// when that is the project the chat's documents go in, so its skills and
    /// Markdown files show on its page without anyone setting it up.
    func tieRepo() {
        let book = filing.read()
        guard let project = book.project(forChatFolder: chatFolder()),
              book.names.contains(project), (book.repos[project] ?? "").isEmpty,
              let repo = Filing.Book.repoFolder(ofChatFolder: chatFolder()) else { return }
        try? filing.change { $0.repos[project] = repo }
    }

    func placed(_ document: Document, fresh: Bool) -> String {
        var book = filing.read()
        let key = Links.pageKey(document.url)
        // Named by Claude: that is where it goes. Otherwise a link that is new,
        // or was never put anywhere, goes with the chat's folder.
        let wanted = !givenProject.isEmpty ? givenProject
            : (fresh || book.filed[key] == nil) ? book.project(forChatFolder: chatFolder()) : nil
        if let wanted, let landed = try? filing.file(document.url, in: wanted) {
            return " Filed under \"\(landed)\"."
        }
        book = filing.read()
        var named = document
        if named.title.isEmpty { named.title = givenTitle }
        return " Filed under \"\(book.project(of: named))\"."
    }

    switch name {
    case "save_link":
        guard let url = givenURL, Links.valid(url) else {
            return ("url must be a web link starting with http:// or https://", true)
        }
        do {
            let (document, existing) = try store.add(url: url, title: givenTitle)
            if !existing {
                return ("Saved to the shelf as \"\(givenTitle)\"." + filed(document, fresh: true), false)
            }
            if document.title.isEmpty && !givenTitle.isEmpty {
                _ = try store.rename(document.id, to: givenTitle)
                return ("That link was already on the shelf without a name; it is now \"\(givenTitle)\"."
                        + filed(document, fresh: false), false)
            }
            return ("That link is already on the shelf as \"\(document.title)\"." + filed(document, fresh: false), false)
        } catch {
            return failed(error)
        }

    case "list_links":
        do {
            let documents = try store.list()
            if documents.isEmpty { return ("The shelf is empty.", false) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            return (String(decoding: try encoder.encode(documents), as: UTF8.self), false)
        } catch {
            return failed(error)
        }

    case "list_projects":
        do {
            let book = filing.read()
            var counts: [String: Int] = [:]
            for document in try store.list() { counts[book.project(of: document), default: 0] += 1 }
            var lines = book.names.map { "\($0) — \(counts[$0] ?? 0)" }
            if let loose = counts[Filing.unfiled] { lines.append("\(Filing.unfiled) — \(loose)") }
            let here = book.project(forChatFolder: chatFolder())
            lines.append(here.map { "Documents saved from this chat go under \"\($0)\" unless a project is given." }
                ?? "This chat's folder is not a project's, so documents saved from it are filed by name unless a project is given.")
            return (lines.joined(separator: "\n"), false)
        } catch {
            return failed(error)
        }

    case "set_state":
        guard let id else { return ("id must be a whole number", true) }
        guard let wanted = Filing.State(rawValue: arguments["state"] as? String ?? "") else {
            return ("state must be current, parked or done", true)
        }
        do {
            guard let found = try store.get(id) else { return ("there is no link with id \(id)", true) }
            try filing.change { $0.status[Links.pageKey(found.url)] = wanted }
            return ("\"\(Links.displayName(found))\" is now \(wanted.rawValue).", false)
        } catch {
            return failed(error)
        }

    case "move_link":
        guard let id else { return ("id must be a whole number", true) }
        if givenProject.isEmpty { return ("project must not be empty", true) }
        do {
            guard let found = try store.get(id) else { return ("there is no link with id \(id)", true) }
            let landed = try filing.file(found.url, in: givenProject)
            return ("\"\(Links.displayName(found))\" is now under \"\(landed)\".", false)
        } catch {
            return failed(error)
        }

    case "open_document":
        let url: String
        if let id {
            do {
                guard let found = try store.get(id) else { return ("there is no link with id \(id)", true) }
                url = found.url
            } catch {
                return failed(error)
            }
        } else if let givenURL, Links.valid(givenURL) {
            url = givenURL
        } else if givenURL != nil {
            return ("url must be a web link starting with http:// or https://", true)
        } else {
            return ("give either id or url", true)
        }
        if let problem = openInApp(url) { return (problem, true) }
        return ("Opened \(url) in the Documents app.", false)

    case "rename_link":
        guard let id else { return ("id must be a whole number", true) }
        if givenTitle.isEmpty { return ("title must not be empty", true) }
        do {
            guard try store.rename(id, to: givenTitle) != nil else {
                return ("there is no link with id \(id)", true)
            }
            return ("Link \(id) is now \"\(givenTitle)\".", false)
        } catch {
            return failed(error)
        }

    default:
        return ("unknown tool `\(name)`", true)
    }
}

/// Answers one JSON-RPC message. Notifications (no id) get no answer.
func handle(_ store: Store, _ message: [String: Any]) -> [String: Any]? {
    guard let id = message["id"] else { return nil }
    let method = message["method"] as? String ?? ""
    let params = message["params"] as? [String: Any] ?? [:]

    let result: [String: Any]
    switch method {
    case "initialize":
        // Speak the client's protocol version when it names one.
        result = [
            "protocolVersion": params["protocolVersion"] as? String ?? latestProtocol,
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": "link-shelf", "version": version],
            "instructions": instructions,
        ]
    case "ping":
        result = [:]
    case "tools/list":
        result = ["tools": tools()]
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let said = callTool(store, name, params["arguments"] as? [String: Any] ?? [:])
        result = [
            "content": [["type": "text", "text": said.text]],
            "isError": said.isError,
        ]
    default:
        return [
            "jsonrpc": "2.0", "id": id,
            "error": ["code": -32601, "message": "method not found: \(method)"],
        ]
    }
    return ["jsonrpc": "2.0", "id": id, "result": result]
}

func write(_ reply: [String: Any]) -> Bool {
    guard let bytes = try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]) else {
        return true
    }
    var line = bytes
    line.append(0x0A)
    do {
        try FileHandle.standardOutput.write(contentsOf: line)
        return true
    } catch {
        // Claude has gone; there is nothing left to answer.
        return false
    }
}

let store = Store(path: Store.defaultPath())
while let line = readLine(strippingNewline: true) {
    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    let reply: [String: Any]?
    if let bytes = line.data(using: .utf8),
       let message = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
        reply = handle(store, message)
    } else {
        reply = ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]]
    }
    if let reply, !write(reply) { break }
}
