import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ImageFormat: String, CaseIterable {
    case jpeg, png, heic, tiff, webp, gif, bmp

    init?(name: String) {
        switch name.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "png": self = .png
        case "heic", "heif": self = .heic
        case "tif", "tiff": self = .tiff
        case "webp": self = .webp
        case "gif": self = .gif
        case "bmp": self = .bmp
        default: return nil
        }
    }

    var uti: String {
        switch self {
        case .jpeg: return UTType.jpeg.identifier
        case .png: return UTType.png.identifier
        case .heic: return UTType.heic.identifier
        case .tiff: return UTType.tiff.identifier
        case .webp: return "org.webmproject.webp"
        case .gif: return UTType.gif.identifier
        case .bmp: return UTType.bmp.identifier
        }
    }

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .webp: return "WebP"
        case .gif: return "GIF"
        case .bmp: return "BMP"
        }
    }

    /// Lossy formats are shrunk by quality first, then by resolution.
    var isLossy: Bool { self == .jpeg || self == .heic || self == .webp }

    /// Whether this Mac can write the format (WebP writing depends on the macOS version).
    var canWrite: Bool {
        let types = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return types.contains(uti)
    }

    static var writable: [ImageFormat] { allCases.filter { $0.canWrite && $0 != .gif && $0 != .bmp } }
}

struct EncodedImage {
    let data: Data
    let width: Int
    let height: Int
    let quality: Double?
}

enum ImageEngine {
    /// Loads the first frame with EXIF orientation applied. Metadata (GPS, camera) is dropped on save.
    static func load(_ url: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            throw ConformError("This image could not be read.")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: cappedLongSide(w, h),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ConformError("This image could not be read.") }
        // Decoders often add an alpha channel that is never used; it would bloat PNGs and PDFs.
        return hasAlpha(img) && isOpaque(img) ? flattened(img) : img
    }

    /// Images above 150 megapixels are decoded at a smaller size so memory use stays reasonable.
    static let maxPixels = 150_000_000.0
    static func cappedLongSide(_ w: Int, _ h: Int) -> Int {
        let area = Double(max(w, 1)) * Double(max(h, 1))
        let longSide = Double(max(w, h, 1))
        return area > maxPixels ? Int(longSide * (maxPixels / area).squareRoot()) : Int(longSide)
    }

    /// True when no pixel is transparent (checked on a ≤2048 px copy).
    static func isOpaque(_ img: CGImage) -> Bool {
        let scale = min(1.0, 2048.0 / Double(max(img.width, img.height)))
        let w = max(1, Int(Double(img.width) * scale)), h = max(1, Int(Double(img.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return false }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var i = 3
        while i < w * h * 4 {
            if p[i] < 255 { return false }
            i += 4
        }
        return true
    }

    static func frameCount(_ url: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return CGImageSourceGetCount(src)
    }

    static func hasAlpha(_ img: CGImage) -> Bool {
        switch img.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// Draws the image on white with no alpha (JPEG has no transparency).
    static func flattened(_ img: CGImage) -> CGImage {
        guard hasAlpha(img) else { return img }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage() ?? img
    }

    static func resized(_ img: CGImage, scale: Double) -> CGImage {
        let w = max(1, Int((Double(img.width) * scale).rounded()))
        let h = max(1, Int((Double(img.height) * scale).rounded()))
        let alpha = hasAlpha(img)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: info)
        else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }

    static func encode(_ img: CGImage, as format: ImageFormat, quality: Double?) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.uti as CFString, 1, nil) else {
            throw ConformError("This version of macOS cannot save \(format.displayName) files.")
        }
        var props: [CFString: Any] = [:]
        if let q = quality, format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = q }
        let source = format == .jpeg || format == .bmp ? flattened(img) : img
        CGImageDestinationAddImage(dest, source, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConformError("The image could not be saved as \(format.displayName).") }
        return data as Data
    }

    /// Encodes the image as large and as good as possible while staying at or under `limit` bytes.
    /// Encodes the image within a size range. Above the range it is reduced as usual (highest
    /// quality that fits). Below it, quality is raised first; only if that is not enough are pixels
    /// added, so the file grows through real image data rather than padding.
    static func fit(_ original: CGImage, as format: ImageFormat, under limit: Int, atLeast minimum: Int?) throws -> EncodedImage {
        guard let minimum else { return try fit(original, as: format, under: limit) }
        let narrow = ConformError("This range is too narrow for this image as \(format.displayName). Widen the range.")

        // At full size: the best quality that stays under the maximum.
        if let reduced = try? fit(original, as: format, under: limit) {
            if reduced.data.count >= minimum { return reduced }
            // Reducing overshot below the minimum: the range is narrower than one quality step.
            if reduced.width != original.width { throw narrow }
        }

        // Even the best quality at full size is below the minimum.
        if format.isLossy {
            let top = try encode(original, as: format, quality: 1.0)
            if top.count >= minimum {
                // Highest quality between 0.92 and 1.0 that stays under the maximum.
                if top.count <= limit { return EncodedImage(data: top, width: original.width, height: original.height, quality: 1.0) }
                var lo = 0.92, hi = 1.0, best: (Data, Double)? = nil
                for _ in 0..<8 {
                    let mid = (lo + hi) / 2
                    let d = try encode(original, as: format, quality: mid)
                    if d.count > limit { hi = mid } else { lo = mid; if d.count >= minimum { best = (d, mid) } }
                }
                if let best { return EncodedImage(data: best.0, width: original.width, height: original.height, quality: best.1) }
                throw narrow
            }
        }

        // Add pixels: binary search on the scale factor for a file inside the range.
        let quality: Double? = format.isLossy ? 0.92 : nil
        let area = Double(original.width) * Double(original.height)
        let maxScale = min(8.0, (maxPixels / area).squareRoot(), 12_000.0 / Double(max(original.width, original.height)))
        guard maxScale > 1.01 else { throw ConformError("This image is too large to be enlarged to \(ByteSize.format(minimum)).") }
        let biggest = resized(original, scale: maxScale)
        let biggestData = try encode(biggest, as: format, quality: quality)
        if biggestData.count < minimum {
            throw ConformError("This image is too small to be enlarged to \(ByteSize.format(minimum)). Use a larger original or lower the minimum.")
        }
        var lo = 1.0, hi = maxScale
        if biggestData.count <= limit {
            // Smallest enlargement that reaches the minimum.
            var best = EncodedImage(data: biggestData, width: biggest.width, height: biggest.height, quality: quality)
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                let img = resized(original, scale: mid)
                let d = try encode(img, as: format, quality: quality)
                if d.count < minimum { lo = mid } else { hi = mid; if d.count <= limit { best = EncodedImage(data: d, width: img.width, height: img.height, quality: quality) } }
            }
            return best
        }
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            let img = resized(original, scale: mid)
            let d = try encode(img, as: format, quality: quality)
            if d.count < minimum { lo = mid } else if d.count > limit { hi = mid }
            else { return EncodedImage(data: d, width: img.width, height: img.height, quality: quality) }
        }
        throw narrow
    }

    static func fit(_ original: CGImage, as format: ImageFormat, under limit: Int) throws -> EncodedImage {
        var img = original
        for _ in 0..<24 {
            if format.isLossy {
                let longSide = max(img.width, img.height)
                // Below ~1000 px, lower quality is a better trade than shrinking further.
                let floorQ = longSide > 1000 ? 0.45 : (longSide > 400 ? 0.25 : 0.08)
                let best = try encode(img, as: format, quality: 0.92)
                if best.count <= limit {
                    return EncodedImage(data: best, width: img.width, height: img.height, quality: 0.92)
                }
                let worst = try encode(img, as: format, quality: floorQ)
                if worst.count <= limit {
                    var lo = floorQ, hi = 0.92, bestData = worst, bestQ = floorQ
                    for _ in 0..<7 {
                        let mid = (lo + hi) / 2
                        let d = try encode(img, as: format, quality: mid)
                        if d.count <= limit { lo = mid; bestData = d; bestQ = mid } else { hi = mid }
                    }
                    return EncodedImage(data: bestData, width: img.width, height: img.height, quality: bestQ)
                }
                if longSide <= 16 { break }
                let factor = min(0.9, max(0.3, (Double(limit) / Double(worst.count)).squareRoot() * 0.95))
                img = resized(img, scale: factor)
            } else {
                let d = try encode(img, as: format, quality: nil)
                if d.count <= limit { return EncodedImage(data: d, width: img.width, height: img.height, quality: nil) }
                if max(img.width, img.height) <= 16 { break }
                let factor = min(0.9, max(0.25, (Double(limit) / Double(d.count)).squareRoot() * 0.95))
                img = resized(img, scale: factor)
            }
        }
        throw ConformError("This image cannot be reduced below \(ByteSize.format(limit)) as \(format.displayName). Convert it to JPEG or choose a larger size.")
    }

    static func describe(_ e: EncodedImage, original: CGImage) -> String {
        let resized = e.width != original.width || e.height != original.height
        let q = e.quality.map { Int(($0 * 100).rounded()) }
        if e.width > original.width {
            return "Enlarged to \(e.width) × \(e.height) pixels" + (q.map { " at \($0)% quality." } ?? ".")
        }
        switch (resized, q) {
        case (true, let q?): return "Resized to \(e.width) × \(e.height) pixels at \(q)% quality."
        case (true, nil): return "Resized to \(e.width) × \(e.height) pixels."
        case (false, let q?): return "Saved at \(q)% quality."
        default: return ""
        }
    }
}
