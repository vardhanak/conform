import Foundation
import ImageIO
import CoreGraphics

/// What to do when a converted file would land on a file that already exists.
enum ConflictPolicy {
    case replace    // move the existing item to the Trash
    case keepBoth   // save as "name 2.ext"
    case fail
}

struct JobResult {
    enum Status { case done, skipped, failed }

    let input: URL
    var status: Status = .done
    var outputs: [URL] = []
    var note = ""
    var originalSize = 0

    var ok: Bool { status != .failed }

    /// One line for the result dialog and the command line.
    var summary: String {
        let name = input.lastPathComponent
        switch status {
        case .failed, .skipped:
            return "\(name): \(note)"
        case .done:
            let tail = note.isEmpty ? "" : " " + note
            if outputs.count == 1 {
                let out = outputs[0]
                let size = ByteSize.format(fileSize(out))
                if out.deletingPathExtension().lastPathComponent.hasPrefix(input.deletingPathExtension().lastPathComponent),
                   out.pathExtension.lowercased() == input.pathExtension.lowercased() {
                    return "\(name): \(ByteSize.format(originalSize)) → \(size).\(tail)"
                }
                return "\(name) → \(out.lastPathComponent) (\(size)).\(tail)"
            }
            let total = outputs.reduce(0) { $0 + fileSize($1) }
            let folder = outputs.first?.deletingLastPathComponent().lastPathComponent ?? ""
            return "\(name) → \(outputs.count) files in “\(folder)” (\(ByteSize.format(total))).\(tail)"
        }
    }
}

/// Conversion targets, as shown in the Convert dialog and accepted by `--to`.
enum Target: String, CaseIterable {
    case jpeg, png, heic, tiff, webp, pdf, docx, xlsx, csv, txt, html

    var label: String {
        switch self {
        case .jpeg: return "JPEG Image"
        case .png: return "PNG Image"
        case .heic: return "HEIC Image"
        case .tiff: return "TIFF Image"
        case .webp: return "WebP Image"
        case .pdf: return "PDF Document"
        case .docx: return "Word Document (.docx)"
        case .xlsx: return "Excel Workbook (.xlsx)"
        case .csv: return "CSV (Comma-Separated)"
        case .txt: return "Plain Text"
        case .html: return "Web Page (.html)"
        }
    }

    /// Name used inside sentences.
    var shortName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .webp: return "WebP"
        case .pdf: return "PDF"
        case .docx: return "Word"
        case .xlsx: return "Excel"
        case .csv: return "CSV"
        case .txt: return "plain text"
        case .html: return "HTML"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        default: return rawValue
        }
    }

    init?(name: String) {
        switch name.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "word", "docx": self = .docx
        case "excel", "xlsx": self = .xlsx
        case "text", "txt": self = .txt
        case "htm", "html": self = .html
        case "tif", "tiff": self = .tiff
        default:
            guard let t = Target(rawValue: name.lowercased()) else { return nil }
            self = t
        }
    }

    static func available(for kind: FileKind) -> [Target] {
        switch kind {
        case .image:
            return [.jpeg, .png, .heic, .tiff, .webp, .pdf].filter { t in
                guard let f = ImageFormat(name: t.rawValue) else { return true }
                return f.canWrite
            }
        case .pdf: return [.jpeg, .png, .txt]
        case .document: return [.pdf]
        case .markdown: return [.pdf, .docx, .html]
        case .spreadsheet: return [.xlsx, .csv]
        case .unsupported: return []
        }
    }

    /// Targets for one file, leaving out the format it is already in.
    static func available(for url: URL) -> [Target] {
        let own = ImageFormat(name: url.pathExtension)
        let ext = url.pathExtension.lowercased()
        return available(for: FileKind(url: url)).filter { t in
            if t.fileExtension == ext { return false }
            guard let own, let f = ImageFormat(name: t.rawValue) else { return true }
            return f != own
        }
    }
}

struct Jobs {
    var outDir: URL?
    var engine: DocEngine.Engine = .auto
    var pdfDPI: Double = 150
    var conflict: ConflictPolicy = .fail
    /// Optional minimum size, for forms that ask for a range such as 20 KB – 50 KB. Images only.
    var minimum: Int?

    private func rangeLabel(_ limit: Int) -> String { SizeRange(min: minimum, max: limit).label }

    private var fm: FileManager { .default }

    private func folder(for input: URL) -> URL { outDir ?? input.deletingLastPathComponent() }
    private func base(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }
    private func named(_ input: URL, ext: String, suffix: String = "") -> String {
        safeFileName(stem: base(input), suffix: suffix, ext: ext)
    }

    // MARK: Destinations

    /// The files or folders a conversion will create, so a caller can ask about replacing them first.
    func plannedOutputs(_ inputs: [URL], to target: Target, combine: Bool) -> [URL] {
        var urls: [URL] = []
        let images = inputs.filter { FileKind(url: $0) == .image }
        let combining = target == .pdf && combine && images.count > 1
        if combining { urls.append(folder(for: images[0]).appendingPathComponent(named(images[0], ext: "pdf"))) }
        for input in inputs {
            if combining && FileKind(url: input) == .image { continue }
            guard Target.available(for: input).contains(target) else { continue }
            if FileKind(url: input) == .pdf, target == .jpeg || target == .png, let doc = try? PDFEngine.open(input), doc.pageCount > 1 {
                urls.append(folder(for: input).appendingPathComponent(named(input, ext: "")))
            } else {
                urls.append(folder(for: input).appendingPathComponent(named(input, ext: target.fileExtension)))
            }
        }
        return urls
    }

    /// Moves a finished file (or folder) from the staging area to where the user expects it.
    private func commit(_ staged: URL, to desired: URL, policy: ConflictPolicy, protecting input: URL) throws -> URL {
        var dest = desired
        if fm.fileExists(atPath: dest.path) {
            let isInput = dest.standardizedFileURL.path == input.standardizedFileURL.path
            switch isInput ? .keepBoth : policy {
            case .replace:
                do { try fm.trashItem(at: dest, resultingItemURL: nil) }
                catch { throw ConformError("“\(dest.lastPathComponent)” could not be moved to the Trash, so it was not replaced.") }
            case .keepBoth:
                dest = uniqueURL(desired)
            case .fail:
                throw ConformError("“\(dest.lastPathComponent)” already exists. Use --replace to replace it or --keep-both to keep both files.")
            }
        }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: staged, to: dest)
        return dest
    }

    /// Every result must be within the limit before it is saved.
    private func checkLimit(_ staged: [URL], _ maximum: Int?) throws {
        guard maximum != nil || minimum != nil else { return }
        let limit = maximum ?? Int.max
        for url in staged {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isDir)
            let files = isDir.boolValue
                ? ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                : [url]
            for f in files where fileSize(f) > limit {
                throw ConformError("The result was \(ByteSize.format(fileSize(f))), which is over the \(ByteSize.format(limit)) limit, so it was not saved.")
            }
            if let minimum {
                for f in files where fileSize(f) < minimum {
                    throw ConformError("The result was \(ByteSize.format(fileSize(f))), which is under the \(ByteSize.format(minimum)) minimum, so it was not saved.")
                }
            }
        }
    }

    /// Rejects missing, empty, damaged and locked files before any work starts.
    private func preflight(_ url: URL) throws {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { throw ConformError("The file could not be found.") }
        guard fm.isReadableFile(atPath: url.path) else { throw ConformError("Conform doesn't have permission to read this file.") }
        if !isDir.boolValue && fileSize(url) == 0 { throw ConformError("The file is empty.") }
        switch FileKind(url: url) {
        case .image:
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
                  CGImageSourceGetStatus(src) == .statusComplete
            else { throw ConformError("This image could not be read. It may be damaged or not an image.") }
        case .pdf:
            _ = try PDFEngine.open(url)
        default: break
        }
    }

    // MARK: Reduce

    func reduce(_ inputs: [URL], under limit: Int, batch: Bool? = nil) -> [JobResult] {
        inputs.map { reduceOne($0, under: limit, batch: batch ?? (inputs.count > 1)) }
    }

    func reduceOne(_ url: URL, under limit: Int, batch: Bool = false) -> JobResult {
        var r = JobResult(input: url)
        r.originalSize = fileSize(url)
        let kind = FileKind(url: url)
        if kind != .image && kind != .pdf {
            r.status = batch ? .skipped : .failed
            switch kind {
            case .document, .markdown:
                r.note = batch ? "Skipped. Documents can be reduced by converting them to PDF with a size limit."
                               : "Documents can't be reduced directly. Use Convert, choose PDF, and set a size limit."
            case .spreadsheet:
                r.note = batch ? "Skipped. Spreadsheets can't be reduced."
                               : "Spreadsheets can't be reduced. Conform reduces images and PDF documents."
            default:
                r.note = batch ? "Skipped. This file type is not supported." : "This file type is not supported."
            }
            return r
        }
        do {
            try preflight(url)
            if r.originalSize <= limit && r.originalSize >= (minimum ?? 0) {
                r.status = .skipped
                r.note = minimum == nil
                    ? "Already \(ByteSize.format(r.originalSize)), within the \(ByteSize.format(limit)) limit. No copy was made."
                    : "Already \(ByteSize.format(r.originalSize)), within the \(rangeLabel(limit)) range. No copy was made."
                return r
            }
            if kind == .pdf, let minimum, r.originalSize < minimum {
                throw ConformError("This PDF is \(ByteSize.format(r.originalSize)). PDF documents can't be enlarged to meet a minimum size; only images can.")
            }
            let stage = try temporaryDirectory()
            defer { try? fm.removeItem(at: stage) }
            let suffix = minimum == nil ? " (under \(ByteSize.format(limit)))" : " (\(rangeLabel(limit)))"
            let staged: URL
            if kind == .image {
                let own = ImageFormat(name: url.pathExtension)
                let format = own.flatMap { $0.canWrite ? $0 : nil } ?? .jpeg
                let img = try ImageEngine.load(url)
                let enc = try ImageEngine.fit(img, as: format, under: limit, atLeast: minimum)
                staged = stage.appendingPathComponent(named(url, ext: format.fileExtension, suffix: suffix))
                try enc.data.write(to: staged)
                r.note = imageNotes(url, enc, img, format: format, requested: own)
            } else {
                staged = stage.appendingPathComponent(named(url, ext: "pdf", suffix: suffix))
                r.note = try PDFEngine.shrink(url, under: limit, to: staged)
            }
            try checkLimit([staged], limit)
            r.outputs = [try commit(staged, to: folder(for: url).appendingPathComponent(staged.lastPathComponent),
                                    policy: .keepBoth, protecting: url)]
        } catch {
            r.status = .failed
            r.note = userMessage(error)
        }
        return r
    }

    /// Explains anything about an image result the user might not expect.
    private func imageNotes(_ url: URL, _ enc: EncodedImage, _ img: CGImage, format: ImageFormat, requested: ImageFormat?) -> String {
        var notes = [ImageEngine.describe(enc, original: img)]
        if let requested, requested != format {
            notes.append("Saved as \(format.displayName) because this version of macOS can't save \(requested.displayName) images.")
        }
        if ImageEngine.frameCount(url) > 1 { notes.append("Only the first frame of the animation was kept.") }
        if !format.isLossy && enc.width < img.width {
            notes.append("\(format.displayName) images can only be reduced by lowering their dimensions. To keep more detail, convert to JPEG.")
        }
        return notes.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Convert

    func convert(_ inputs: [URL], to target: Target, under limit: Int?, combine: Bool) -> [JobResult] {
        let batch = inputs.count > 1
        if minimum != nil && ImageFormat(name: target.rawValue) == nil {
            return inputs.map {
                var r = JobResult(input: $0)
                r.status = .failed
                r.note = "A minimum size applies only to images. Choose an image format such as JPEG, or set only a maximum."
                return r
            }
        }
        let images = inputs.filter { FileKind(url: $0) == .image }
        if target == .pdf && combine && images.count > 1 {
            return [combineImages(images, under: limit)]
                + inputs.filter { FileKind(url: $0) != .image }.map { convertOne($0, to: target, under: limit, batch: batch) }
        }
        return inputs.map { convertOne($0, to: target, under: limit, batch: batch) }
    }

    private func combineImages(_ images: [URL], under limit: Int?) -> JobResult {
        var r = JobResult(input: images[0])
        r.originalSize = images.reduce(0) { $0 + fileSize($1) }
        do {
            for image in images {
                do { try preflight(image) }
                catch { throw ConformError("“\(image.lastPathComponent)” could not be added. \(userMessage(error))") }
            }
            let stage = try temporaryDirectory()
            defer { try? fm.removeItem(at: stage) }
            let staged = stage.appendingPathComponent(named(images[0], ext: "pdf"))
            try PDFEngine.fromImages(images, to: staged)
            r.note = "\(images.count) images, one per page."
            if let limit { try shrinkInPlace(staged, limit: limit, result: &r, fromImages: true) }
            try checkLimit([staged], limit)
            r.outputs = [try commit(staged, to: folder(for: images[0]).appendingPathComponent(staged.lastPathComponent),
                                    policy: conflict, protecting: images[0])]
        } catch {
            r.status = .failed
            r.note = userMessage(error)
        }
        return r
    }

    func convertOne(_ url: URL, to target: Target, under limit: Int?, batch: Bool = false) -> JobResult {
        var r = JobResult(input: url)
        r.originalSize = fileSize(url)
        let kind = FileKind(url: url)
        if let own = ImageFormat(name: url.pathExtension), ImageFormat(name: target.rawValue) == own {
            r.status = .skipped
            r.note = batch ? "Skipped. Already a \(own.displayName) image." : "Already a \(own.displayName) image. To make it smaller, use Reduce Size."
            return r
        }
        if kind != .image, url.pathExtension.lowercased() == target.fileExtension {
            r.status = .skipped
            r.note = (batch ? "Skipped. " : "") + "Already \(target == .pdf ? "a PDF document" : "in \(target.shortName) format")."
            return r
        }
        if minimum != nil && ImageFormat(name: target.rawValue) == nil {
            r.status = .failed
            r.note = "A minimum size applies only to images. Choose an image format such as JPEG, or set only a maximum."
            return r
        }
        if kind == .image || kind == .pdf, let f = ImageFormat(name: target.rawValue), !f.canWrite {
            r.status = .failed
            r.note = "This version of macOS can't save \(f.displayName) images."
            return r
        }
        guard Target.available(for: kind).contains(target) else {
            let options = Target.available(for: url).map { $0.shortName }
            if batch {
                r.status = .skipped
                r.note = "Skipped. This file can't be converted to \(target.shortName)."
            } else {
                r.status = .failed
                r.note = options.isEmpty
                    ? "This file type is not supported."
                    : "This file can't be converted to \(target.shortName). It can be converted to \(ListFormatter.localizedString(byJoining: options))."
            }
            return r
        }
        do {
            try preflight(url)
            let stage = try temporaryDirectory()
            defer { try? fm.removeItem(at: stage) }
            let staged = stage.appendingPathComponent(named(url, ext: target.fileExtension))
            var stagedItem = staged

            switch (kind, target) {
            case (.image, .pdf):
                try PDFEngine.fromImages([url], to: staged)
                if ImageEngine.frameCount(url) > 1 { r.note = "Only the first frame of the animation was kept." }
                if let limit { try shrinkInPlace(staged, limit: limit, result: &r, fromImages: true) }

            case (.image, _):
                guard let format = ImageFormat(name: target.rawValue) else { throw ConformError("This format is not supported.") }
                let img = try ImageEngine.load(url)
                if limit != nil || minimum != nil {
                    let enc = try ImageEngine.fit(img, as: format, under: limit ?? Int.max, atLeast: minimum)
                    try enc.data.write(to: staged)
                    r.note = imageNotes(url, enc, img, format: format, requested: format)
                } else {
                    try ImageEngine.encode(img, as: format, quality: 0.9).write(to: staged)
                    if ImageEngine.frameCount(url) > 1 { r.note = "Only the first frame of the animation was kept." }
                }

            case (.pdf, .txt):
                try PDFEngine.toText(url, to: staged)

            case (.pdf, .jpeg), (.pdf, .png):
                let format: ImageFormat = target == .png ? .png : .jpeg
                let doc = try PDFEngine.open(url)
                var dir = stage
                if doc.pageCount > 1 {
                    dir = stage.appendingPathComponent(named(url, ext: ""))
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    stagedItem = dir
                }
                for i in 0..<doc.pageCount {
                    guard let page = doc.page(at: i) else { continue }
                    let img = try PDFEngine.renderPage(page, dpi: pdfDPI)
                    let data = limit != nil || minimum != nil
                        ? try ImageEngine.fit(img, as: format, under: limit ?? Int.max, atLeast: minimum).data
                        : try ImageEngine.encode(img, as: format, quality: 0.9)
                    let name = doc.pageCount > 1
                        ? safeFileName(stem: base(url), suffix: " \(i + 1)", ext: format.fileExtension)
                        : named(url, ext: format.fileExtension)
                    try data.write(to: dir.appendingPathComponent(name))
                }
                if doc.pageCount > 1 { r.note = "\(doc.pageCount) pages at \(Int(pdfDPI)) dpi." }

            case (.document, .pdf):
                r.note = try DocEngine.documentToPDF(url, to: staged, engine: engine)
                if let limit { try shrinkInPlace(staged, limit: limit, result: &r) }

            case (.markdown, .pdf):
                try DocEngine.markdownToPDF(url, to: staged)
                if let limit { try shrinkInPlace(staged, limit: limit, result: &r) }

            case (.markdown, .docx):
                r.note = try DocEngine.markdownToDocx(url, to: staged)

            case (.markdown, .html):
                try DocEngine.markdownToHTMLFile(url, to: staged)

            case (.spreadsheet, .xlsx):
                let table = try SheetEngine.readDelimited(url)
                try SheetEngine.writeXLSX(table, sheetName: base(url), to: staged)

            case (.spreadsheet, .csv) where url.pathExtension.lowercased() == "xlsx":
                let sheets = try SheetEngine.readXLSX(url).filter { !$0.table.isEmpty }
                guard !sheets.isEmpty else { throw ConformError("This workbook contains no data.") }
                if sheets.count == 1 {
                    try SheetEngine.writeCSV(sheets[0].table, to: staged)
                } else {
                    let dir = stage.appendingPathComponent(named(url, ext: ""))
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    for sheet in sheets {
                        let clean = sheet.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                        try SheetEngine.writeCSV(sheet.table, to: dir.appendingPathComponent(
                            safeFileName(stem: base(url), suffix: " - " + clean, ext: "csv")))
                    }
                    stagedItem = dir
                    r.note = "\(sheets.count) sheets, one file each. CSV files hold one sheet."
                }

            case (.spreadsheet, .csv):
                try SheetEngine.writeCSV(try SheetEngine.readDelimited(url), to: staged)

            default:
                throw ConformError("This conversion is not supported.")
            }

            let limitable = ![.docx, .html, .txt, .xlsx, .csv].contains(target)
            if limitable { try checkLimit([stagedItem], limit) }
            let final = try commit(stagedItem, to: folder(for: url).appendingPathComponent(stagedItem.lastPathComponent),
                                   policy: conflict, protecting: url)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: final.path, isDirectory: &isDir), isDir.boolValue {
                r.outputs = ((try? fm.contentsOfDirectory(at: final, includingPropertiesForKeys: nil)) ?? [])
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                r.outputs = [final]
            }
            if let limit, !limitable, let out = r.outputs.first, fileSize(out) > limit {
                r.note = (r.note.isEmpty ? "" : r.note + " ") + (target == .docx
                    ? "Word documents can't be reduced to a size limit. Convert to PDF to apply one."
                    : "The size limit applies only to images and PDF documents.")
            }
        } catch {
            r.status = .failed
            r.note = userMessage(error)
            r.outputs = []
        }
        return r
    }

    /// Replaces a freshly made PDF with a copy within the limit, if it is over.
    private func shrinkInPlace(_ pdf: URL, limit: Int, result r: inout JobResult, fromImages: Bool = false) throws {
        guard fileSize(pdf) > limit else { return }
        let tmp = try temporaryDirectory()
        defer { try? fm.removeItem(at: tmp) }
        let small = tmp.appendingPathComponent("small.pdf")
        var note = try PDFEngine.shrink(pdf, under: limit, to: small)
        if fromImages { note = note.replacingOccurrences(of: " Text is unchanged.", with: "").replacingOccurrences(of: " Text is no longer selectable.", with: "") }
        _ = try fm.replaceItemAt(pdf, withItemAt: small)
        r.note = r.note.isEmpty ? note : r.note + " " + note
    }
}
