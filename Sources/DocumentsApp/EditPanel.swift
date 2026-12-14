//  EditPanel.swift
//  Editing a Claude document without leaving its window.
//
//  A Claude document's window has a slim bar along its foot: Edit, Comment,
//  Share, Copy link, and when the document was last touched. Edit opens
//  Claude's chat for the document in a panel on the right of the same window,
//  with the document still in view on the left.
//
//  Claude's own "Chat with Claude" button cannot be used for this: pressing it
//  replaces the whole page with a full Claude page, sidebar and all. So the
//  window makes the split itself, with a second web view that loads the
//  address that button goes to.
//
//  Comment and Share are Claude's own buttons. They sit in the bar at the top
//  of Claude's page, which the window keeps out of sight, so the bar here
//  presses them on the reader's behalf.

import AppKit
import SwiftUI
import WebKit
import DocumentsCore

// MARK: - Sizes

enum EditLayout {
    /// Height of the bar along the foot of a Claude document.
    static let barHeight: CGFloat = 36
    /// The chat panel's width when it first opens. Measured in December
    /// 2026: from 139 to 442 points wide, Claude's chat page puts its own
    /// sidebar away behind a Show sidebar button and shows the conversation
    /// alone, with its message box 90 points narrower than the panel. At 440
    /// the box is about 350 wide, as roomy as Claude's own narrow layouts.
    static let panelWidth: CGFloat = 440
    /// At 360 the message box is about 270 wide; narrower than that it
    /// crowds its own buttons.
    static let panelMinimum: CGFloat = 360
    /// The least room the document keeps beside the panel.
    static let documentMinimum: CGFloat = 360
}

// MARK: - The address of a document's chat

extension Links {
    /// The address Claude's own "Chat with Claude" button goes to for a
    /// document: `https://claude.ai/artifact/<id>/chat?via=edit_with_claude`.
    /// Nil when the address is not a Claude document.
    static func editChatAddress(for url: String) -> URL? {
        guard isDocumentAddress(url), var parts = URLComponents(string: url) else { return nil }
        // Only `/artifact/<id>` is kept: anything after it, the query and the
        // `#…` part belong to the document page, not to its chat.
        let pieces = parts.path.split(separator: "/")
        guard pieces.count >= 2, pieces[0] == "artifact", !pieces[1].isEmpty else { return nil }
        parts.path = "/artifact/\(pieces[1])/chat"
        parts.queryItems = [URLQueryItem(name: "via", value: "edit_with_claude")]
        parts.fragment = nil
        return parts.url
    }
}

extension Links {
    /// Whether an address is one of Claude's own chat pages rather than a
    /// document: a chat, a task, a new chat, or a document's way into its chat
    /// (`/artifact/<id>/chat`). Claude's own Ask Claude and Chat with Claude
    /// buttons go to these, and in a document window they open the chat
    /// panel instead of replacing the document.
    static func isClaudeChatAddress(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url), parts.scheme == "https", parts.host == "claude.ai"
        else { return false }
        let pieces = parts.path.split(separator: "/")
        guard let first = pieces.first else { return false }
        switch first {
        case "chat", "cowork", "new", "task": return true
        case "artifact": return pieces.count >= 3 && pieces[2] == "chat"
        default: return false
        }
    }
}

extension Links {
    /// Whether an address is one of Claude's own app pages that a document
    /// window has no business showing in place of the document: Claude's
    /// home, its lists of chats, projects and artifacts, its settings.
    /// Sign-in pages are not among them: those a window must be able to show.
    static func isClaudeAppPage(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url), parts.scheme == "https", parts.host == "claude.ai"
        else { return false }
        let first = parts.path.split(separator: "/").first.map(String.init) ?? ""
        return ["", "recents", "projects", "project", "artifacts", "settings", "customize", "code"].contains(first)
    }
}

// MARK: - Claude's own buttons

/// Claude's buttons that the bar presses, found by the names they give to
/// assistive technology. Their look and place on the page change; their names
/// are what screen readers rely on, so they change least.
enum ClaudeButton: String, CaseIterable {
    case comment
    /// What the Comment button becomes once it has been pressed: Claude is
    /// taking comments until it is pressed.
    case doneCommenting
    case share

    /// The script that finds the button, and presses it when asked. It
    /// answers whether the button is on the page.
    func script(press: Bool) -> String {
        let match: String
        switch self {
        case .comment: match = "name === 'Comment'"
        case .doneCommenting: match = "name === 'Done commenting'"
        case .share: match = "name.startsWith('Share')"
        }
        return """
        (() => {
          for (const b of document.querySelectorAll('button, [role="button"], [role="checkbox"]')) {
            const name = (b.getAttribute('aria-label') || b.textContent || '').trim();
            // A button that is not drawn, such as one in a closed menu, is
            // not one the reader could have pressed.
            if (\(match) && b.getClientRects().length > 0) {
              if (b.disabled || b.getAttribute('aria-disabled') === 'true') return false;
              \(press ? "b.click();" : "")
              return true;
            }
          }
          return false;
        })()
        """
    }
}

/// Claude's own buttons on a document page that would leave the document for
/// Claude's chat. A press on one is caught before Claude sees it, and the
/// window opens its chat panel instead. If Claude renames them, they go back
/// to what they did before: the window then notices the page leaving for a
/// chat address, steps back to the document and opens the panel all the same.
enum ClaudeChatButtons {
    static let names = ["Ask Claude", "Chat with Claude"]
    static let message = "documentsChat"

    static var catcher: WKUserScript {
        let list = names.map { "'\($0)'" }.joined(separator: ", ")
        let source = """
        (() => {
          // Claude draws a document's body, and its footer row of tools, in
          // a frame of its own inside the page, so this runs in every frame
          // of a document page.
          const top = window === window.top;
          if (top && !location.pathname.startsWith('/artifact/')) return;
          const names = [\(list)];
          const caught = (event) => {
            const b = event.target.closest && event.target.closest('button, [role="button"], a');
            if (!b) return false;
            const name = (b.getAttribute('aria-label') || b.textContent || '').trim();
            return names.includes(name);
          };
          for (const kind of ['pointerdown', 'mousedown', 'click']) {
            window.addEventListener(kind, (event) => {
              if (!caught(event)) return;
              event.preventDefault();
              event.stopImmediatePropagation();
              if (kind === 'click') window.webkit.messageHandlers.\(message).postMessage('open');
            }, true);
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }
}

/// Puts Claude's own sidebar away in the chat panel, if it is showing, with
/// Claude's own Hide sidebar button. Claude already does this by itself at the
/// panel's widths; this is for when it does not. If Claude renames the
/// button, nothing is pressed and the sidebar stays as Claude left it.
enum ClaudeSidebar {
    static let hide = """
    (() => {
      const nav = [...document.querySelectorAll('nav')].find(n => {
        const r = n.getBoundingClientRect();
        return r.width > 0 && r.right > 0 && getComputedStyle(n).visibility !== 'hidden';
      });
      if (!nav) return false;
      for (const b of document.querySelectorAll('button, [role="button"]')) {
        const name = (b.getAttribute('aria-label') || b.textContent || '').trim();
        if ((name === 'Hide sidebar' || name === 'Close sidebar') && b.getClientRects().length > 0) {
          b.click();
          return true;
        }
      }
      return false;
    })()
    """
}

/// Hands messages from a page to its window without the page's web view
/// keeping the window alive.
final class PageMessages: NSObject, WKScriptMessageHandler {
    private let received: @MainActor (WKScriptMessage) -> Void

    init(_ received: @escaping @MainActor (WKScriptMessage) -> Void) {
        self.received = received
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { received(message) }
    }
}

/// Watches the foot of a Claude document: hides Claude's Ask Claude button,
/// which would take the reader away from the document, and reports where
/// Claude's own footer row (the insert tools) is and how it looks, so the
/// window can put its own row beside it.
///
/// If Claude renames the row, it is not found and the window's row goes to
/// the bottom right corner instead. If Claude renames Ask Claude, it is no
/// longer hidden, but a press on it still opens the chat panel (see
/// `ClaudeChatButtons`).
enum ClaudeFooter {
    static let message = "documentsFooter"

    static var watcher: WKUserScript {
        let source = """
        (() => {
          // Claude draws a document's body, and its footer row of tools, in
          // a frame of its own inside the page, so this runs in every frame
          // of a document page.
          const top = window === window.top;
          if (top && !location.pathname.startsWith('/artifact/')) return;
          const nameOf = b => (b.getAttribute('aria-label') || b.textContent || '').trim();
          let said = '';
          const look = () => {
            const report = {top: top, width: innerWidth, height: innerHeight, row: null, frame: null, ask: null};
            for (const b of document.querySelectorAll('button, [role="button"]')) {
              if (nameOf(b) !== 'Ask Claude') continue;
              if (b.closest('[role="toolbar"]')) {
                // In Claude's row of tools it is made invisible but keeps its
                // place, which the window's own buttons then take: Claude
                // keeps its row the same width whatever is in it.
                b.style.setProperty('visibility', 'hidden', 'important');
                b.style.setProperty('pointer-events', 'none', 'important');
                const r = b.getBoundingClientRect();
                report.ask = {x: r.left, y: r.top, width: r.width, height: r.height};
              } else {
                b.style.setProperty('display', 'none', 'important');
              }
            }
            if (top) {
              // Where the frame holding the document's body sits in the page.
              let best = null;
              for (const f of document.querySelectorAll('iframe')) {
                const r = f.getBoundingClientRect();
                if (r.width * r.height > 0 && (!best || r.width * r.height > best.width * best.height)) best = r;
              }
              if (best) report.frame = {x: best.left, y: best.top, width: best.width, height: best.height};
            }
            const tools = document.querySelector('[role="toolbar"][aria-label="Insert tools"]');
            if (tools && tools.getClientRects().length > 0) {
              let row = tools;
              for (let e = tools, i = 0; e && i < 4; e = e.parentElement, i++) {
                const c = getComputedStyle(e).backgroundColor;
                if (c && c !== 'transparent' && !c.endsWith(', 0)')) { row = e; break; }
              }
              const r = row.getBoundingClientRect(), style = getComputedStyle(row);
              report.row = {x: r.left, y: r.top, width: r.width, height: r.height,
                            background: style.backgroundColor,
                            radius: parseFloat(style.borderTopLeftRadius) || 0};
            }
            const text = JSON.stringify(report);
            if (text === said) return;
            said = text;
            window.webkit.messageHandlers.\(message).postMessage(text);
          };
          let waiting = false;
          const soon = () => { if (!waiting) { waiting = true; requestAnimationFrame(() => { waiting = false; look(); }); } };
          new MutationObserver(soon).observe(document, {childList: true, subtree: true, attributes: true,
                                                       attributeFilter: ['style', 'class', 'hidden']});
          addEventListener('resize', soon);
          addEventListener('scroll', soon, true);
          setInterval(look, 1500);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    struct Report: Decodable {
        struct Row: Decodable {
            var x, y, width, height: Double
            var background: String
            var radius: Double
        }
        struct Frame: Decodable {
            var x, y, width, height: Double
        }
        /// Where Claude's Ask Claude button was in its row, now invisible.
        var ask: Frame?
        var top: Bool
        var width, height: Double
        var row: Row?
        /// In the page itself: where the frame holding the document sits.
        var frame: Frame?
    }

    /// A CSS colour as the page reports it, `rgb(…)` or `rgba(…)`.
    static func color(_ css: String) -> NSColor? {
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close].split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count >= 4 ? parts[3] : 1
        guard alpha > 0.5 else { return nil }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: alpha)
    }
}

// MARK: - A view that tells its owner when it changes size

/// A plain view that hands its own layout to its owner. The document's page
/// is not simply stretched to fit: it is made taller than its view to keep
/// Claude's bar out of sight, so whoever owns it has to place it.
final class LaidOutView: NSView {
    var onLayout: (() -> Void)?

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        if let onLayout { onLayout() } else { super.resizeSubviews(withOldSize: oldSize) }
    }
}

// MARK: - The bar along the foot

@MainActor
final class DocumentBarModel: ObservableObject {
    @Published var editing = false
    @Published var canComment = false
    /// Claude is taking comments on the document.
    @Published var commenting = false
    @Published var canShare = false
    @Published var copied = false
    /// When the document was last opened or saved on the shelf: nil when it
    /// is not on the shelf.
    @Published var touched: Date?
    /// When the offline copy being shown was saved: nil while the document
    /// itself is showing.
    @Published var offlineSaved: Date?
    /// The height, corner and colour of Claude's own footer row, matched so
    /// the two look like one.
    @Published var height: CGFloat = 36
    @Published var radius: CGFloat = 12
    @Published var background: NSColor?
    /// The row continues Claude's own: no edge of its own on the left, where
    /// it lies over the end of Claude's row.
    @Published var joined = false

    var edit: () -> Void = {}
    var comment: () -> Void = {}
    var share: () -> Void = {}
    var copyLink: () -> Void = {}
    var showLatest: () -> Void = {}
}

/// Edit, Share, Copy link and Show latest, in one small row that sits in
/// the document's own footer, beside Claude's row of insert tools, where
/// Claude's Ask Claude button was.
struct DocumentBar: View {
    @ObservedObject var model: DocumentBarModel
    @Environment(\.colorScheme) private var scheme

    /// Claude's Comment button is pressed for the reader by the same means as
    /// Share, and was in this row until it was left out at the reader's wish.
    /// Turning this on puts it back.
    static let showsComment = false

    var body: some View {
        HStack(spacing: 2) {
            BarButton(title: "Edit", symbol: "pencil", on: model.editing,
                      help: model.offlineSaved != nil ? "Editing needs a connection"
                          : model.editing ? "Close the chat with Claude" : "Change this document by asking Claude",
                      action: model.edit)
                .disabled(model.offlineSaved != nil)
            if Self.showsComment {
                BarButton(title: model.commenting ? "Done commenting" : "Comment", symbol: "text.bubble",
                          on: model.commenting,
                          help: model.commenting ? "Stop commenting"
                              : model.canComment ? "Comment on this document" : "Claude offers no comments on this document",
                          action: model.comment)
                    .disabled(!model.canComment && !model.commenting)
            }
            BarButton(title: "Share", symbol: "square.and.arrow.up",
                      help: model.canShare ? "Choose who can see this document" : "Claude offers no sharing here",
                      action: model.share)
                .disabled(!model.canShare || model.offlineSaved != nil)
            BarButton(title: model.copied ? "Copied" : "Copy link",
                      symbol: model.copied ? "checkmark" : "link",
                      help: "Copy this document's link",
                      action: model.copyLink)
            BarButton(title: "Show latest", symbol: "arrow.clockwise",
                      help: model.offlineSaved != nil ? "Try loading the document again"
                          : "Load the document again, to see what Claude has changed",
                      action: model.showLatest)
            if let saved = model.offlineSaved {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Label("Offline copy, saved " + ShelfModel.ago(saved, now: context.date), systemImage: "wifi.slash")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Skin.muted(scheme))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, 6)
                        .padding(.trailing, 4)
                        .help("No connection: this is the copy kept when the document was last opened. It cannot be changed.")
                }
            } else if let touched = model.touched {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(ShelfModel.ago(touched, now: context.date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Skin.muted(scheme))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, 6)
                        .padding(.trailing, 4)
                        .help("Last opened or saved on your shelf")
                        .accessibilityLabel("Last touched " + ShelfModel.ago(touched, now: context.date))
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: model.height)
        .background(fill, in: shape)
        .overlay { shape.stroke(Skin.border(scheme), lineWidth: 1) }
        .overlay(alignment: .leading) {
            // Joined to Claude's row: its left edge is not drawn.
            if model.joined { Rectangle().fill(fill).frame(width: 1.5).padding(.vertical, 0.5) }
        }
        .shadow(color: .black.opacity(model.joined ? 0 : scheme == .dark ? 0.35 : 0.10), radius: 6, y: 2)
        // Room for the shadow.
        .padding(8)
        .fixedSize()
    }

    private var shape: UnevenRoundedRectangle {
        let left = model.joined ? 0 : model.radius
        return UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left,
                                      bottomTrailingRadius: model.radius, topTrailingRadius: model.radius,
                                      style: .continuous)
    }

    /// Claude's own footer colour when it has one, so the two read as one row.
    private var fill: Color { model.background.map(Color.init(nsColor:)) ?? Skin.surface(scheme) }
}

private struct BarButton: View {
    let title: String
    let symbol: String
    var on = false
    let help: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? Skin.accent(scheme) : Skin.text(scheme))
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }

    private var fill: Color {
        if on { return Skin.accent(scheme).opacity(0.14) }
        return hovering && enabled ? Skin.sunk(scheme) : .clear
    }
}

// MARK: - The chat panel

/// Claude's chat for one document, on the right of its window.
@MainActor
final class ChatPanel: NSView {
    let web: WKWebView
    private let header: NSHostingView<ChatPanelHeader>
    /// Set once the chat has been asked for. Each time Claude's chat address
    /// is loaded it may start a new conversation in the reader's account, so
    /// it is loaded once per window and kept while the window is open.
    private(set) var started = false

    init(close: @escaping () -> Void) {
        web = WKWebView(frame: .zero, configuration: .documentConfiguration())
        header = NSHostingView(rootView: ChatPanelHeader(close: close))
        super.init(frame: NSRect(x: 0, y: 0, width: EditLayout.panelWidth, height: 600))
        web.underPageBackgroundColor = .windowBackgroundColor
        web.allowsMagnification = true
        addSubview(web)
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func start(_ address: URL) {
        guard !started else { return }
        started = true
        web.load(URLRequest(url: address))
    }

    /// Empties the panel, so the next Edit loads the chat afresh.
    func reset() {
        started = false
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let height = EditLayout.barHeight
        header.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        web.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - height))
    }
}

struct ChatPanelHeader: View {
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil")
                .foregroundStyle(Skin.accent(scheme))
                .accessibilityHidden(true)
            Text("Edit with Claude")
                .foregroundStyle(Skin.text(scheme))
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Skin.muted(scheme))
            .help("Close the chat")
            .accessibilityLabel("Close chat")
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Skin.page(scheme))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Skin.border(scheme)).frame(height: 1)
        }
    }
}
