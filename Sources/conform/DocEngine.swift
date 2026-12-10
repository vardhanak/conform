import Foundation
import AppKit
import WebKit
import PDFKit

enum DocEngine {
    enum Engine: String {
        case auto, quicklook, builtin, word, pages, libreoffice

        var displayName: String {
            switch self {
            case .auto: return "Automatic"
            case .quicklook: return "Quick Look"
            case .builtin: return "The built-in converter"
            case .word: return "Microsoft Word"
            case .pages: return "Pages"
            case .libreoffice: return "LibreOffice"
            }
        }
    }

    // MARK: Word / RTF / ODT → PDF

    /// Converts a document to PDF. With `.auto`, an installed office app is used for an exact match,
    /// otherwise the converter built into macOS. Returns a note naming the engine used.
    static func documentToPDF(_ input: URL, to output: URL, engine: Engine) throws -> String {
        let ext = input.pathExtension.lowercased()
        let office = ["docx", "doc", "odt", "rtf"].contains(ext)
        var errors: [String] = []

        if office && (engine == .auto || engine == .libreoffice), let soffice = libreOfficePath() {
            do { try viaLibreOffice(soffice, input, output); return "Converted with LibreOffice." }
            catch { errors.append("LibreOffice: \(error)") }
        }
        if office && engine == .word, appInstalled("com.microsoft.Word") {
            do { try viaWord(input, output); return "Converted with Microsoft Word." }
            catch { errors.append("Word: \(error)") }
        }
        if office && engine == .pages, appInstalled("com.apple.Pages") {
            do { try viaPages(input, output); return "Converted with Pages." }
            catch { errors.append("Pages: \(error)") }
        }
        if ["html", "htm"].contains(ext) && (engine == .auto || engine == .builtin) {
            let tmp = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: tmp) }
            let raw = tmp.appendingPathComponent("raw.pdf")
            try WebPrinter.printToPDF(input, readAccess: input.deletingLastPathComponent(), output: raw)
            try finishWebPDF(raw, output)
            return ""
        }
        if ["docx", "doc"].contains(ext) && (engine == .auto || engine == .quicklook) {
            do { try viaQuickLook(input, output); return "" }
            catch { errors.append("Quick Look: \(error)") }
        }
        if engine != .auto && engine != .builtin && !errors.isEmpty {
            FileHandle.standardError.write((errors.joined(separator: "\n") + "\n").data(using: .utf8)!)
        }
        if engine != .auto && engine != .builtin && engine != .quicklook && errors.isEmpty {
            throw ConformError("\(engine.displayName) is not installed.")
        }
        try builtinToPDF(input, output)
        return "Converted with basic formatting."
    }

    static func appInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    static func libreOfficePath() -> String? {
        var candidates = ["/Applications/LibreOffice.app/Contents/MacOS/soffice",
                          NSHomeDirectory() + "/Applications/LibreOffice.app/Contents/MacOS/soffice",
                          "/opt/homebrew/bin/soffice", "/usr/local/bin/soffice"]
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.libreoffice.script") {
            candidates.insert(app.appendingPathComponent("Contents/MacOS/soffice").path, at: 0)
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func viaLibreOffice(_ soffice: String, _ input: URL, _ output: URL) throws {
        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let profile = tmp.appendingPathComponent("profile")
        let r = try runProcess(soffice, ["-env:UserInstallation=\(profile.absoluteString)", "--headless",
                                         "--convert-to", "pdf", "--outdir", tmp.path, input.path], timeout: 180)
        let produced = tmp.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".pdf")
        guard r.status == 0, FileManager.default.fileExists(atPath: produced.path) else {
            throw ConformError(r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try FileManager.default.moveItem(at: produced, to: output)
    }

    private static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func runAppleScript(_ source: String) throws {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw ConformError("The conversion script could not be prepared.") }
        script.executeAndReturnError(&err)
        if let err { throw ConformError(err[NSAppleScript.errorMessage] as? String ?? "AppleScript error") }
    }

    static func viaWord(_ input: URL, _ output: URL) throws {
        try runAppleScript("""
        tell application id "com.microsoft.Word"
            set theDoc to open file name (POSIX file \(appleScriptString(input.path)) as text) without add to recent files
            save as theDoc file name (POSIX file \(appleScriptString(output.path)) as text) file format format PDF
            close theDoc saving no
        end tell
        """)
        guard FileManager.default.fileExists(atPath: output.path) else { throw ConformError("Microsoft Word did not produce a PDF.") }
    }

    static func viaPages(_ input: URL, _ output: URL) throws {
        try runAppleScript("""
        tell application id "com.apple.Pages"
            set theDoc to open (POSIX file \(appleScriptString(input.path)))
            export theDoc to (POSIX file \(appleScriptString(output.path))) as PDF
            close theDoc saving no
        end tell
        """)
        guard FileManager.default.fileExists(atPath: output.path) else { throw ConformError("Pages did not produce a PDF.") }
    }

    /// Renders the document with the Office engine behind Finder's Quick Look (offline, keeps styles,
    /// tables and images), then prints that HTML to a paginated PDF.
    static func viaQuickLook(_ input: URL, _ output: URL) throws {
        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try runProcess("/usr/bin/qlmanage", ["-p", "-o", tmp.path, input.path], timeout: 120)
        let bundle = tmp.appendingPathComponent(input.lastPathComponent + ".qlpreview")
        let preview = bundle.appendingPathComponent("Preview.html")
        guard var html = try? String(contentsOf: preview, encoding: .utf8), html.count > 200 else {
            throw ConformError("This document could not be read.")
        }
        // The page is one tall <div> whose padding is the page margins. Read the geometry from it.
        var paper = defaultPaper()
        var top: CGFloat = 72, bottom: CGFloat = 72
        let pattern = #"width:\s*(\d+(?:\.\d+)?);\s*padding-left:\s*(\d+(?:\.\d+)?);\s*padding-right:\s*(\d+(?:\.\d+)?);\s*min-height:\s*\d+(?:\.\d+)?;\s*padding-top:\s*(\d+(?:\.\d+)?);\s*padding-bottom:\s*(\d+(?:\.\d+)?)"#
        if let re = try? NSRegularExpression(pattern: pattern),
           let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) {
            func num(_ i: Int) -> CGFloat { CGFloat(Double((html as NSString).substring(with: m.range(at: i))) ?? 0) }
            let width = num(1) + num(2) + num(3)
            if width > 200 {
                let height: CGFloat = abs(width - 612) < 3 ? 792 : (abs(width - 595) < 3 ? 842 : width * 1.4142)
                paper = NSSize(width: width, height: height)
            }
            top = num(4); bottom = num(5)
        }
        // Office fonts (Calibri, Cambria, Aptos…) are often not installed on a Mac: add close fallbacks.
        html = addFontFallbacks(html)
        // Point pictures at absolute file URLs; WebKit leaves relative ones blank when printing.
        if let re = try? NSRegularExpression(pattern: #"src="([^":]+)""#) {
            let ns = html as NSString
            var rebuilt = "", last = 0
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: m.range(at: 1))
                rebuilt += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                rebuilt += "src=\"\(bundle.appendingPathComponent(name).absoluteString)\""
                last = m.range.location + m.range.length
            }
            html = rebuilt + ns.substring(from: last)
        }
        let fix = "<style>body{margin:0!important;font-family:Calibri,Carlito,Aptos,\"Helvetica Neue\",Helvetica,Arial,sans-serif} body>div:first-of-type{padding-top:0!important;padding-bottom:0!important;min-height:0!important;overflow:visible!important}</style>"
        if let r = html.range(of: "</head>") { html.insert(contentsOf: fix, at: r.lowerBound) } else { html = fix + html }
        let printable = bundle.appendingPathComponent("Print.html")
        try html.write(to: printable, atomically: true, encoding: .utf8)
        let raw = tmp.appendingPathComponent("raw.pdf")
        try WebPrinter.printToPDF(printable, readAccess: URL(fileURLWithPath: "/"), output: raw, paper: paper,
                                  margins: NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0))
        try finishWebPDF(raw, output)
    }

    static func addFontFallbacks(_ html: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"font-family:\s*"([^"]+)""#) else { return html }
        let serif = ["times", "cambria", "georgia", "garamond", "book antiqua", "palatino", "constantia", "baskerville"]
        let mono = ["consolas", "courier", "menlo", "monaco", "lucida console", "source code"]
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            let lower = name.lowercased()
            let fallback: String
            if mono.contains(where: lower.contains) { fallback = "Menlo, Monaco, monospace" }
            else if serif.contains(where: lower.contains) { fallback = "\"Times New Roman\", Georgia, serif" }
            else { fallback = "Carlito, \"Helvetica Neue\", Helvetica, Arial, sans-serif" }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += "font-family:\"\(name)\", \(fallback)"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func loadAttributed(_ input: URL) throws -> (NSAttributedString, [NSAttributedString.DocumentAttributeKey: Any]) {
        let ext = input.pathExtension.lowercased()
        var opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        switch ext {
        case "docx": opts[.documentType] = NSAttributedString.DocumentType.officeOpenXML
        case "doc": opts[.documentType] = NSAttributedString.DocumentType.docFormat
        case "odt": opts[.documentType] = NSAttributedString.DocumentType.openDocument
        case "rtf": opts[.documentType] = NSAttributedString.DocumentType.rtf
        case "rtfd": opts[.documentType] = NSAttributedString.DocumentType.rtfd
        case "html", "htm": opts[.documentType] = NSAttributedString.DocumentType.html
        case "txt": opts[.documentType] = NSAttributedString.DocumentType.plain
        default: break
        }
        var attrs: NSDictionary?
        let s = try NSAttributedString(url: input, options: opts, documentAttributes: &attrs)
        return (s, (attrs as? [NSAttributedString.DocumentAttributeKey: Any]) ?? [:])
    }

    static func defaultPaper() -> NSSize {
        Locale.current.measurementSystem == .us ? NSSize(width: 612, height: 792) : NSSize(width: 595, height: 842)
    }

    /// Lays the text out page by page with TextKit and draws each page into a PDF.
    static func builtinToPDF(_ input: URL, _ output: URL) throws {
        let (text, attrs) = try loadAttributed(input)
        var paper = (attrs[.paperSize] as? NSSize) ?? defaultPaper()
        if paper.width < 200 || paper.height < 200 { paper = defaultPaper() }
        func margin(_ k: NSAttributedString.DocumentAttributeKey) -> CGFloat {
            let v = (attrs[k] as? CGFloat) ?? (attrs[k] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 72
            return v >= 0 && v < paper.width / 3 ? v : 72
        }
        try paginate(text, paper: paper,
                     margins: NSEdgeInsets(top: margin(.topMargin), left: margin(.leftMargin),
                                           bottom: margin(.bottomMargin), right: margin(.rightMargin)),
                     to: output)
    }

    static func paginate(_ text: NSAttributedString, paper: NSSize, margins: NSEdgeInsets, to output: URL) throws {
        let storage = NSTextStorage(attributedString: text)
        // Text with no colour set must print black, even when the Mac is in dark mode.
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value == nil { storage.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let content = NSSize(width: paper.width - margins.left - margins.right,
                             height: paper.height - margins.top - margins.bottom)
        var containers: [NSTextContainer] = []
        var emptyInARow = 0
        while containers.count < 5000 {
            let tc = NSTextContainer(size: content)
            tc.lineFragmentPadding = 0
            layout.addTextContainer(tc)
            containers.append(tc)
            let range = layout.glyphRange(for: tc)
            emptyInARow = range.length == 0 ? emptyInARow + 1 : 0
            if emptyInARow >= 2 { break }
            if NSMaxRange(range) >= layout.numberOfGlyphs { break }
        }
        var media = CGRect(origin: .zero, size: paper)
        guard let ctx = CGContext(output as CFURL, mediaBox: &media, nil) else { throw ConformError("The PDF could not be created.") }
        let aqua = NSAppearance(named: .aqua)!
        for tc in containers {
            let range = layout.glyphRange(for: tc)
            if range.length == 0 && containers.count > 1 { continue }
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: paper.height)
            ctx.scaleBy(x: 1, y: -1)
            let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            aqua.performAsCurrentDrawingAppearance {
                let origin = NSPoint(x: margins.left, y: margins.top)
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    // MARK: Markdown

    static func markdownHTML(_ input: URL, absoluteImages: Bool = true) throws -> String {
        let md = try readText(input)
        let body = try Markdown.html(from: md, baseDirectory: input.deletingLastPathComponent(), absoluteImages: absoluteImages)
        return Markdown.page(title: input.deletingPathExtension().lastPathComponent, body: body)
    }

    static func markdownToHTMLFile(_ input: URL, to output: URL) throws {
        try markdownHTML(input, absoluteImages: false).write(to: output, atomically: true, encoding: .utf8)
    }

    /// Markdown → PDF through WebKit (the engine Safari uses), paginated for print.
    static func markdownToPDF(_ input: URL, to output: URL) throws {
        let html = try markdownHTML(input)
        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let htmlURL = tmp.appendingPathComponent("page.html")
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)
        let raw = tmp.appendingPathComponent("raw.pdf")
        try WebPrinter.printToPDF(htmlURL, readAccess: URL(fileURLWithPath: "/"), output: raw)
        try finishWebPDF(raw, output)
    }

    /// WebKit stores pictures losslessly; recompress them gently (print quality) when that is smaller.
    static func finishWebPDF(_ raw: URL, _ output: URL) throws {
        if let doc = PDFKit.PDFDocument(url: raw) {
            let tuned = raw.deletingLastPathComponent().appendingPathComponent("tuned-\(UUID().uuidString).pdf")
            if (try? PDFEngine.applyFilter(doc, step: .init(dpi: 220, quality: 0.85), to: tuned)) == true,
               fileSize(tuned) > 0, fileSize(tuned) < fileSize(raw),
               PDFKit.PDFDocument(url: tuned)?.pageCount == doc.pageCount {
                try FileManager.default.moveItem(at: tuned, to: output)
                return
            }
        }
        try FileManager.default.moveItem(at: raw, to: output)
    }

    /// Markdown → Word. Uses Pandoc when installed, otherwise Conform's own .docx writer.
    static func markdownToDocx(_ input: URL, to output: URL) throws -> String {
        let pandocPaths = ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"]
        if let pandoc = pandocPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let r = try runProcess(pandoc, [input.path, "-f", "gfm", "-o", output.path,
                                            "--resource-path", input.deletingLastPathComponent().path])
            if r.status == 0, FileManager.default.fileExists(atPath: output.path) { return "Converted with Pandoc." }
        }
        let md = try readText(input)
        try DocxWriter.write(markdown: md, baseDirectory: input.deletingLastPathComponent(), to: output)
        return ""
    }
}

/// Prints an HTML file to a paginated PDF with an off-screen WKWebView.
final class WebPrinter: NSObject, WKNavigationDelegate {
    private var loaded = false
    private var failure: Error?

    static func printToPDF(_ html: URL, readAccess: URL, output: URL, paper: NSSize = DocEngine.defaultPaper(),
                           margins: NSEdgeInsets = NSEdgeInsets(top: 54, left: 54, bottom: 54, right: 54)) throws {
        let printer = WebPrinter()
        let config = WKWebViewConfiguration()
        if let rules = offlineRules() { config.userContentController.add(rules) }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: paper.width - margins.left - margins.right, height: paper.height), configuration: config)
        web.navigationDelegate = printer
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        web.loadFileURL(html, allowingReadAccessTo: readAccess)
        guard spinRunLoop(timeout: 60, until: { printer.loaded || printer.failure != nil }) else {
            throw ConformError("The document took too long to render.")
        }
        if let f = printer.failure { throw f }
        // Let images finish decoding.
        var ready = false
        web.callAsyncJavaScript(
            "await Promise.all(Array.from(document.images).map(i => i.decode().catch(() => 0))); return Array.from(document.images).map(i => i.src + ' ' + i.complete + ' ' + i.naturalWidth).join('\\n');",
            arguments: [:], in: nil, in: .page) { result in
                if ProcessInfo.processInfo.environment["CONFORM_DEBUG"] != nil {
                    FileHandle.standardError.write("images: \(result)\n".data(using: .utf8)!)
                }
                ready = true
            }
        _ = spinRunLoop(timeout: 15) { ready }
        _ = spinRunLoop(timeout: 0.3) { false }

        let info = NSPrintInfo(dictionary: [
            .jobDisposition: NSPrintInfo.JobDisposition.save,
            .jobSavingURL: output,
        ])
        info.paperSize = paper
        info.topMargin = margins.top; info.bottomMargin = margins.bottom
        info.leftMargin = margins.left; info.rightMargin = margins.right
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false

        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = web.bounds
        var finished = false
        op.runModal(for: window, delegate: printer, didRun: #selector(WebPrinter.printDone(_:success:contextInfo:)), contextInfo: nil)
        printer.onDone = { finished = true }
        _ = spinRunLoop(timeout: 120) { finished || printer.doneFlag }
        guard FileManager.default.fileExists(atPath: output.path), fileSize(output) > 0 else {
            throw ConformError("The PDF could not be created.")
        }
        _ = window
    }

    /// A content rule that blocks anything not on this Mac, compiled once.
    private static var cachedRules: WKContentRuleList?
    static func offlineRules() -> WKContentRuleList? {
        if let cachedRules { return cachedRules }
        let json = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}]"#
        var done = false
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ConformOffline", encodedContentRuleList: json) { list, _ in
            cachedRules = list
            done = true
        }
        _ = spinRunLoop(timeout: 10) { done }
        return cachedRules
    }

    var onDone: (() -> Void)?
    var doneFlag = false

    @objc func printDone(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        doneFlag = true
        onDone?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = error }
}
