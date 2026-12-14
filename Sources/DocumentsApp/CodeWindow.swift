//  CodeWindow.swift
//  A sign-in code in a small window kept above every other, so it stays in
//  sight while it is typed into GitHub or Claude in the web browser.

import AppKit
import SwiftUI

@MainActor
final class CodeWindow: NSObject, NSWindowDelegate {
    private static var shown: CodeWindow?

    struct Content {
        var title: String
        var code: String
        /// The steps, in order.
        var steps: [String]
        /// Something else to copy, such as the connector's address.
        var extra: (label: String, value: String)?
        var expires: Date?
        /// The page to type the code into, when there is one to open.
        var page: URL?
        var pageTitle = "Open Page"
        /// Called when the window is closed by hand or with its button.
        var closed: () -> Void
        var closeTitle = "Cancel"
    }

    private let panel: NSPanel
    private let closed: () -> Void
    private var closing = false

    static func show(_ content: Content) {
        shown?.dismiss(silently: true)
        shown = CodeWindow(content)
    }

    /// Takes the window away without calling back, once the code is used.
    static func close() {
        shown?.dismiss(silently: true)
        shown = nil
    }

    private init(_ content: Content) {
        closed = content.closed
        panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 360, height: 300),
                        styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = content.title
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        let view = CodeView(content: content) { [weak self] in self?.dismiss(silently: false) }
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        // Top right of the screen, clear of the browser's own sign-in page.
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - 24))
        }
        panel.orderFrontRegardless()
    }

    private func dismiss(silently: Bool) {
        guard !closing else { return }
        closing = true
        panel.close()
        if Self.shown === self { Self.shown = nil }
        if !silently { closed() }
    }

    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        if Self.shown === self { Self.shown = nil }
        closed()
    }
}

struct CodeView: View {
    let content: CodeWindow.Content
    let close: () -> Void
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(content.title)
                .font(.headline)
            HStack(spacing: 10) {
                Text(content.code)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                copyButton(content.code)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            if let expires = content.expires {
                Text("Good for \(expires, style: .relative)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout)
            if let extra = content.extra {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(extra.label).font(.caption).foregroundStyle(.secondary)
                        Text(extra.value).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1)
                    }
                    Spacer()
                    copyButton(extra.value)
                }
            }
            HStack {
                Spacer()
                Button(content.closeTitle, action: close)
                if let page = content.page {
                    Button(content.pageTitle) { NSWorkspace.shared.open(page) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .padding(.top, 8)
        .frame(width: 360)
    }

    private func copyButton(_ value: String) -> some View {
        Button(copied == value ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = value
        }
        .controlSize(.small)
    }
}
