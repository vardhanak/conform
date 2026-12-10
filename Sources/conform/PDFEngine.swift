import Foundation
import PDFKit
import Quartz
import CoreGraphics
import ImageIO

enum PDFEngine {
    static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = quietly({ PDFDocument(url: url) }) else {
            throw ConformError("This PDF could not be opened. It may be damaged or not a PDF.")
        }
        if doc.isLocked { throw ConformError("This PDF is password-protected. Remove the password and try again.") }
        return doc
    }

    // MARK: Shrink

    /// One rung of the compression ladder: image resolution (dpi) and JPEG quality.
    struct Step { let dpi: Double; let quality: Double }

    static let ladder: [Step] = [
        Step(dpi: 300, quality: 0.85), Step(dpi: 220, quality: 0.8), Step(dpi: 200, quality: 0.75),
        Step(dpi: 150, quality: 0.7), Step(dpi: 130, quality: 0.6), Step(dpi: 110, quality: 0.55),
        Step(dpi: 96, quality: 0.5), Step(dpi: 80, quality: 0.42), Step(dpi: 72, quality: 0.35),
        Step(dpi: 60, quality: 0.3), Step(dpi: 50, quality: 0.25),
    ]

    /// Writes a copy of the PDF that is at or under `limit`.
    /// Text and vector graphics stay sharp; only the pictures inside are recompressed.
    /// As a last resort the pages are turned into images (reported in the note).
    static func shrink(_ input: URL, under limit: Int, to output: URL) throws -> String {
        let doc = try open(input)
        let pageCount = doc.pageCount
        let tmp = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }

        func attempt(_ name: String, _ make: (URL) throws -> Bool) rethrows -> URL? {
            let url = tmp.appendingPathComponent(name + ".pdf")
            guard try make(url), FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let check = PDFDocument(url: url), check.pageCount == pageCount else { return nil }
            return url
        }

        // 1. Plain re-save (drops unused objects; often enough for bloated exports).
        if let u = attempt("resave", { doc.write(to: $0) }), fileSize(u) <= limit {
            try finish(u, output); return "Optimized without reducing quality."
        }

        // 2. Recompress the pictures, best quality first. Binary search over the ladder.
        var lo = 0, hi = ladder.count - 1, found: (URL, Step)? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            let step = ladder[mid]
            if let u = try attempt("q\(mid)", { try applyFilter(doc, step: step, to: $0) }), fileSize(u) <= limit {
                found = (u, step); hi = mid - 1
            } else {
                lo = mid + 1
            }
        }
        if let (u, step) = found {
            try finish(u, output)
            return "Images compressed to \(Int(step.dpi)) dpi. Text is unchanged."
        }

        // 3. Last resort: rasterize every page.
        let rasterLadder: [Step] = [
            Step(dpi: 150, quality: 0.75), Step(dpi: 130, quality: 0.65), Step(dpi: 110, quality: 0.6),
            Step(dpi: 96, quality: 0.5), Step(dpi: 80, quality: 0.45), Step(dpi: 72, quality: 0.4),
            Step(dpi: 60, quality: 0.35), Step(dpi: 50, quality: 0.3), Step(dpi: 40, quality: 0.25),
        ]
        lo = 0; hi = rasterLadder.count - 1; found = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            let step = rasterLadder[mid]
            if let u = try attempt("r\(mid)", { try rasterize(doc, step: step, to: $0); return true }), fileSize(u) <= limit {
                found = (u, step); hi = mid - 1
            } else {
                lo = mid + 1
            }
        }
        if let (u, step) = found {
            try finish(u, output)
            return "Pages converted to images at \(Int(step.dpi)) dpi. Text is no longer selectable."
        }
        throw ConformError("This PDF cannot be reduced below \(ByteSize.format(limit)) and remain readable. Choose a larger size or split the document.")
    }

    private static func finish(_ tmpURL: URL, _ output: URL) throws {
        try FileManager.default.copyItem(at: tmpURL, to: output)
    }

    /// Uses the same Quartz filter machinery as Preview's "Reduce File Size", with our own settings.
    static func applyFilter(_ doc: PDFDocument, step: Step, to url: URL) throws -> Bool {
        let props: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "Conform",
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": step.quality,
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": step.dpi,
                            "ImageScaleInterpolate": true,
                            "ImageScaleAmount": 0.0,
                            "ImageSizeMax": 0,
                            "ImageSizeMin": 0,
                        ],
                    ],
                ],
            ],
        ]
        guard let filter = QuartzFilter(properties: props) else { throw ConformError("PDF compression is unavailable on this Mac.") }
        return doc.write(to: url, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
    }

    static func rasterize(_ doc: PDFDocument, step: Step, to url: URL) throws {
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, nil) else { throw ConformError("The PDF could not be created.") }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let img = try renderPage(page, dpi: step.dpi)
            let jpeg = try ImageEngine.encode(img, as: .jpeg, quality: step.quality)
            guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let jpegImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            var media = CGRect(origin: .zero, size: displaySize(page, box: box))
            ctx.beginPage(mediaBox: &media)
            ctx.draw(jpegImage, in: media)
            ctx.endPage()
        }
        ctx.closePDF()
    }

    private static func displaySize(_ page: PDFPage, box: CGRect) -> CGSize {
        page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// Renders a page (rotation applied) on white at the given resolution.
    static func renderPage(_ page: PDFPage, dpi: Double) throws -> CGImage {
        let box = page.bounds(for: .mediaBox)
        let size = displaySize(page, box: box)
        let scale = dpi / 72.0
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConformError("There is not enough memory to process this page.") }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ConformError("A page could not be rendered.") }
        return img
    }

    // MARK: Convert

    static func toText(_ input: URL, to output: URL) throws {
        let doc = try open(input)
        let text = doc.string ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ConformError("This PDF contains no text. It may be a scanned document.")
        }
        try text.write(to: output, atomically: true, encoding: .utf8)
    }

    /// Builds a PDF from images, one page per image. Pages are A4/Letter width, height follows the photo.
    static func fromImages(_ inputs: [URL], to output: URL, jpegQuality: Double = 0.85) throws {
        guard let ctx = CGContext(output as CFURL, mediaBox: nil, nil) else { throw ConformError("The PDF could not be created.") }
        let pageWidth: CGFloat = Locale.current.measurementSystem == .us ? 612 : 595
        for url in inputs {
            let img = try ImageEngine.load(url)
            // Embed as JPEG (PNG with transparency stays lossless) so the PDF stays small.
            let embedded: CGImage
            if ImageEngine.hasAlpha(img) {
                embedded = img
            } else {
                let data = try ImageEngine.encode(img, as: .jpeg, quality: jpegQuality)
                guard let s = CGImageSourceCreateWithData(data as CFData, nil),
                      let j = CGImageSourceCreateImageAtIndex(s, 0, nil) else { throw ConformError("The image could not be saved.") }
                embedded = j
            }
            let h = pageWidth * CGFloat(img.height) / CGFloat(max(img.width, 1))
            var media = CGRect(x: 0, y: 0, width: pageWidth, height: h)
            ctx.beginPage(mediaBox: &media)
            ctx.interpolationQuality = .high
            ctx.draw(embedded, in: media)
            ctx.endPage()
        }
        ctx.closePDF()
    }
}
