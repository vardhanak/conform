import Foundation

/// Markdown parsing with the parser built into macOS (cmark-gfm under the hood): headings, emphasis,
/// lists, tables, code blocks, quotes, links and images. No dependencies.
/// `walk` turns the parsed text into open/close/text events that the HTML and Word writers consume.
enum Markdown {
    typealias Intent = PresentationIntent.IntentType

    struct Run {
        let text: String
        let path: [Intent]            // outermost block first
        let inline: InlinePresentationIntent
        let link: URL?
        let imageURL: URL?

        var inCode: Bool { path.contains { if case .codeBlock = $0.kind { return true }; return false } }
    }

    protocol Sink: AnyObject {
        func open(_ t: Intent, next: Intent?, parent: Intent?, table: Intent?)
        func close(_ t: Intent, parent: Intent?)
        func text(_ run: Run)
    }

    static func parse(_ markdown: String, baseDirectory: URL?) throws -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return try AttributedString(markdown: markdown, options: options, baseURL: baseDirectory)
    }

    static func walk(_ attributed: AttributedString, into sink: Sink) {
        var open: [Intent] = []
        for run in attributed.runs {
            let path: [Intent] = Array((run.presentationIntent?.components ?? []).reversed())
            var shared = 0
            while shared < open.count, shared < path.count, open[shared] == path[shared] { shared += 1 }
            while open.count > shared {
                let t = open.removeLast()
                sink.close(t, parent: open.last)
            }
            let table = path.first { if case .table = $0.kind { return true }; return false }
            for i in shared..<path.count {
                sink.open(path[i], next: i + 1 < path.count ? path[i + 1] : nil, parent: i > 0 ? path[i - 1] : nil, table: table)
                open.append(path[i])
            }
            if case .thematicBreak? = path.last?.kind { continue }   // its text is just a placeholder glyph
            sink.text(Run(text: String(attributed[run.range].characters), path: path,
                          inline: run.inlinePresentationIntent ?? [], link: run.link, imageURL: run.imageURL))
        }
        while let t = open.popLast() { sink.close(t, parent: open.last) }
    }

    // MARK: HTML

    /// - Parameter absoluteImages: true for rendering (PDF), false for a portable .html file.
    static func html(from markdown: String, baseDirectory: URL?, absoluteImages: Bool = true) throws -> String {
        let attributed = try parse(markdown, baseDirectory: absoluteImages ? baseDirectory : nil)
        let sink = HTMLSink()
        sink.forPrint = absoluteImages
        walk(attributed, into: sink)
        return sink.out
            .replacingOccurrences(of: "<li><p>[ ] ", with: "<li class=\"task\"><p><input type=\"checkbox\" disabled> ")
            .replacingOccurrences(of: "<li><p>[x] ", with: "<li class=\"task\"><p><input type=\"checkbox\" checked disabled> ")
            .replacingOccurrences(of: "<li><p>[X] ", with: "<li class=\"task\"><p><input type=\"checkbox\" checked disabled> ")
    }

    final class HTMLSink: Sink {
        var out = ""
        /// When printing, remote and missing pictures are shown as their description instead.
        var forPrint = false

        func open(_ t: Intent, next: Intent?, parent: Intent?, table: Intent?) {
            switch t.kind {
            case .paragraph: out += "<p>"
            case .header(let level): out += "<h\(level)>"
            case .orderedList:
                if case .listItem(let n)? = next?.kind, n != 1 { out += "<ol start=\"\(n)\">" } else { out += "<ol>" }
            case .unorderedList: out += "<ul>"
            case .listItem: out += "<li>"
            case .codeBlock(let lang): out += "<pre><code\(lang.map { " class=\"language-\(escape($0))\"" } ?? "")>"
            case .blockQuote: out += "<blockquote>"
            case .thematicBreak: out += "<hr>"
            case .table: out += "<table>"
            case .tableHeaderRow: out += "<thead><tr>"
            case .tableRow: out += "<tr>"
            case .tableCell(let col):
                let header: Bool = { if case .tableHeaderRow? = parent?.kind { return true }; return false }()
                let align = Markdown.alignment(table, col).map { " style=\"text-align:\($0)\"" } ?? ""
                out += header ? "<th\(align)>" : "<td\(align)>"
            @unknown default: out += "<div>"
            }
        }

        func close(_ t: Intent, parent: Intent?) {
            switch t.kind {
            case .paragraph: out += "</p>\n"
            case .header(let level): out += "</h\(level)>\n"
            case .orderedList: out += "</ol>\n"
            case .unorderedList: out += "</ul>\n"
            case .listItem: out += "</li>\n"
            case .codeBlock: out += "</code></pre>\n"
            case .blockQuote: out += "</blockquote>\n"
            case .thematicBreak: out += "\n"
            case .table: out += "</table>\n"
            case .tableHeaderRow: out += "</tr></thead>\n"
            case .tableRow: out += "</tr>\n"
            case .tableCell:
                if case .tableHeaderRow? = parent?.kind { out += "</th>" } else { out += "</td>" }
            @unknown default: out += "</div>"
            }
        }

        func text(_ r: Run) {
            if r.inCode { out += escape(r.text); return }
            if r.inline.contains(.blockHTML) || r.inline.contains(.inlineHTML) { out += r.text; return }
            if r.inline.contains(.lineBreak) { out += "<br>\n"; return }
            if r.inline.contains(.softBreak) { out += "\n"; return }
            if let img = r.imageURL {
                let unavailable = !img.isFileURL || !FileManager.default.fileExists(atPath: img.path)
                if forPrint && unavailable {
                    let label = r.text.isEmpty ? img.lastPathComponent : r.text
                    out += "<span class=\"missing-image\">[\(escape(label))]</span>"
                    return
                }
                out += "<img src=\"\(escape(img.isFileURL && !img.path.hasPrefix("/") ? img.relativeString : img.absoluteString))\" alt=\"\(escape(r.text))\">"
                return
            }
            var body = escape(r.text).replacingOccurrences(of: "\u{2028}", with: "<br>")
            if r.inline.contains(.code) { body = "<code>\(body)</code>" }
            if r.inline.contains(.strikethrough) { body = "<del>\(body)</del>" }
            if r.inline.contains(.emphasized) { body = "<em>\(body)</em>" }
            if r.inline.contains(.stronglyEmphasized) { body = "<strong>\(body)</strong>" }
            if let link = r.link { body = "<a href=\"\(escape(link.absoluteString))\">\(body)</a>" }
            out += body
        }
    }

    static func alignment(_ table: Intent?, _ col: Int) -> String? {
        guard case .table(let cols)? = table?.kind, col < cols.count else { return nil }
        switch cols[col].alignment {
        case .center: return "center"
        case .right: return "right"
        default: return nil
        }
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Wraps body HTML in a clean, print-friendly page.
    static func page(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>
        html { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
        body { font: 11pt/1.55 -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; color: #1f2328; margin: 0; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.3em 0 0.5em; font-weight: 600; break-after: avoid; }
        h1 { font-size: 1.9em; padding-bottom: .3em; border-bottom: 1px solid #d1d9e0; }
        h2 { font-size: 1.45em; padding-bottom: .25em; border-bottom: 1px solid #d1d9e0; }
        h3 { font-size: 1.2em; } h4 { font-size: 1em; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 0.9em; }
        li > p { margin: 0.15em 0; }
        li.task { list-style: none; } li.task input { margin: 0 .4em 0 -1.3em; }
        a { color: #0969da; text-decoration: none; }
        code { font: 0.88em ui-monospace, "SF Mono", Menlo, monospace; background: #eff2f5; padding: .15em .35em; border-radius: 4px; }
        pre { background: #f6f8fa; padding: 12px 14px; border-radius: 6px; white-space: pre-wrap; word-wrap: break-word; break-inside: avoid; }
        pre code { background: none; padding: 0; font-size: 0.85em; }
        blockquote { color: #59636e; border-left: 4px solid #d1d9e0; padding: 0 1em; margin-left: 0; }
        table { border-collapse: collapse; break-inside: avoid; }
        th, td { border: 1px solid #d1d9e0; padding: 5px 11px; }
        th { background: #f6f8fa; font-weight: 600; }
        img { max-width: 100%; break-inside: avoid; }
        .missing-image { color: #6e7781; font-style: italic; }
        hr { border: 0; border-top: 1px solid #d1d9e0; margin: 1.5em 0; }
        </style></head>
        <body>
        \(body)
        </body></html>
        """
    }
}
