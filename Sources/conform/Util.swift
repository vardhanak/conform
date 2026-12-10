import Foundation

let conformVersion = "0.4.0"

struct ConformError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// MARK: - Sizes

/// A maximum size, optionally with a minimum (for forms that ask for "20 KB to 50 KB").
struct SizeRange: Equatable {
    var min: Int?
    var max: Int
    var label: String { min.map { "\(ByteSize.format($0)) – \(ByteSize.format(max))" } ?? ByteSize.format(max) }
}

enum ByteSize {
    /// Parses "2 MB", "500kb", "1.5M", "200 KB", "300000".
    /// KB/MB/GB are decimal (1 MB = 1,000,000 bytes). That is the smaller reading,
    /// so a file under it is also under a portal that counts 1 MB as 1,048,576 bytes.
    /// KiB/MiB/GiB are binary.
    static func parse(_ text: String) -> Int? {
        let s = text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty else { return nil }
        var numberPart = ""
        var unitPart = ""
        for ch in s {
            if unitPart.isEmpty && (ch.isNumber || ch == ".") { numberPart.append(ch) } else { unitPart.append(ch) }
        }
        guard let value = Double(numberPart), value > 0 else { return nil }
        let multiplier: Double
        switch unitPart {
        case "", "b", "byte", "bytes": multiplier = 1
        case "k", "kb", "kilobyte", "kilobytes": multiplier = 1_000
        case "kib": multiplier = 1_024
        case "m", "mb", "megabyte", "megabytes": multiplier = 1_000_000
        case "mib": multiplier = 1_048_576
        case "g", "gb", "gigabyte", "gigabytes": multiplier = 1_000_000_000
        case "gib": multiplier = 1_073_741_824
        default: return nil
        }
        let bytes = Int((value * multiplier).rounded(.down))
        return bytes >= 1_000 ? bytes : nil
    }

    /// Parses a size or a range: "2 MB", "20 KB – 50 KB", "20-50 KB", "20KB to 50KB".
    static func parseRange(_ text: String) -> SizeRange? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = parse(t) { return SizeRange(min: nil, max: n) }
        for sep in ["–", "—", " to ", "-"] {
            guard let r = t.range(of: sep, options: .caseInsensitive) else { continue }
            var low = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let high = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            // "20-50 KB": the first value takes the unit of the second.
            if !low.isEmpty, low.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) {
                low += high.drop(while: { $0.isNumber || $0 == "." || $0 == "," || $0 == " " })
            }
            guard let lo = parse(low), let hi = parse(high), lo < hi else { return nil }
            return SizeRange(min: lo, max: hi)
        }
        return nil
    }

    static func format(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file   // decimal, same as Finder
        f.allowedUnits = bytes < 1_000 ? [.useBytes] : [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - Files

enum FileKind {
    case image, pdf, document, markdown, spreadsheet, unsupported

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]
    static let documentExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "txt"]
    static let markdownExts: Set<String> = ["md", "markdown", "mdown", "mkd"]
    static let spreadsheetExts: Set<String> = ["csv", "tsv", "xlsx"]

    init(url: URL) {
        let ext = url.pathExtension.lowercased()
        if FileKind.imageExts.contains(ext) { self = .image }
        else if ext == "pdf" { self = .pdf }
        else if FileKind.markdownExts.contains(ext) { self = .markdown }
        else if FileKind.documentExts.contains(ext) { self = .document }
        else if FileKind.spreadsheetExts.contains(ext) { self = .spreadsheet }
        else { self = .unsupported }
    }
}

func fileSize(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
}

func uniqueURL(_ url: URL) -> URL {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) { return url }
    let dir = url.deletingLastPathComponent()
    let stem = url.deletingPathExtension().lastPathComponent
    let ext = url.pathExtension
    var n = 2
    while true {
        let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        n += 1
    }
}

/// Expands folders into the supported files inside them (recursively, skipping hidden files).
func expandInputs(_ paths: [String]) -> [URL] {
    var result: [URL] = []
    let fm = FileManager.default
    for p in paths {
        let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            result.append(url) // reported as missing later
            continue
        }
        if isDir.boolValue && url.pathExtension.lowercased() != "rtfd" {
            let items = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var found: [URL] = []
            while let item = items?.nextObject() as? URL {
                if FileKind(url: item) != .unsupported { found.append(item) }
            }
            result.append(contentsOf: found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        } else {
            result.append(url)
        }
    }
    return result
}

func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conform-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Runs a run loop until `done()` is true or the timeout passes.
func spinRunLoop(timeout: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !done() {
        if Date() > deadline { return false }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return true
}

@discardableResult
func runProcess(_ launchPath: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 300) throws -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning {
        if Date() > deadline { p.terminate(); throw ConformError("\(URL(fileURLWithPath: launchPath).lastPathComponent) did not respond in time.") }
        Thread.sleep(forTimeInterval: 0.1)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Errors and text

/// A message fit to show the user: our own errors as written, system errors as macOS words them.
func userMessage(_ error: Error) -> String {
    if let e = error as? ConformError { return e.description }
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain {
        switch ns.code {
        case NSFileReadCorruptFileError, NSFileReadUnknownError, 259:
            return "The file could not be read. It may be damaged or in an unsupported format."
        case NSFileWriteOutOfSpaceError:
            return "There is not enough disk space to save the result."
        case NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError:
            return "Conform doesn't have permission to save files in this folder."
        case NSFileReadNoPermissionError:
            return "Conform doesn't have permission to read this file."
        default: break
        }
    }
    var text = ns.localizedDescription
    if !text.hasSuffix(".") { text += "." }
    return text
}

/// Reads a text file in UTF-8, or in the encoding it declares, or as Windows Latin-1.
func readText(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
    var used: String.Encoding = .utf8
    if let s = try? String(contentsOf: url, usedEncoding: &used) { return s }
    if let s = String(data: data, encoding: .windowsCP1252) { return s }
    if let s = String(data: data, encoding: .isoLatin1) { return s }
    throw ConformError("The text in this file could not be read.")
}

/// A file name that fits the 255-byte limit of macOS file systems, shortening the stem if needed.
/// `suffix` (such as " (under 2 MB)") is always kept.
func safeFileName(stem: String, suffix: String = "", ext: String) -> String {
    let budget = 240   // leaves room for " 2", " 3"… when keeping both files
    let tail = suffix + (ext.isEmpty ? "" : "." + ext)
    var s = stem
    while (s + tail).utf8.count > budget && !s.isEmpty { s.removeLast() }
    return s.trimmingCharacters(in: .whitespaces) + tail
}

/// Runs `body` with standard error silenced, for system frameworks that log to it directly.
func quietly<T>(_ body: () throws -> T) rethrows -> T {
    if ProcessInfo.processInfo.environment["CONFORM_DEBUG"] != nil { return try body() }
    fflush(stderr)
    let saved = dup(2)
    let devNull = Darwin.open("/dev/null", O_WRONLY)
    if saved >= 0 && devNull >= 0 { dup2(devNull, 2) }
    if devNull >= 0 { close(devNull) }
    defer {
        fflush(stderr)
        if saved >= 0 { dup2(saved, 2); close(saved) }
    }
    return try body()
}
