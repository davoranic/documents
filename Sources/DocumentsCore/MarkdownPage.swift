//  MarkdownPage.swift
//  A Markdown file as a page to read: headings, paragraphs, lists, quotes,
//  code, tables and links, in the shelf's own look, light or dark.
//
//  Read-only and closed in on itself: any HTML in the file is shown as text,
//  pictures are shown by their description, and only web and mail links are
//  links. The page needs no scripts and loads nothing from anywhere.

import Foundation

public enum MarkdownPage {
    /// The whole page for a file's text.
    public static func html(_ text: String, title: String) -> String {
        let (head, body) = RepoFiles.splitFrontMatter(text)
        var top = ""
        if !head.isEmpty {
            let fields = RepoFiles.frontMatter(text).sorted { order($0.key) < order($1.key) }
            if !fields.isEmpty {
                top = "<table class=\"front\">" + fields.map {
                    "<tr><th>\(escape($0.key))</th><td>\(inline($0.value))</td></tr>"
                }.joined() + "</table>\n"
            }
        }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>\(escape(title))</title><style>\(style)</style></head>
        <body><article>\(top)\(blocks(body))</article></body></html>
        """
    }

    private static func order(_ key: String) -> String {
        switch key { case "name": return "0"; case "description": return "1"; default: return "2" + key }
    }

    // MARK: - Blocks

    public static func blocks(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out = ""
        var i = 0
        var paragraph: [String] = []

        func flush() {
            if !paragraph.isEmpty {
                out += "<p>" + paragraph.map(inline).joined(separator: "\n") + "</p>\n"
                paragraph = []
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code.
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                out += "<pre><code>" + escape(code.joined(separator: "\n")) + "</code></pre>\n"
                i += 1
                continue
            }
            if trimmed.isEmpty {
                flush()
                i += 1
                continue
            }
            // Headings.
            if let level = headingLevel(trimmed) {
                flush()
                let words = trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"\s#+$"#, with: "", options: .regularExpression)
                out += "<h\(level)>\(inline(words))</h\(level)>\n"
                i += 1
                continue
            }
            // A rule.
            if ["---", "***", "___"].contains(trimmed.replacingOccurrences(of: " ", with: "")) ||
                trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                flush()
                out += "<hr>\n"
                i += 1
                continue
            }
            // A quote.
            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var inner = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
                    if inner.hasPrefix(" ") { inner = inner.dropFirst() }
                    quoted.append(String(inner))
                    i += 1
                }
                out += "<blockquote>" + blocks(quoted.joined(separator: "\n")) + "</blockquote>\n"
                continue
            }
            // A table: a row of cells, then a line of dashes.
            if trimmed.contains("|"), i + 1 < lines.count, isTableRule(lines[i + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(cells(lines[i]))
                    i += 1
                }
                out += "<table><thead><tr>" + header.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
                for row in rows {
                    out += "<tr>" + row.map { "<td>\(inline($0))</td>" }.joined() + "</tr>"
                }
                out += "</tbody></table>\n"
                continue
            }
            // A list.
            if listMarker(line) != nil {
                flush()
                var items: [String] = []
                while i < lines.count {
                    let current = lines[i]
                    if current.trimmingCharacters(in: .whitespaces).isEmpty {
                        // A blank line ends the list unless more of it follows.
                        if i + 1 < lines.count, listMarker(lines[i + 1]) != nil || lines[i + 1].hasPrefix("  ") {
                            items.append("")
                            i += 1
                            continue
                        }
                        break
                    }
                    if listMarker(current) == nil, !current.hasPrefix(" "), !current.hasPrefix("\t") { break }
                    items.append(current)
                    i += 1
                }
                out += list(items)
                continue
            }
            paragraph.append(trimmed)
            i += 1
        }
        flush()
        return out
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let after = line.dropFirst(hashes)
        return after.isEmpty || after.hasPrefix(" ") ? hashes : nil
    }

    private static func isTableRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.range(of: #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#, options: .regularExpression) != nil
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The marker a list item starts with, its indent, and whether it is numbered.
    private static func listMarker(_ line: String) -> (indent: Int, ordered: Bool, rest: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let t = line.drop { $0 == " " || $0 == "\t" }
        if let first = t.first, "-*+".contains(first), t.dropFirst().hasPrefix(" ") {
            return (indent, false, String(t.dropFirst(2)))
        }
        let digits = t.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 10 {
            let after = t.dropFirst(digits.count)
            if (after.hasPrefix(". ") || after.hasPrefix(") ")) { return (indent, true, String(after.dropFirst(2))) }
        }
        return nil
    }

    /// Items, nested by how far each is indented.
    private static func list(_ lines: [String]) -> String {
        struct Open { var indent: Int; var ordered: Bool }
        var stack: [Open] = []
        var out = ""
        var itemOpen = false
        for line in lines {
            guard let marker = listMarker(line) else {
                // More words for the item above.
                let more = line.trimmingCharacters(in: .whitespaces)
                if !more.isEmpty, itemOpen { out += "<br>" + inline(more) }
                continue
            }
            if stack.isEmpty || marker.indent > stack.last!.indent + 1 {
                out += marker.ordered ? "<ol>" : "<ul>"
                stack.append(Open(indent: marker.indent, ordered: marker.ordered))
            } else {
                while stack.count > 1, marker.indent < stack.last!.indent {
                    out += "</li>" + (stack.removeLast().ordered ? "</ol>" : "</ul>")
                }
                if itemOpen { out += "</li>" }
                // A numbered list straight after a bulleted one, or the other way round.
                if let last = stack.last, last.ordered != marker.ordered {
                    out += last.ordered ? "</ol>" : "</ul>"
                    out += marker.ordered ? "<ol>" : "<ul>"
                    stack[stack.count - 1].ordered = marker.ordered
                }
            }
            var rest = marker.rest
            var box = ""
            if rest.hasPrefix("[ ] ") { box = "<span class=\"box\">☐</span> "; rest.removeFirst(4) }
            else if rest.lowercased().hasPrefix("[x] ") { box = "<span class=\"box\">☑</span> "; rest.removeFirst(4) }
            out += "<li>" + box + inline(rest)
            itemOpen = true
        }
        if itemOpen { out += "</li>" }
        while let open = stack.popLast() {
            out += open.ordered ? "</ol>" : "</ul>"
            if !stack.isEmpty { out += "</li>" }
        }
        return out + "\n"
    }

    // MARK: - Within a line

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Code, links, bold, italic and struck-through words in one line.
    public static func inline(_ text: String) -> String {
        // Code spans first: nothing inside them is touched.
        var pieces: [String] = []
        var rest = Substring(text)
        var out = ""
        while let open = rest.firstIndex(of: "`") {
            let ticks = rest[open...].prefix { $0 == "`" }
            let after = rest[ticks.endIndex...]
            guard let close = after.range(of: String(ticks)) else { break }
            out += String(rest[..<open])
            pieces.append("<code>" + escape(String(after[..<close.lowerBound]).trimmingCharacters(in: .whitespaces)) + "</code>")
            out += "\u{0}\(pieces.count - 1)\u{0}"
            rest = after[close.upperBound...]
        }
        out += String(rest)
        var html = escape(out)

        func replace(_ pattern: String, _ make: ([String]) -> String) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            let source = html as NSString
            var result = ""
            var last = 0
            for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)) {
                result += source.substring(with: NSRange(location: last, length: match.range.location - last))
                let groups = (0..<match.numberOfRanges).map {
                    match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0))
                }
                result += make(groups)
                last = match.range.location + match.range.length
            }
            result += source.substring(from: last)
            html = result
        }
        // Pictures by their description; links only to the web or mail.
        replace(#"!\[([^\]]*)\]\(([^)\s]*)[^)]*\)"#) { "<span class=\"picture\">[\($0[1].isEmpty ? "picture" : $0[1])]</span>" }
        replace(#"\[([^\]]+)\]\(([^)\s]+)[^)]*\)"#) { link($0[1], $0[2]) }
        replace(#"&lt;((?:https?|mailto):[^\s&]+)&gt;"#) { link($0[1], $0[1]) }
        replace(#"\*\*(.+?)\*\*"#) { "<strong>\($0[1])</strong>" }
        replace(#"__(.+?)__"#) { "<strong>\($0[1])</strong>" }
        replace(#"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#) { "<em>\($0[1])</em>" }
        replace(#"(?<![\w_])_(?!\s)(.+?)(?<!\s)_(?![\w_])"#) { "<em>\($0[1])</em>" }
        replace(#"~~(.+?)~~"#) { "<del>\($0[1])</del>" }

        for (index, piece) in pieces.enumerated() {
            html = html.replacingOccurrences(of: "\u{0}\(index)\u{0}", with: piece)
        }
        return html
    }

    private static func link(_ words: String, _ address: String) -> String {
        let plain = address.replacingOccurrences(of: "&amp;", with: "&")
        let lower = plain.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") else {
            return "<span class=\"local\">\(words)</span>"
        }
        return "<a href=\"\(escape(plain))\">\(words)</a>"
    }

    // MARK: - Look

    static let style = """
    :root { color-scheme: light dark; --text: #1a1a1a; --muted: #616161; --page: #ffffff; --sunk: #f2f2f5;
      --line: #e5e5ea; --accent: #0c68f0; }
    @media (prefers-color-scheme: dark) { :root { --text: #f5f5f7; --muted: #a4a4a8; --page: #1c1c1e; --sunk: #2c2c2e;
      --line: #3a3a3c; --accent: #4da3ff; } }
    html { background: var(--page); }
    body { margin: 0; font: 15px/1.6 -apple-system, system-ui, sans-serif; color: var(--text); -webkit-font-smoothing: antialiased; }
    article { max-width: 760px; margin: 0 auto; padding: 36px 40px 64px; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.5em; letter-spacing: -0.01em; }
    h1 { font-size: 28px; margin-top: 0.4em; } h2 { font-size: 21px; padding-bottom: 6px; border-bottom: 1px solid var(--line); }
    h3 { font-size: 17px; } h4, h5, h6 { font-size: 15px; }
    p, ul, ol, blockquote, table, pre { margin: 0 0 1em; }
    ul, ol { padding-left: 1.5em; } li { margin: 0.2em 0; } li > ul, li > ol { margin: 0.2em 0; }
    a { color: var(--accent); text-decoration: none; } a:hover { text-decoration: underline; }
    code { font: 13px ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--sunk); padding: 1px 5px; border-radius: 5px; }
    pre { background: var(--sunk); padding: 12px 14px; border-radius: 10px; overflow-x: auto; }
    pre code { background: none; padding: 0; font-size: 12.5px; line-height: 1.5; }
    blockquote { margin-left: 0; padding: 2px 14px; border-left: 3px solid var(--line); color: var(--muted); }
    table { border-collapse: collapse; display: block; overflow-x: auto; font-size: 14px; }
    th, td { border: 1px solid var(--line); padding: 6px 10px; text-align: left; vertical-align: top; }
    th { background: var(--sunk); font-weight: 600; }
    table.front { font-size: 13px; margin-bottom: 1.6em; }
    table.front th { width: 1%; white-space: nowrap; color: var(--muted); }
    hr { border: 0; border-top: 1px solid var(--line); margin: 2em 0; }
    .picture, .local { color: var(--muted); } .box { font-size: 1.05em; }
    """
}
