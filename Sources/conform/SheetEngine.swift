import Foundation

/// CSV and TSV ↔ Excel (.xlsx), without Excel. Workbooks are written and read directly
/// (they are zipped XML); /usr/bin/zip and /usr/bin/unzip, part of macOS, do the packing.
enum SheetEngine {
    typealias Table = [[String]]

    static let maxRows = 1_048_576
    static let maxColumns = 16_384
    static let maxCellLength = 32_767

    // MARK: CSV

    /// Reads a CSV or TSV file. The delimiter is detected for .csv (comma, semicolon or tab).
    static func readDelimited(_ url: URL) throws -> Table {
        let text = try readText(url)
        let delimiter: Character = url.pathExtension.lowercased() == "tsv" ? "\t" : detectDelimiter(text)
        return parseDelimited(text, delimiter: delimiter)
    }

    static func detectDelimiter(_ text: String) -> Character {
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        var lines = 0
        for ch in text {
            if ch == "\"" { inQuotes.toggle() }
            else if !inQuotes {
                if ch == "\n" { lines += 1; if lines >= 20 { break } }
                else if counts[ch] != nil { counts[ch]! += 1 }
            }
        }
        let best = counts.max { a, b in a.value < b.value || (a.value == b.value && a.key != ",") }!
        return best.value == 0 ? "," : best.key
    }

    /// RFC 4180 parsing: quoted fields, doubled quotes, and line breaks inside quotes.
    static func parseDelimited(_ text: String, delimiter: Character) -> Table {
        var rows: Table = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text.unicodeScalars.lazy.map(Character.init))
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 }
                    else { inQuotes = false }
                } else {
                    field.append(c)
                }
            } else if c == "\"" && field.isEmpty {
                inQuotes = true
            } else if c == delimiter {
                row.append(field); field = ""
            } else if c == "\r" || c == "\n" || c == "\r\n" {
                if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        // Drop trailing blank lines.
        while let last = rows.last, last.allSatisfy({ $0.isEmpty }) { rows.removeLast() }
        return rows
    }

    /// Writes CSV the way Excel's "CSV UTF-8" does: UTF-8 with a byte-order mark and CRLF line ends,
    /// so Excel shows accented and non-Latin text correctly.
    static func writeCSV(_ table: Table, to url: URL, delimiter: Character = ",") throws {
        var out = "\u{FEFF}"
        for row in table {
            out += row.map { field -> String in
                let needsQuotes = field.contains(delimiter) || field.contains("\"") || field.contains("\n") || field.contains("\r")
                    || field.first == " " || field.last == " "
                return needsQuotes ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
            }.joined(separator: String(delimiter))
            out += "\r\n"
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Writing .xlsx

    static func writeXLSX(_ table: Table, sheetName: String, to output: URL) throws {
        guard !table.isEmpty else { throw ConformError("The file contains no data.") }
        if table.count > maxRows {
            throw ConformError("This file has \(table.count.formatted()) rows. Excel allows at most \(maxRows.formatted()).")
        }
        let width = table.map(\.count).max() ?? 0
        if width > maxColumns {
            throw ConformError("This file has \(width.formatted()) columns. Excel allows at most \(maxColumns.formatted()).")
        }

        // Column widths from the longest value in each column (first 2,000 rows), as Excel would autofit.
        var widths = [Int](repeating: 8, count: width)
        for row in table.prefix(2000) {
            for (c, v) in row.enumerated() {
                let longest = v.components(separatedBy: "\n").map { $0.count }.max() ?? 0
                widths[c] = min(60, max(widths[c], longest + 2))
            }
        }

        var sheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        """
        if table.count > 1 {
            sheet += #"<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>"#
        }
        if width > 0 {
            sheet += "<cols>" + widths.enumerated().map { #"<col min="\#($0.offset + 1)" max="\#($0.offset + 1)" width="\#($0.element)" customWidth="1"/>"# }.joined() + "</cols>"
        }
        sheet += "<sheetData>"
        var cells = ""
        cells.reserveCapacity(table.count * width * 24)
        for (r, row) in table.enumerated() {
            cells += #"<row r="\#(r + 1)">"#
            for (c, value) in row.enumerated() where !value.isEmpty {
                let ref = columnName(c) + String(r + 1)
                let style = r == 0 && table.count > 1 ? #" s="1""# : ""
                if r > 0, isNumber(value) {
                    cells += #"<c r="\#(ref)"\#(style)><v>\#(value)</v></c>"#
                } else {
                    let text = value.count > maxCellLength ? String(value.prefix(maxCellLength)) : value
                    cells += #"<c r="\#(ref)" t="inlineStr"\#(style)><is><t xml:space="preserve">\#(xml(text))</t></is></c>"#
                }
            }
            cells += "</row>"
        }
        sheet += cells + "</sheetData></worksheet>"

        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        func put(_ path: String, _ s: String) throws {
            let url = tmp.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: url, atomically: true, encoding: .utf8)
        }
        try put("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
        """)
        try put("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        try put("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="\(xml(safeSheetName(sheetName)))" sheetId="1" r:id="rId1"/></sheets></workbook>
        """)
        try put("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """)
        // Style 1: bold header row.
        try put("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="12"/><name val="Calibri"/><family val="2"/></font><font><b/><sz val="12"/><name val="Calibri"/><family val="2"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """)
        try put("xl/worksheets/sheet1.xml", sheet)
        let zipped = tmp.appendingPathComponent("out.xlsx")
        let r = try runProcess("/usr/bin/zip", ["-X", "-q", "-r", zipped.path, "[Content_Types].xml", "_rels", "xl"], cwd: tmp)
        guard r.status == 0 else { throw ConformError("The Excel file could not be created.") }
        try FileManager.default.moveItem(at: zipped, to: output)
    }

    /// Plain decimal numbers become numeric cells. Values that only look numeric — leading zeros
    /// (postal codes, IDs), more than 15 digits (card and account numbers), a leading + (phone
    /// numbers) — stay text so nothing is lost.
    static func isNumber(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 20 else { return false }
        let pattern = #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?$"#
        guard s.range(of: pattern, options: .regularExpression) != nil else { return false }
        return s.filter(\.isNumber).count <= 15
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1, name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    static func columnIndex(_ ref: String) -> Int {
        var n = 0
        for u in ref.unicodeScalars {
            guard u.value >= 65 && u.value <= 90 else { break }
            n = n * 26 + Int(u.value - 64)
        }
        return n - 1
    }

    static func safeSheetName(_ name: String) -> String {
        var s = String(name.map { "[]:*?/\\".contains($0) ? "_" : $0 })
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "' "))
        if s.isEmpty { s = "Sheet1" }
        return String(s.prefix(31))
    }

    /// Escapes text for XML and removes characters XML does not allow.
    static func xml(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                let v = u.value
                if v == 0x9 || v == 0xA || v == 0xD || (v >= 0x20 && v != 0xFFFE && v != 0xFFFF) { out.unicodeScalars.append(u) }
            }
        }
        return out
    }

    // MARK: Reading .xlsx

    struct Sheet { let name: String; let table: Table }

    static func readXLSX(_ url: URL) throws -> [Sheet] {
        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = try runProcess("/usr/bin/unzip", ["-qq", "-o", url.path, "-d", tmp.path])
        let workbook = tmp.appendingPathComponent("xl/workbook.xml")
        guard r.status == 0, FileManager.default.fileExists(atPath: workbook.path) else {
            if let head = try? FileHandle(forReadingFrom: url).read(upToCount: 8), head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
                throw ConformError("This Excel file is password-protected or in the older .xls format. Open it in Excel or Numbers and save it as .xlsx without a password.")
            }
            throw ConformError("This Excel file could not be read. It may be damaged.")
        }

        // Workbook: sheet names, their parts, and whether dates count from 1904.
        let wb = WorkbookParser()
        try wb.parse(workbook)
        var targets: [String: String] = [:]
        let rels = RelsParser()
        try? rels.parse(tmp.appendingPathComponent("xl/_rels/workbook.xml.rels"))
        targets = rels.targets

        let shared = SharedStringsParser()
        try? shared.parse(tmp.appendingPathComponent("xl/sharedStrings.xml"))
        let styles = StylesParser()
        try? styles.parse(tmp.appendingPathComponent("xl/styles.xml"))

        var sheets: [Sheet] = []
        for (name, rid) in wb.sheets {
            guard var target = targets[rid] else { continue }
            if target.hasPrefix("/") { target.removeFirst() } else { target = "xl/" + target }
            let sp = SheetParser(shared: shared.strings, dateStyles: styles.dateStyles, date1904: wb.date1904)
            try sp.parse(tmp.appendingPathComponent(target))
            sheets.append(Sheet(name: name, table: sp.table))
        }
        if sheets.isEmpty { throw ConformError("This Excel file contains no worksheets.") }
        return sheets
    }

    class Parser: NSObject, XMLParserDelegate {
        func parse(_ url: URL) throws {
            guard let p = XMLParser(contentsOf: url) else { throw ConformError("This Excel file could not be read. It may be damaged.") }
            p.delegate = self
            guard p.parse() else { throw ConformError("This Excel file could not be read. It may be damaged.") }
        }
    }

    private final class WorkbookParser: Parser {
        var sheets: [(String, String)] = []
        var date1904 = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if name == "sheet", let n = a["name"], let id = a["r:id"] ?? a.first(where: { $0.key.hasSuffix(":id") })?.value {
                sheets.append((n, id))
            } else if name == "workbookPr", let v = a["date1904"] {
                date1904 = v == "1" || v == "true"
            }
        }
    }

    private final class RelsParser: Parser {
        var targets: [String: String] = [:]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if name == "Relationship", let id = a["Id"], let t = a["Target"] { targets[id] = t }
        }
    }

    private final class SharedStringsParser: Parser {
        var strings: [String] = []
        private var current = ""
        private var inT = false, inPhonetic = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "si": current = ""
            case "t": inT = true
            case "rPh": inPhonetic = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { if inT && !inPhonetic { current += s } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "si": strings.append(current)
            case "t": inT = false
            case "rPh": inPhonetic = false
            default: break
            }
        }
    }

    /// Finds which cell styles display dates or times, so their serial numbers can be shown as dates.
    final class StylesParser: Parser {
        enum Kind { case date, time, dateTime }
        var dateStyles: [Int: Kind] = [:]
        private var customFormats: [Int: String] = [:]
        private var inCellXfs = false
        private var xfIndex = 0

        static func kind(_ id: Int, _ code: String?) -> Kind? {
            switch id {
            case 14...17, 27...31, 34...36, 50...58: return .date
            case 18...21, 45...47: return .time
            case 22: return .dateTime
            default: break
            }
            guard let code else { return nil }
            // Ignore quoted text, escaped characters and colour/condition sections.
            let cleaned = code.replacingOccurrences(of: #""[^"]*"|\\.|\[[^\]]*\]"#, with: "", options: .regularExpression).lowercased()
            let hasDate = cleaned.contains("y") || cleaned.contains("d") || (cleaned.contains("m") && !cleaned.contains("h") && !cleaned.contains("s"))
            let hasTime = cleaned.contains("h") || cleaned.contains("s")
            if hasDate && hasTime { return .dateTime }
            if hasDate { return .date }
            if hasTime { return .time }
            return nil
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if name == "numFmt", let id = a["numFmtId"].flatMap(Int.init), let code = a["formatCode"] {
                customFormats[id] = code
            } else if name == "cellXfs" {
                inCellXfs = true; xfIndex = 0
            } else if name == "xf" && inCellXfs {
                let id = a["numFmtId"].flatMap(Int.init) ?? 0
                if let k = StylesParser.kind(id, customFormats[id]) { dateStyles[xfIndex] = k }
                xfIndex += 1
            }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "cellXfs" { inCellXfs = false }
        }
    }

    private final class SheetParser: Parser {
        let shared: [String]
        let dateStyles: [Int: StylesParser.Kind]
        let date1904: Bool
        var table: Table = []

        private var row: [String] = []
        private var rowIndex = -1
        private var col = 0
        private var type = ""
        private var style = 0
        private var value = ""
        private var inValue = false, inInline = false, inPhonetic = false

        init(shared: [String], dateStyles: [Int: StylesParser.Kind], date1904: Bool) {
            self.shared = shared; self.dateStyles = dateStyles; self.date1904 = date1904
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch name {
            case "row":
                let r = (a["r"].flatMap(Int.init) ?? (rowIndex + 2)) - 1
                while table.count < r { table.append([]) }   // empty rows in between
                rowIndex = r
                row = []
            case "c":
                col = a["r"].map { SheetEngine.columnIndex($0) } ?? row.count
                type = a["t"] ?? "n"
                style = a["s"].flatMap(Int.init) ?? 0
                value = ""
            case "v": inValue = true
            case "is": inInline = true
            case "t" where inInline: inValue = true
            case "rPh": inPhonetic = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters s: String) { if inValue && !inPhonetic { value += s } }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "v", "t": inValue = false
            case "is": inInline = false
            case "rPh": inPhonetic = false
            case "c":
                while row.count < col { row.append("") }
                row.append(display())
            case "row":
                while let last = row.last, last.isEmpty { row.removeLast() }
                table.append(row)
            case "sheetData":
                while let last = table.last, last.allSatisfy({ $0.isEmpty }) { table.removeLast() }
            default: break
            }
        }

        private func display() -> String {
            switch type {
            case "s": return Int(value).flatMap { $0 < shared.count ? shared[$0] : nil } ?? ""
            case "b": return value == "1" ? "TRUE" : "FALSE"
            case "inlineStr", "str", "e": return value
            default:
                guard let number = Double(value) else { return value }
                if let kind = dateStyles[style] { return SheetEngine.formatDate(number, kind: kind, date1904: date1904) }
                return SheetEngine.formatNumber(number)
            }
        }
    }

    /// Numbers as Excel shows them in its formula bar: up to 15 significant digits, no exponent
    /// for ordinary values.
    static func formatNumber(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        var s = String(format: "%.15g", n)
        if s.contains("e") { return s.uppercased() }
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    private static let dateFormatters: [StylesParser.Kind: DateFormatter] = {
        func f(_ format: String) -> DateFormatter {
            let d = DateFormatter()
            d.locale = Locale(identifier: "en_US_POSIX")
            d.timeZone = TimeZone(identifier: "UTC")
            d.dateFormat = format
            return d
        }
        return [.date: f("yyyy-MM-dd"), .time: f("HH:mm:ss"), .dateTime: f("yyyy-MM-dd HH:mm:ss")]
    }()

    /// Excel stores dates as days since 1899-12-30 (or 1904-01-01). Written as ISO 8601, which
    /// every spreadsheet reads back as a date.
    static func formatDate(_ serial: Double, kind: StylesParser.Kind, date1904: Bool) -> String {
        let epoch = date1904 ? -2_082_844_800.0 : -2_209_161_600.0   // 1904-01-01, 1899-12-30 (UTC)
        let seconds = (serial * 86_400).rounded()
        let date = Date(timeIntervalSince1970: epoch + seconds)
        var k = kind
        if k == .date && serial != serial.rounded(.down) { k = .dateTime }
        return dateFormatters[k]!.string(from: date)
    }
}
