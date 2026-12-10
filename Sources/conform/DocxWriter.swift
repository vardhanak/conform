import Foundation
import ImageIO

/// Writes Markdown as a real Word document: heading styles, lists, tables, code, quotes, links and
/// embedded images. The .docx is assembled by hand and zipped with /usr/bin/zip (part of macOS).
enum DocxWriter {
    static func write(markdown: String, baseDirectory: URL, to output: URL) throws {
        let attributed = try Markdown.parse(markdown, baseDirectory: baseDirectory)
        let sink = Sink()
        Markdown.walk(attributed, into: sink)

        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        for dir in ["_rels", "word/_rels", "word/media"] {
            try fm.createDirectory(at: tmp.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        func put(_ path: String, _ s: String) throws {
            try s.write(to: tmp.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try put("[Content_Types].xml", contentTypes)
        try put("_rels/.rels", rootRels)
        try put("word/document.xml", document(sink.body))
        try put("word/styles.xml", styles)
        try put("word/numbering.xml", numbering(sink.orderedNums))
        try put("word/_rels/document.xml.rels", documentRels(sink.rels))
        for (name, data) in sink.media { try data.write(to: tmp.appendingPathComponent("word/media/\(name)")) }

        let zipped = tmp.appendingPathComponent("out.docx")
        let r = try runProcess("/usr/bin/zip", ["-X", "-q", "-r", zipped.path, "[Content_Types].xml", "_rels", "word"], cwd: tmp)
        guard r.status == 0 else { throw ConformError("The Word document could not be packaged.") }
        try fm.moveItem(at: zipped, to: output)
    }

    // MARK: - Building the body

    final class Sink: Markdown.Sink {
        var body = ""
        var rels: [(id: String, type: String, target: String, external: Bool)] = []
        var media: [(String, Data)] = []
        var orderedNums: [(numId: Int, level: Int, start: Int)] = []

        private var path: [Markdown.Intent] = []
        private var para: String?
        private var paraStyle: String?
        private var paraAlign: String?
        private var lists: [(ordered: Bool, numId: Int)] = []
        private var numberedItems = Set<Int>()
        private var headerRow = false
        private var nextId = 1

        private func newRel(_ type: String, _ target: String, external: Bool) -> String {
            let id = "rIdX\(rels.count + 1)"
            rels.append((id, type, target, external))
            return id
        }

        // Paragraphs
        private func startPara(style: String?, align: String? = nil) {
            if para != nil { endPara() }
            para = ""
            paraStyle = style
            paraAlign = align
        }

        private func endPara() {
            guard let content = para else { return }
            var pPr = ""
            let inQuote = path.contains { if case .blockQuote = $0.kind { return true }; return false }
            if let s = paraStyle { pPr += "<w:pStyle w:val=\"\(s)\"/>" }
            else if inQuote { pPr += "<w:pStyle w:val=\"Quote\"/>" }
            // Repeated as direct formatting: some viewers (Quick Look, Pages) skip paragraph-style borders and shading.
            if paraStyle == "Code" { pPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F6F8FA\"/>" }
            else if paraStyle == nil && inQuote { pPr += "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"D1D9E0\"/></w:pBdr>" }
            let inTable = path.contains { if case .table = $0.kind { return true }; return false }
            if !inTable, let item = path.last(where: { if case .listItem = $0.kind { return true }; return false }), let list = lists.last {
                let level = max(0, lists.count - 1)
                if !numberedItems.contains(item.identity) {
                    numberedItems.insert(item.identity)
                    pPr += "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(list.numId)\"/></w:numPr>"
                } else {
                    pPr += "<w:ind w:left=\"\(720 * (level + 1))\"/>"
                }
                if paraStyle == nil { pPr += "<w:spacing w:after=\"40\"/>" }
            }
            if inTable { pPr += "<w:spacing w:before=\"40\" w:after=\"40\"/>" }
            if let a = paraAlign { pPr += "<w:jc w:val=\"\(a)\"/>" }
            body += "<w:p>" + (pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>") + content + "</w:p>"
            para = nil
            paraStyle = nil
            paraAlign = nil
        }

        func open(_ t: Markdown.Intent, next: Markdown.Intent?, parent: Markdown.Intent?, table: Markdown.Intent?) {
            path.append(t)
            switch t.kind {
            case .paragraph: startPara(style: nil)
            case .header(let level): startPara(style: "Heading\(min(level, 6))")
            case .codeBlock: startPara(style: "Code")
            case .orderedList:
                var start = 1
                if case .listItem(let n)? = next?.kind { start = n }
                let id = 2 + orderedNums.count
                orderedNums.append((id, lists.count, start))
                lists.append((true, id))
            case .unorderedList: lists.append((false, 1))
            case .listItem, .blockQuote: break
            case .thematicBreak:
                body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"D1D9E0\"/></w:pBdr></w:pPr></w:p>"
            case .table(let cols):
                if para != nil { endPara() }
                let n = max(cols.count, 1)
                body += "<w:tbl><w:tblPr><w:tblStyle w:val=\"FitTable\"/><w:tblW w:w=\"0\" w:type=\"auto\"/>" + DocxWriter.tableBorders
                    + "<w:tblLook w:val=\"04A0\" w:firstRow=\"1\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"0\" w:noVBand=\"1\"/></w:tblPr><w:tblGrid>"
                    + String(repeating: "<w:gridCol w:w=\"\(9000 / n)\"/>", count: n) + "</w:tblGrid>"
            case .tableHeaderRow:
                headerRow = true
                body += "<w:tr><w:trPr><w:tblHeader/></w:trPr>"
            case .tableRow: body += "<w:tr>"
            case .tableCell(let col):
                let shade = headerRow ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F6F8FA\"/>" : ""
                body += "<w:tc><w:tcPr><w:tcW w:w=\"0\" w:type=\"auto\"/>\(shade)</w:tcPr>"
                let align = Markdown.alignment(table, col).map { $0 == "right" ? "right" : "center" }
                startPara(style: nil, align: align)
            @unknown default: break
            }
        }

        func close(_ t: Markdown.Intent, parent: Markdown.Intent?) {
            switch t.kind {
            case .paragraph, .header, .codeBlock: endPara()
            case .orderedList, .unorderedList: _ = lists.popLast()
            case .table: body += "</w:tbl><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr></w:p>"
            case .tableHeaderRow: headerRow = false; body += "</w:tr>"
            case .tableRow: body += "</w:tr>"
            case .tableCell:
                if para == nil { startPara(style: nil) }
                endPara()
                body += "</w:tc>"
            default: break
            }
            _ = path.popLast()
        }

        func text(_ r: Markdown.Run) {
            if para == nil { startPara(style: nil) }
            if r.inCode {
                var lines = r.text.components(separatedBy: "\n")
                if lines.last == "" { lines.removeLast() }
                para! += lines.map { "<w:r><w:t xml:space=\"preserve\">\(xml($0))</w:t></w:r>" }.joined(separator: "<w:r><w:br/></w:r>")
                return
            }
            if r.inline.contains(.lineBreak) { para! += "<w:r><w:br/></w:r>"; return }
            if r.inline.contains(.softBreak) { para! += "<w:r><w:t xml:space=\"preserve\"> </w:t></w:r>"; return }
            if let img = r.imageURL { para! += image(img, alt: r.text); return }

            var text = r.text.replacingOccurrences(of: "\u{2028}", with: "\n")
            if para!.isEmpty, path.contains(where: { if case .listItem = $0.kind { return true }; return false }) {
                if text.hasPrefix("[ ] ") { text = "☐ " + text.dropFirst(4) }
                else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { text = "☑ " + text.dropFirst(4) }
            }
            var rPr = ""
            if r.link != nil { rPr += "<w:rStyle w:val=\"Hyperlink\"/>" }
            else if r.inline.contains(.code) { rPr += "<w:rStyle w:val=\"InlineCode\"/>" }
            if r.inline.contains(.stronglyEmphasized) || headerRow { rPr += "<w:b/>" }
            if r.inline.contains(.emphasized) { rPr += "<w:i/>" }
            if r.inline.contains(.strikethrough) { rPr += "<w:strike/>" }
            let runs = text.components(separatedBy: "\n").map {
                "<w:r>" + (rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>") + "<w:t xml:space=\"preserve\">\(xml($0))</w:t></w:r>"
            }.joined(separator: "<w:r><w:br/></w:r>")
            if let link = r.link {
                let id = newRel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink", link.absoluteString, external: true)
                para! += "<w:hyperlink r:id=\"\(id)\">\(runs)</w:hyperlink>"
            } else {
                para! += runs
            }
        }

        private func image(_ url: URL, alt: String) -> String {
            let fallback = "<w:r><w:t xml:space=\"preserve\">[\(xml(alt.isEmpty ? url.lastPathComponent : alt))]</w:t></w:r>"
            guard url.isFileURL, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int
            else { return fallback }
            var ext = url.pathExtension.lowercased()
            var data: Data
            if ["png", "jpg", "jpeg", "gif"].contains(ext), let d = try? Data(contentsOf: url),
               ((props[kCGImagePropertyOrientation] as? Int) ?? 1) == 1 {
                data = d
            } else {
                guard let img = try? ImageEngine.load(url),
                      let d = try? ImageEngine.encode(img, as: ImageEngine.hasAlpha(img) ? .png : .jpeg, quality: 0.88) else { return fallback }
                data = d
                ext = ImageEngine.hasAlpha(img) ? "png" : "jpg"
                w = img.width; h = img.height
            }
            if ext == "jpeg" { ext = "jpg" }
            let n = media.count + 1
            let name = "image\(n).\(ext)"
            media.append((name, data))
            let rid = newRel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", "media/\(name)", external: false)
            // 96 px per inch; at most 6 inches wide and 8 tall.
            var cx = Double(w) * 9525, cy = Double(h) * 9525
            let maxW = 5_486_400.0, maxH = 7_315_200.0
            let s = min(1, maxW / cx, maxH / cy)
            cx *= s; cy *= s
            let id = nextId; nextId += 1
            return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(Int(cx))" cy="\(Int(cy))"/>\
            <wp:docPr id="\(id)" name="Picture \(id)" descr="\(xml(alt))"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>\
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>\
            <pic:nvPicPr><pic:cNvPr id="\(id)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(rid)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
            <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(Int(cx))" cy="\(Int(cy))"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
            </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
            """
        }
    }

    static let tableBorders = "<w:tblBorders>" + ["top", "left", "bottom", "right", "insideH", "insideV"].map {
        "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"D1D9E0\"/>"
    }.joined() + "</w:tblBorders><w:tblCellMar><w:left w:w=\"110\" w:type=\"dxa\"/><w:right w:w=\"110\" w:type=\"dxa\"/></w:tblCellMar>"

    static func xml(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t": out += "    "
            default:
                if u.value < 0x20 { continue }   // XML 1.0 forbids most control characters
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    // MARK: - Package parts

    static func document(_ body: String) -> String {
        let letter = Locale.current.measurementSystem == .us
        let (w, h) = letter ? (12240, 15840) : (11906, 16838)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
        <w:body>\(body)<w:sectPr><w:pgSz w:w="\(w)" w:h="\(h)"/>\
        <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr></w:body>
        </w:document>
        """
    }

    static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Default Extension="png" ContentType="image/png"/>
    <Default Extension="jpg" ContentType="image/jpeg"/>
    <Default Extension="gif" ContentType="image/gif"/>
    <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
    <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
    <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
    </Types>
    """

    static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """

    static func documentRels(_ rels: [(id: String, type: String, target: String, external: Bool)]) -> String {
        var s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        <Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>

        """
        for r in rels {
            s += "<Relationship Id=\"\(r.id)\" Type=\"\(r.type)\" Target=\"\(xml(r.target))\"\(r.external ? " TargetMode=\"External\"" : "")/>\n"
        }
        return s + "</Relationships>"
    }

    static func numbering(_ ordered: [(numId: Int, level: Int, start: Int)]) -> String {
        let bullets = ["•", "◦", "▪"]
        var s = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>
        """
        for l in 0..<9 {
            s += "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"bullet\"/><w:lvlText w:val=\"\(bullets[l % 3])\"/><w:lvlJc w:val=\"left\"/>"
                + "<w:pPr><w:ind w:left=\"\(720 * (l + 1))\" w:hanging=\"360\"/></w:pPr></w:lvl>"
        }
        s += "</w:abstractNum>\n<w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
        let formats = ["decimal", "lowerLetter", "lowerRoman"]
        for l in 0..<9 {
            s += "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(formats[l % 3])\"/><w:lvlText w:val=\"%\(l + 1).\"/><w:lvlJc w:val=\"left\"/>"
                + "<w:pPr><w:ind w:left=\"\(720 * (l + 1))\" w:hanging=\"360\"/></w:pPr></w:lvl>"
        }
        s += "</w:abstractNum>\n<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>\n"
        for o in ordered {
            s += "<w:num w:numId=\"\(o.numId)\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"\(o.level)\"><w:startOverride w:val=\"\(o.start)\"/></w:lvlOverride></w:num>\n"
        }
        return s + "</w:numbering>"
    }

    static let styles: String = {
        func heading(_ n: Int, _ size: Int, _ before: Int) -> String {
            """
            <w:style w:type="paragraph" w:styleId="Heading\(n)"><w:name w:val="heading \(n)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="\(before)" w:after="80"/><w:outlineLvl w:val="\(n - 1)"/></w:pPr>\
            <w:rPr><w:b/><w:color w:val="1F2328"/><w:sz w:val="\(size)"/><w:szCs w:val="\(size)"/></w:rPr></w:style>
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/>\
        <w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="en-US"/></w:rPr></w:rPrDefault>\
        <w:pPrDefault><w:pPr><w:spacing w:after="140" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/>\
        <w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:style>
        \(heading(1, 40, 360))\(heading(2, 32, 300))\(heading(3, 28, 240))\(heading(4, 24, 200))\(heading(5, 22, 200))\(heading(6, 22, 200))
        <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/>\
        <w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="D1D9E0"/></w:pBdr><w:ind w:left="240"/></w:pPr>\
        <w:rPr><w:color w:val="59636E"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/>\
        <w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F6F8FA"/><w:spacing w:after="160" w:line="240" w:lineRule="auto"/><w:ind w:left="120" w:right="120"/></w:pPr>\
        <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Consolas"/><w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:style>
        <w:style w:type="character" w:styleId="InlineCode"><w:name w:val="Inline Code"/>\
        <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Consolas"/><w:sz w:val="19"/><w:shd w:val="clear" w:color="auto" w:fill="EFF2F5"/></w:rPr></w:style>
        <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0969DA"/><w:u w:val="single"/></w:rPr></w:style>
        <w:style w:type="table" w:styleId="FitTable"><w:name w:val="Fit Table"/><w:tblPr><w:tblBorders>\
        <w:top w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/><w:left w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/>\
        <w:bottom w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/><w:right w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/>\
        <w:insideH w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="D1D9E0"/>\
        </w:tblBorders><w:tblCellMar><w:left w:w="110" w:type="dxa"/><w:right w:w="110" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>
        </w:styles>
        """
    }()
}
