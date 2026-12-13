//  Socket.swift
//  How the Claude connector reaches the running app.
//
//  The connector program (`documents-mcp`) is started by Claude, not by this
//  app, so when Claude is asked to open a saved document it has to hand the
//  link to whichever Documents app is running. It does that over a local
//  socket, one line per request:
//
//      open<TAB>https://…      show this document in a window
//
//  and gets back `ok` or `no`.

import Foundation
import Darwin
import DocumentsCore

@MainActor
final class ShelfSocket {
    private var listener: Int32 = -1
    private var path: URL?
    private let opened: (String) -> Void

    init(opened: @escaping (String) -> Void) {
        self.opened = opened
    }

    /// Listens on the first socket name that is free. The Rust Documents app
    /// uses the first name, so if it is running this app takes the second and
    /// the connector finds it there.
    func start() {
        for candidate in Shelf.socketPaths where bind(to: candidate) {
            path = candidate
            accept()
            return
        }
        NSLog("Documents: no socket is free, so Claude cannot open documents here")
    }

    /// A socket's address for a file, or nil when the file's path is too
    /// long to fit in one. Every use of an address goes through here, so the
    /// path is never copied without its length being checked.
    private static func address(of file: URL) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let name = Array(file.path.utf8)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard name.count < room else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { slot in
            slot.copyBytes(from: name)
            slot[name.count] = 0
        }
        return address
    }

    private func bind(to file: URL) -> Bool {
        guard var address = Self.address(of: file) else { return false }
        // A socket file left behind by a crash is only ours to clear if nothing
        // is listening on it.
        if FileManager.default.fileExists(atPath: file.path), !somebodyIsListening(on: file) {
            try? FileManager.default.removeItem(at: file)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) }
        }
        // Only this account may reach the socket.
        if bound == 0 { chmod(file.path, 0o600) }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            close(fd)
            return false
        }
        listener = fd
        return true
    }

    private func somebodyIsListening(on file: URL) -> Bool {
        guard var address = Self.address(of: file) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
        } == 0
    }

    /// Waits for callers on a thread of its own, and answers each one.
    private func accept() {
        let fd = listener
        let handle = opened
        Thread.detachNewThread {
            while true {
                let caller = Darwin.accept(fd, nil, nil)
                if caller < 0 {
                    if errno == EINTR { continue }
                    return
                }
                // A caller that connects and says nothing is dropped after two
                // seconds, so it cannot hold up everyone behind it.
                var patience = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(caller, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(caller, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
                var line = Data()
                var byte: UInt8 = 0
                while read(caller, &byte, 1) == 1, byte != UInt8(ascii: "\n") {
                    line.append(byte)
                    if line.count > 4096 { break }
                }
                let text = String(decoding: line, as: UTF8.self)
                let parts = text.split(separator: "\t", maxSplits: 1).map(String.init)
                var answer = "no\n"
                if parts.count == 2, parts[0] == "open", Links.valid(parts[1].trimmingCharacters(in: .whitespaces)) {
                    let url = parts[1].trimmingCharacters(in: .whitespaces)
                    answer = "ok\n"
                    DispatchQueue.main.async { handle(url) }
                }
                _ = answer.withCString { write(caller, $0, strlen($0)) }
                close(caller)
            }
        }
    }

    func stop() {
        if listener >= 0 { close(listener) }
        listener = -1
        if let path { try? FileManager.default.removeItem(at: path) }
        path = nil
    }
}
