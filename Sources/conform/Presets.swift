import Foundation

/// Saved size presets, stored as JSON in ~/Library/Application Support/Conform/presets.json.
struct Presets: Codable {
    struct Preset: Codable { var name: String; var size: String }
    var presets: [Preset]
    var lastSize: String?
    var lastTarget: String?

    static let defaults = Presets(presets: [
        Preset(name: "Email attachment", size: "20 MB"),
        Preset(name: "Online application", size: "2 MB"),
        Preset(name: "ID photo", size: "100 KB"),
        Preset(name: "Signature", size: "20 KB"),
    ], lastSize: "2 MB", lastTarget: nil)

    static let commonSizes = ["25 MB", "10 MB", "5 MB", "2 MB", "1 MB", "500 KB", "300 KB", "200 KB", "100 KB", "50 KB", "20 KB"]

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Conform/presets.json")
    }

    static func load() -> Presets {
        guard let data = try? Data(contentsOf: fileURL),
              let p = try? JSONDecoder().decode(Presets.self, from: data) else { return defaults }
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
        presets.map { "\($0.name) (\($0.size))" } + Presets.commonSizes
    }

    /// Accepts "2 MB", a preset name, or a menu entry such as "Signature (20 KB)".
    func resolve(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let p = presets.first(where: { $0.name.caseInsensitiveCompare(t) == .orderedSame }) { return ByteSize.parse(p.size) }
        if t.hasSuffix(")"), let open = t.range(of: "(", options: .backwards) {
            return ByteSize.parse(String(t[open.upperBound..<t.index(before: t.endIndex)]))
        }
        return ByteSize.parse(t)
    }
}
