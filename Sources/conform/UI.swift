import AppKit

/// Native dialogs shown when Conform is started from Finder's Quick Actions menu.
enum UI {
    static func start() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.applicationIconImage = appIcon
        app.activate(ignoringOtherApps: true)
    }

    static let appIcon: NSImage = {
        let px = 512
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage() }
        IconArt.draw(in: ctx, size: CGFloat(px))
        guard let cg = ctx.makeImage() else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: 256, height: 256))
    }()

    // MARK: Snapshots (development aid: renders each dialog to PNG instead of showing it)

    /// The icon NSAlert falls back to; replaced with Conform's own.
    private static let defaultIcon = NSAlert().icon

    static var snapshotDir: URL?
    private static var snapshotCount = 0

    private static func snapshot(_ window: NSWindow, _ name: String) {
        guard let dir = snapshotDir, let view = window.contentView?.superview ?? window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        snapshotCount += 1
        let url = dir.appendingPathComponent(String(format: "%02d-%@.png", snapshotCount, name))
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        if alert.icon == nil || alert.icon === defaultIcon { alert.icon = appIcon }
        if snapshotDir != nil {
            alert.layout()
            snapshot(alert.window, "alert")
            return .alertSecondButtonReturn   // Cancel, Keep Both or Done: nothing is changed
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        return alert.runModal()
    }

    private static func icon(for files: [URL]) -> NSImage {
        guard files.count == 1, let first = files.first else { return appIcon }
        let image = NSWorkspace.shared.icon(forFile: first.path)
        image.size = NSSize(width: 64, height: 64)
        return image
    }

    private static func quoted(_ url: URL) -> String { "“\(url.lastPathComponent)”" }

    private static func sizeField(_ presets: Presets, allowNone: Bool) -> NSComboBox {
        let box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        box.isEditable = true
        box.completes = true
        box.numberOfVisibleItems = 16
        if allowNone { box.addItem(withObjectValue: noLimit) }
        box.addItems(withObjectValues: presets.menuItems)
        box.stringValue = allowNone ? noLimit : (presets.lastSize ?? "2 MB")
        return box
    }

    private static let noLimit = "No limit"

    /// Two-column form with right-aligned labels, as in macOS settings sheets.
    private static func form(_ rows: [(String, NSView)]) -> NSView {
        let grid = NSGridView(views: rows.map { label, control in
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            if control is NSComboBox || control is NSPopUpButton {
                control.translatesAutoresizingMaskIntoConstraints = false
                control.widthAnchor.constraint(equalToConstant: 170).isActive = true
            }
            return [l, control]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: grid.fittingSize.width, height: grid.fittingSize.height + 4))
        grid.frame.origin = NSPoint(x: 0, y: 2)
        container.addSubview(grid)
        return container
    }

    private static func totalSize(_ files: [URL]) -> String {
        ByteSize.format(files.reduce(0) { $0 + fileSize($1) })
    }

    static func showMessage(_ title: String, _ text: String, style: NSAlert.Style = .warning) {
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = text
        _ = present(a)
    }

    private static func invalidSize() {
        showMessage("Enter a valid size.", "Use a value such as 2 MB or 500 KB, or a range such as 20 KB – 50 KB.")
    }

    // MARK: Reduce

    static func askLimit(for files: [URL]) -> SizeRange? {
        var presets = Presets.load()
        var entered = presets.lastSize ?? "2 MB"
        while true {
            let a = NSAlert()
            a.icon = icon(for: files)
            a.messageText = "Reduce File Size"
            a.informativeText = files.count == 1
                ? "\(quoted(files[0])) is \(totalSize(files)). A reduced copy will be saved next to the original."
                : "\(files.count) items, \(totalSize(files)) in total. Reduced copies will be saved next to the originals."
            let box = sizeField(presets, allowNone: false)
            box.stringValue = entered
            a.accessoryView = form([("Size limit:", box)])
            a.addButton(withTitle: "Reduce")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = box
            guard present(a) == .alertFirstButtonReturn else { return nil }
            entered = box.stringValue
            guard let limit = presets.resolve(entered) else { invalidSize(); continue }
            presets.lastSize = entered
            presets.save()
            return limit
        }
    }

    // MARK: Convert

    struct ConvertChoice { let target: Target; let limit: SizeRange?; let combine: Bool }

    static func askConvert(for files: [URL]) -> ConvertChoice? {
        var targets: [Target] = []
        for file in files {
            for t in Target.available(for: file) where !targets.contains(t) { targets.append(t) }
        }
        targets.sort { Target.allCases.firstIndex(of: $0)! < Target.allCases.firstIndex(of: $1)! }
        guard !targets.isEmpty else {
            showMessage("These items can't be converted.",
                        "Conform converts images, PDF documents, Word and text documents, Markdown, CSV and Excel files.")
            return nil
        }
        var presets = Presets.load()
        var chosen = presets.lastTarget.flatMap { Target(name: $0) }
        var sizeText = noLimit
        let imageCount = files.filter { FileKind(url: $0) == .image }.count

        while true {
            let a = NSAlert()
            a.icon = icon(for: files)
            a.messageText = "Convert"
            a.informativeText = files.count == 1
                ? "The converted file will be saved next to \(quoted(files[0])), with the same name."
                : "\(files.count) items selected. Converted files will be saved next to the originals."
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26), pullsDown: false)
            popup.addItems(withTitles: targets.map { $0.label })
            if let c = chosen, let i = targets.firstIndex(of: c) { popup.selectItem(at: i) }
            let box = sizeField(presets, allowNone: true)
            box.stringValue = sizeText
            var rows: [(String, NSView)] = [("Format:", popup), ("Size limit:", box)]
            let combineCheck = NSButton(checkboxWithTitle: "Combine images into a single PDF", target: nil, action: nil)
            combineCheck.state = .on
            let toggler = PopupAction { combineCheck.isEnabled = targets[popup.indexOfSelectedItem] == .pdf }
            popup.target = toggler
            popup.action = #selector(PopupAction.fire)
            toggler.fire()
            defer { withExtendedLifetime(toggler) {} }   // the popup holds its target weakly
            if imageCount > 1 && targets.contains(.pdf) { rows.append(("", combineCheck)) }
            a.accessoryView = form(rows)
            a.addButton(withTitle: "Convert")
            a.addButton(withTitle: "Cancel")
            guard present(a) == .alertFirstButtonReturn else { return nil }

            let target = targets[popup.indexOfSelectedItem]
            chosen = target
            sizeText = box.stringValue.trimmingCharacters(in: .whitespaces)
            var limit: SizeRange? = nil
            if !sizeText.isEmpty && sizeText.caseInsensitiveCompare(noLimit) != .orderedSame {
                guard let l = presets.resolve(sizeText) else { invalidSize(); continue }
                if l.min != nil && ImageFormat(name: target.rawValue) == nil {
                    showMessage("A size range applies only to images.",
                                "Choose an image format such as JPEG, or enter only a maximum size.")
                    continue
                }
                limit = l
                presets.lastSize = sizeText
            }
            presets.lastTarget = target.rawValue
            presets.save()
            return ConvertChoice(target: target, limit: limit,
                                 combine: target == .pdf && imageCount > 1 && combineCheck.state == .on)
        }
    }

    /// Runs a closure when a control changes.
    final class PopupAction: NSObject {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
        @objc func fire() { body() }
    }

    /// Asks before overwriting, in the same terms Finder uses. Returns nil when the user stops.
    static func askConflict(_ existing: [URL]) -> ConflictPolicy? {
        let a = NSAlert()
        a.alertStyle = .warning
        if existing.count == 1 {
            a.messageText = "An item named \(quoted(existing[0])) already exists in this location."
            a.informativeText = "Do you want to replace it? The existing item will be moved to the Trash."
        } else {
            a.messageText = "\(existing.count) items with the same names already exist in this location."
            a.informativeText = "Do you want to replace them? The existing items will be moved to the Trash."
        }
        a.addButton(withTitle: "Replace")
        a.addButton(withTitle: "Keep Both")
        a.addButton(withTitle: "Stop")
        switch present(a) {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .keepBoth
        default: return nil
        }
    }

    // MARK: Progress and results

    final class Progress {
        private let panel: NSPanel
        private let text: NSTextField
        private let bar: NSProgressIndicator
        private let total: Int

        init(total: Int) {
            self.total = total
            let size = NSSize(width: 420, height: 76)
            panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovableByWindowBackground = true

            let content = NSView(frame: NSRect(origin: .zero, size: size))
            let iconView = NSImageView(frame: NSRect(x: 18, y: 18, width: 40, height: 40))
            iconView.image = UI.appIcon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            text = NSTextField(labelWithString: "")
            text.frame = NSRect(x: 70, y: 38, width: 330, height: 18)
            text.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            text.lineBreakMode = .byTruncatingMiddle
            bar = NSProgressIndicator(frame: NSRect(x: 70, y: 18, width: 330, height: 16))
            bar.style = .bar
            bar.controlSize = .small
            bar.usesThreadedAnimation = true
            if total > 1 {
                bar.isIndeterminate = false
                bar.minValue = 0
                bar.maxValue = Double(total)
            } else {
                bar.isIndeterminate = true
                bar.startAnimation(nil)
            }
            [iconView, text, bar].forEach { content.addSubview($0) }

            // Liquid Glass on macOS 26 and later; the standard translucent material before that.
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(frame: content.frame)
                glass.cornerRadius = 22
                glass.contentView = content
                panel.contentView = glass
            } else {
                let blur = NSVisualEffectView(frame: content.frame)
                blur.material = .popover
                blur.state = .active
                blur.wantsLayer = true
                blur.layer?.cornerRadius = 14
                blur.layer?.masksToBounds = true
                blur.addSubview(content)
                panel.contentView = blur
            }
            panel.center()
            if UI.snapshotDir == nil { panel.orderFrontRegardless() }
        }

        func update(_ verb: String, _ file: URL, index: Int) {
            text.stringValue = total > 1
                ? "\(verb) \(index + 1) of \(total): \(file.lastPathComponent)"
                : "\(verb) “\(file.lastPathComponent)”…"
            if total > 1 { bar.doubleValue = Double(index) }
            if UI.snapshotDir != nil { UI.snapshot(panel, "progress"); return }
            panel.display()
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        func close() { panel.orderOut(nil) }
    }

    enum Operation { case reduce, convert }

    static func showResults(_ results: [JobResult], _ op: Operation) {
        let a = NSAlert()
        let failed = results.filter { $0.status == .failed }
        let done = results.filter { $0.status == .done }
        let made = results.flatMap { $0.outputs }
        let enlarged = done.contains { r in r.outputs.contains { fileSize($0) > r.originalSize } }
        let shrunk = done.contains { r in r.outputs.contains { fileSize($0) < r.originalSize } }
        let verb = op == .convert ? "converted" : (enlarged ? (shrunk ? "resized" : "enlarged") : "reduced")

        if failed.isEmpty && done.isEmpty {
            a.messageText = "No changes were needed."
        } else if failed.isEmpty {
            a.messageText = results.count == 1 ? "\(quoted(results[0].input)) was \(verb)." : "\(done.count) files were \(verb)."
        } else if failed.count == results.count {
            a.messageText = results.count == 1 ? "\(quoted(results[0].input)) couldn't be \(verb)." : "The files couldn't be \(verb)."
            a.alertStyle = .warning
        } else {
            a.messageText = "\(failed.count) of \(results.count) files couldn't be \(verb)."
            a.alertStyle = .warning
        }

        var lines = results.map { r -> String in
            guard results.count == 1 else { return r.summary }
            let prefix = r.input.lastPathComponent + ": "
            return r.summary.hasPrefix(prefix) ? String(r.summary.dropFirst(prefix.count)) : r.summary
        }
        if lines.count > 12 { lines = Array(lines.prefix(12)) + ["And \(results.count - 12) more."] }
        a.informativeText = lines.joined(separator: "\n")
        if !made.isEmpty { a.addButton(withTitle: "Show in Finder") }
        a.addButton(withTitle: made.isEmpty ? "OK" : "Done")
        if present(a) == .alertFirstButtonReturn && !made.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(made)
        }
    }
}
