import Foundation

/// Saved size presets, stored as JSON in ~/Library/Application Support/Conform/presets.json.
struct Presets: Codable {
    struct Preset: Codable { var name: String; var size: String }
    var presets: [Preset]
    var lastSize: String?
    var lastTarget: String?

    /// No named presets out of the box: the common sizes cover them. Users can add their own
    /// with `conform presets add`.
    static let defaults = Presets(presets: [], lastSize: "2 MB", lastTarget: nil)

    /// Named presets that earlier versions saved by default; removed when the file is read.
    private static let formerDefaults: Set<String> = [
        "Email attachment|20 MB", "Online application|2 MB", "ID photo|100 KB", "Signature|20 KB",
    ]

    static let commonSizes = ["25 MB", "10 MB", "5 MB", "2 MB", "1 MB", "500 KB", "300 KB", "200 KB", "100 KB", "50 KB", "20 KB"]

    /// Ranges often required for application photos and signatures.
    static let commonRanges = ["20 KB – 50 KB", "10 KB – 20 KB"]

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Conform/presets.json")
    }

    static func load() -> Presets {
        guard let data = try? Data(contentsOf: fileURL),
              var p = try? JSONDecoder().decode(Presets.self, from: data) else { return defaults }
        p.presets.removeAll { formerDefaults.contains("\($0.name)|\($0.size)") }
        return p
    }

    func save() {
        let url = Presets.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: url)
    }

    /// Menu entries: saved presets first, as "Signature (20 KB)", then common sizes.
    var menuItems: [String] {
        presets.map { "\($0.name) (\($0.size))" } + Presets.commonSizes + Presets.commonRanges
    }

    /// Accepts "2 MB", a range such as "20 KB – 50 KB", a preset name, or a menu entry such as
    /// "Signature (20 KB)".
    func resolve(_ text: String) -> SizeRange? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let p = presets.first(where: { $0.name.caseInsensitiveCompare(t) == .orderedSame }) { return ByteSize.parseRange(p.size) }
        if t.hasSuffix(")"), let open = t.range(of: "(", options: .backwards) {
            return ByteSize.parseRange(String(t[open.upperBound..<t.index(before: t.endIndex)]))
        }
        return ByteSize.parseRange(t)
    }
}
