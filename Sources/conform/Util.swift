import Foundation

let conformVersion = "0.1.0"

struct ConformError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// MARK: - Sizes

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

    static func format(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file   // decimal, same as Finder
        f.allowedUnits = bytes < 1_000 ? [.useBytes] : [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - Files

enum FileKind {
    case image, pdf, document, markdown, unsupported

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]
    static let documentExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "txt"]
    static let markdownExts: Set<String> = ["md", "markdown", "mdown", "mkd"]

    init(url: URL) {
        let ext = url.pathExtension.lowercased()
        if FileKind.imageExts.contains(ext) { self = .image }
        else if ext == "pdf" { self = .pdf }
        else if FileKind.markdownExts.contains(ext) { self = .markdown }
        else if FileKind.documentExts.contains(ext) { self = .document }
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
        var candidate = dir.appendingPathComponent("\(stem) \(n)")
        if !ext.isEmpty { candidate = candidate.appendingPathExtension(ext) }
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
