import AppKit

let usage = """
Conform \(conformVersion)
Reduce files to a size limit and convert between formats. All processing happens on this Mac.

Usage:
  conform reduce <file or folder>... --max <size> [--min <size>] [--out <folder>]
  conform convert <file or folder>... --to <format> [--max <size>] [--min <size>] [--combine]
                  [--replace | --keep-both] [--out <folder>]
  conform setup                  Add Conform to the Quick Actions menu in Finder
  conform uninstall              Remove Conform from the Quick Actions menu
  conform presets                List size presets
  conform presets add <name> <size>
  conform presets remove <name>
  conform formats                List supported conversions

Options:
  --max <size>      Maximum file size, for example 2MB, 500KB or "1.5 MB",
                    or a range such as "20KB-50KB"
  --min <size>      Minimum file size, for forms that set one. Images only: quality is
                    raised first, then pixels are added if needed
  --to <format>     jpeg, png, heic, tiff, webp, pdf, docx, txt or html
  --combine         Combine several images into a single PDF
  --replace         Replace existing files with the same name (moved to the Trash)
  --keep-both       Keep existing files and save as "name 2.ext"
  --out <folder>    Save results in this folder instead of next to the originals
  --dpi <number>    Resolution for PDF pages saved as images (default 150)
  --engine <name>   Word conversion engine: auto, quicklook, libreoffice, word, pages or builtin

Sizes use decimal units: 1 MB is 1,000,000 bytes. A file within this limit also meets
limits that treat 1 MB as 1,048,576 bytes.

Examples:
  conform reduce resume.pdf --max 2MB
  conform reduce ~/Desktop/Photos --max 200KB
  conform convert scan.png --to jpeg --max 100KB
  conform reduce photo.jpg --max 20KB-50KB
  conform convert *.jpg --to pdf --combine --max 5MB
  conform convert notes.md --to docx
  conform convert letter.docx --to pdf

Originals are never modified. Reduced files are saved as "name (under 2 MB).ext",
or "name (20 KB – 50 KB).ext" for a range.
Converted files keep the original name with the new extension.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("conform: " + message + "\n").data(using: .utf8)!)
    exit(2)
}

struct Options {
    var files: [String] = []
    var max: Int?
    var min: Int?
    var to: Target?
    var out: URL?
    var combine = false
    var conflict: ConflictPolicy = .fail
    var engine: DocEngine.Engine = .auto
    var dpi: Double = 150
}

func parseOptions(_ args: ArraySlice<String>) -> Options {
    var o = Options()
    var it = args.makeIterator()
    func value(_ flag: String) -> String {
        guard let v = it.next() else { fail("\(flag) requires a value.") }
        return v
    }
    while let a = it.next() {
        switch a {
        case "--max", "-m", "--under":
            let v = value(a)
            guard let r = Presets.load().resolve(v) else {
                fail("“\(v)” is not a valid size. Use a value such as 2MB or 500KB, or a range such as 20KB-50KB.")
            }
            o.max = r.max
            if let m = r.min { o.min = m }
        case "--min":
            let v = value(a)
            guard let n = ByteSize.parse(v) else { fail("“\(v)” is not a valid size. Use a value such as 20KB.") }
            o.min = n
        case "--to", "-t":
            let v = value(a)
            guard let t = Target(name: v) else {
                fail("“\(v)” is not a supported format. Use one of: \(Target.allCases.map { $0.rawValue }.joined(separator: ", ")).")
            }
            o.to = t
        case "--out", "-o":
            let dir = URL(fileURLWithPath: (value(a) as NSString).expandingTildeInPath).absoluteURL.standardizedFileURL
            o.out = dir
        case "--combine": o.combine = true
        case "--replace": o.conflict = .replace
        case "--keep-both": o.conflict = .keepBoth
        case "--engine":
            let v = value(a)
            guard let e = DocEngine.Engine(rawValue: v) else { fail("--engine must be auto, quicklook, libreoffice, word, pages or builtin.") }
            o.engine = e
        case "--dpi":
            guard let d = Double(value(a)), d >= 36, d <= 600 else { fail("--dpi must be between 36 and 600.") }
            o.dpi = d
        default:
            if a.hasPrefix("-") && a.count > 1 { fail("Unknown option \(a). Run conform --help for usage.") }
            o.files.append(a)
        }
    }
    return o
}

func printResults(_ results: [JobResult]) -> Int32 {
    for r in results {
        if r.status == .failed {
            FileHandle.standardError.write("conform: \(r.summary)\n".data(using: .utf8)!)
        } else {
            print(r.summary)
        }
    }
    return results.contains { $0.status == .failed } ? 1 : 0
}

_ = NSApplication.shared
let args = CommandLine.arguments
guard args.count > 1 else { print(usage); exit(0) }

switch args[1] {
case "reduce", "fit", "shrink":
    let o = parseOptions(args.dropFirst(2))
    guard let limit = o.max else { fail("Specify a maximum size with --max, for example --max 2MB.") }
    if let m = o.min, m >= limit { fail("The minimum size must be smaller than the maximum.") }
    let files = expandInputs(o.files)
    guard !files.isEmpty else { fail(o.files.isEmpty ? "No files specified." : "No supported files were found.") }
    var jobs = Jobs(); jobs.outDir = o.out; jobs.minimum = o.min
    exit(printResults(jobs.reduce(files, under: limit)))

case "convert":
    let o = parseOptions(args.dropFirst(2))
    guard let target = o.to else { fail("Specify a format with --to, for example --to pdf.") }
    let files = expandInputs(o.files)
    guard !files.isEmpty else { fail(o.files.isEmpty ? "No files specified." : "No supported files were found.") }
    if let m = o.min, let x = o.max, m >= x { fail("The minimum size must be smaller than the maximum.") }
    var jobs = Jobs()
    jobs.outDir = o.out; jobs.engine = o.engine; jobs.pdfDPI = o.dpi; jobs.conflict = o.conflict; jobs.minimum = o.min
    exit(printResults(jobs.convert(files, to: target, under: o.max, combine: o.combine)))

case "ui":
    // Started from the Quick Actions menu in Finder.
    guard args.count > 2 else { fail("ui requires reduce or convert.") }
    UI.start()
    let files = expandInputs(Array(args.dropFirst(3)))
    guard !files.isEmpty else {
        UI.showMessage("No supported files were found.", "Select images, PDF documents, Word documents or Markdown files, or a folder that contains them.")
        exit(0)
    }
    var jobs = Jobs()
    var results: [JobResult] = []
    switch args[2] {
    case "reduce", "fit":
        let reducible = files.filter { [.image, .pdf].contains(FileKind(url: $0)) }
        guard !reducible.isEmpty else {
            UI.showMessage(files.count == 1 ? "“\(files[0].lastPathComponent)” can't be reduced." : "These items can't be reduced.",
                           "Conform reduces images and PDF documents. To reduce another document, convert it to PDF and set a size limit.")
            exit(0)
        }
        guard let range = UI.askLimit(for: reducible) else { exit(0) }
        let limit = range.max
        jobs.minimum = range.min
        let progress = UI.Progress(total: reducible.count)
        for (i, f) in reducible.enumerated() {
            progress.update("Reducing", f, index: i)
            results.append(jobs.reduceOne(f, under: limit, batch: reducible.count > 1))
        }
        progress.close()
        UI.showResults(results, .reduce)
    case "convert":
        guard let choice = UI.askConvert(for: files) else { exit(0) }
        jobs.minimum = choice.limit?.min
        let existing = jobs.plannedOutputs(files, to: choice.target, combine: choice.combine)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            guard let policy = UI.askConflict(existing) else { exit(0) }
            jobs.conflict = policy
        } else {
            jobs.conflict = .keepBoth
        }
        let progress = UI.Progress(total: choice.combine ? 1 : files.count)
        if choice.combine {
            progress.update("Combining", files[0], index: 0)
            results = jobs.convert(files, to: choice.target, under: choice.limit?.max, combine: true)
        } else {
            for (i, f) in files.enumerated() {
                progress.update("Converting", f, index: i)
                results.append(jobs.convertOne(f, to: choice.target, under: choice.limit?.max, batch: files.count > 1))
            }
        }
        progress.close()
        UI.showResults(results, .convert)
    default:
        fail("ui requires reduce or convert.")
    }
    exit(0)

case "setup", "install-finder":
    if args.count >= 4 && args[2] == "--dir" {
        FinderSetup.servicesDir = URL(fileURLWithPath: (args[3] as NSString).expandingTildeInPath).absoluteURL
    }
    do {
        _ = try FinderSetup.install()
        print("Added to the Quick Actions menu in Finder:")
        for a in FinderSetup.actions { print("  \(a.title)") }
        print("""

        To use them, Control-click a file or folder in Finder and choose Quick Actions.
        If they do not appear, relaunch Finder: hold Option, Control-click Finder in the
        Dock and choose Relaunch.
        """)
    } catch { fail("The Quick Actions could not be installed. \(error)") }

case "uninstall", "uninstall-finder":
    let removed = FinderSetup.uninstall()
    print(removed.isEmpty ? "Conform is not in the Quick Actions menu." : "Removed Conform from the Quick Actions menu.")

case "presets":
    var p = Presets.load()
    if args.count >= 5 && args[2] == "add" {
        guard ByteSize.parse(args[4]) != nil else { fail("“\(args[4])” is not a valid size.") }
        p.presets.removeAll { $0.name.caseInsensitiveCompare(args[3]) == .orderedSame }
        p.presets.append(.init(name: args[3], size: args[4]))
        p.save(); print("Saved preset “\(args[3])” (\(args[4])).")
    } else if args.count >= 4 && args[2] == "remove" {
        let before = p.presets.count
        p.presets.removeAll { $0.name.caseInsensitiveCompare(args[3]) == .orderedSame }
        p.save()
        print(p.presets.count < before ? "Removed preset “\(args[3])”." : "No preset named “\(args[3])”.")
    } else {
        if p.presets.isEmpty {
            print("No saved presets. The size menu lists common sizes from 20 KB to 25 MB.")
            print("To add one, for example: conform presets add \"Visa photo\" 240KB")
        } else {
            let width = p.presets.map { $0.name.count }.max() ?? 0
            for x in p.presets { print(x.name.padding(toLength: width + 2, withPad: " ", startingAt: 0) + x.size) }
            print("\nPresets are stored in \(Presets.fileURL.path)")
        }
    }

case "formats":
    let rows: [(String, FileKind)] = [("Images (JPEG, PNG, HEIC, WebP, TIFF, GIF, BMP)", .image), ("PDF documents", .pdf),
                                       ("Word, RTF, OpenDocument, HTML and text files", .document), ("Markdown files", .markdown),
                                       ("CSV, TSV and Excel (.xlsx) files", .spreadsheet)]
    for (name, kind) in rows {
        print("\(name)\n  Convert to: \(Target.available(for: kind).map { $0.label }.joined(separator: ", "))")
    }
    print("\nconform reduce works with images and PDF documents. Use --max with convert to limit the size of the result.")

case "_webpdf":   // diagnostics: conform _webpdf page.html out.pdf
    guard args.count == 4 else { fail("usage: conform _webpdf <in.html> <out.pdf>") }
    do {
        try WebPrinter.printToPDF(URL(fileURLWithPath: args[2]).absoluteURL, readAccess: URL(fileURLWithPath: "/"),
                                  output: URL(fileURLWithPath: args[3]).absoluteURL)
    } catch { fail("\(error)") }

case "_icon":   // development: conform _icon <dir>  (writes PNGs and Conform.icns)
    guard args.count == 3 else { fail("usage: conform _icon <dir>") }
    let dir = URL(fileURLWithPath: args[2]).absoluteURL
    let set = dir.appendingPathComponent("Conform.iconset")
    try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for (px, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"),
                       (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        IconArt.draw(in: ctx, size: CGFloat(px))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try? rep.representation(using: .png, properties: [:])?.write(to: set.appendingPathComponent("icon_\(name).png"))
    }
    _ = try? runProcess("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", dir.appendingPathComponent("Conform.icns").path])
    print(dir.appendingPathComponent("Conform.icns").path)

case "_snapshot":   // development: conform _snapshot <dir> <files…>  renders every dialog to PNG
    guard args.count >= 4 else { fail("usage: conform _snapshot <dir> <files…>") }
    UI.start()
    NSApp.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["CONFORM_DARK"] != nil ? .darkAqua : .aqua)
    UI.snapshotDir = URL(fileURLWithPath: args[2]).absoluteURL
    try? FileManager.default.createDirectory(at: UI.snapshotDir!, withIntermediateDirectories: true)
    let files = expandInputs(Array(args.dropFirst(3)))
    let one = [files[0]]
    _ = UI.askLimit(for: one)
    _ = UI.askLimit(for: files)
    _ = UI.askConvert(for: one)
    _ = UI.askConvert(for: files)
    _ = UI.askConflict([files[0]])
    _ = UI.askConflict(files)
    let progress = UI.Progress(total: files.count)
    progress.update("Reducing", files[0], index: 0)
    UI.Progress(total: 1).update("Converting", files[0], index: 0)
    var jobs = Jobs()
    jobs.outDir = try temporaryDirectory()
    jobs.conflict = .keepBoth
    UI.showResults([jobs.reduceOne(files[0], under: 200_000)], .reduce)
    UI.showResults(jobs.reduce(files, under: 200_000, batch: true), .reduce)
    UI.showResults(jobs.convert(files, to: .pdf, under: nil, combine: false), .convert)
    UI.showResults([jobs.reduceOne(files[0], under: 1_000)], .reduce)
    UI.showMessage("No supported files were found.", "Select images, PDF documents, Word documents or Markdown files, or a folder that contains them.")
    try? FileManager.default.removeItem(at: jobs.outDir!)

case "-v", "--version", "version":
    print("Conform \(conformVersion)")

case "-h", "--help", "help":
    print(usage)

default:
    fail("Unknown command “\(args[1])”. Run conform --help for usage.")
}
