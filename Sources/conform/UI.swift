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
        if ProcessInfo.processInfo.environment["CONFORM_LAYOUT"] != nil {
            // Development aid: where each piece of text and control sits, in window points.
            func walk(_ v: NSView) {
                let f = v.convert(v.bounds, to: nil)
                let text: String? = (v as? NSComboBox)?.stringValue ?? (v as? NSPopUpButton)?.titleOfSelectedItem
                    ?? (v as? NSButton)?.title ?? (v as? NSTextField)?.stringValue
                if let text, v is NSControl, !text.isEmpty || v is NSComboBox {
                    let ink = (v as? NSTextField).map { ($0.attributedStringValue.size().width) } ?? f.width
                    print(String(format: "  %-22@ x %5.1f – %5.1f  ink→%5.1f  midY %5.1f", String(text.prefix(22)) as NSString,
                                 f.minX, f.maxX, (v as? NSTextField)?.alignment == .right ? f.maxX - ink : f.minX + ink, f.midY))
                }
                v.subviews.forEach(walk)
            }
            print("\(snapshotCount) \(name) window \(window.frame.width)")
            walk(window.contentView!)
        }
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
        box.stringValue = allowNone ? noLimit : (presets.lastSize.flatMap { presets.resolve($0) != nil ? $0 : nil } ?? "2 MB")
        return box
    }

    private static let noLimit = "No limit"

    /// Two-column form with right-aligned labels, as in macOS settings sheets.
    ///
    /// NSAlert insets its message text 20 pt from the window edges but places the accessory view
    /// 16 pt from them, and centres an accessory narrower than the text. The form is therefore
    /// exactly as wide as the text column, plus a 4 pt margin on each side, so labels and fields
    /// line up with the title and message above them.
    private static func form(_ rows: [(String, NSView)], minFieldWidth: CGFloat = 130) -> NSView {
        let inset: CGFloat = 4, gap: CGFloat = 8, minTextColumn: CGFloat = 220
        // A label's glyphs start 3 pt inside its frame (cell padding), so the form starts 3 pt early
        // for label text to line up with the message text.
        let labelPadding: CGFloat = 3
        let labels = rows.map { row -> NSTextField in
            let l = NSTextField(labelWithString: row.0)
            l.alignment = .right
            return l
        }
        let labelWidth = ceil(labels.map { $0.fittingSize.width }.max() ?? 0)
        var fieldWidth = minFieldWidth
        for (_, control) in rows where control is NSPopUpButton { fieldWidth = max(fieldWidth, ceil(control.fittingSize.width)) }
        // Checkboxes and other controls keep their full title, so the field column grows to fit them.
        var otherWidth: CGFloat = 0
        for (_, control) in rows where !(control is NSComboBox || control is NSPopUpButton) {
            otherWidth = max(otherWidth, ceil(control.fittingSize.width))
        }
        fieldWidth = max(fieldWidth, otherWidth)
        let column = max(minTextColumn, labelWidth + gap + fieldWidth - labelPadding)
        fieldWidth = column + labelPadding - labelWidth - gap

        let grid = NSGridView(views: zip(labels, rows).map { label, row in
            let control = row.1
            if control is NSComboBox || control is NSPopUpButton {
                control.translatesAutoresizingMaskIntoConstraints = false
                control.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            }
            return [label, control]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = labelWidth
        grid.rowAlignment = .none
        grid.yPlacement = .center
        grid.rowSpacing = 10
        grid.columnSpacing = gap
        let height = ceil(grid.fittingSize.height)
        grid.frame = NSRect(x: inset - labelPadding, y: 0, width: column + labelPadding, height: height)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: column + inset * 2, height: height))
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
        showMessage("Enter a valid size.", "Use a value such as 2 MB, 500 KB or 1.5 MB.")
    }

    // MARK: Reduce

    static func askLimit(for files: [URL]) -> Int? {
        var presets = Presets.load()
        // A saved size that no longer parses (such as a range saved by version 0.4.0) falls back to 2 MB.
        var entered = presets.lastSize.flatMap { presets.resolve($0) != nil ? $0 : nil } ?? "2 MB"
        while true {
            let a = NSAlert()
            a.icon = icon(for: files)
            a.messageText = "Resize File Size"
            a.informativeText = files.count == 1
                ? "\(quoted(files[0])) is \(totalSize(files)). A reduced copy will be saved next to the original."
                : "\(files.count) items, \(totalSize(files)) in total. Reduced copies will be saved next to the originals."
            let box = sizeField(presets, allowNone: false)
            box.stringValue = entered
            a.accessoryView = form([("Maximum size:", box)])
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

    struct ConvertChoice { let target: Target; let limit: Int?; let combine: Bool }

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
            let combineCheck = NSButton(checkboxWithTitle: "Combine into one PDF", target: nil, action: nil)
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
            var limit: Int? = nil
            if !sizeText.isEmpty && sizeText.caseInsensitiveCompare(noLimit) != .orderedSame {
                guard let l = presets.resolve(sizeText) else { invalidSize(); continue }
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
        let verb = op == .reduce ? "reduced" : "converted"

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

        if results.count == 1 {
            let r = results[0], prefix = r.input.lastPathComponent + ": "
            let text = r.summary.hasPrefix(prefix) ? String(r.summary.dropFirst(prefix.count)) : r.summary
            a.informativeText = text.replacingOccurrences(of: " × ", with: "\u{00A0}×\u{00A0}")
        } else {
            // One short line per file, failures first, then advice once at the end.
            // Non-breaking spaces keep a size such as "937 KB" on one line.
            let ordered = results.filter { $0.status == .failed } + results.filter { $0.status != .failed }
            let shown = 8
            var lines = ordered.prefix(shown).map { $0.brief.replacingOccurrences(of: " KB", with: "\u{00A0}KB")
                .replacingOccurrences(of: " MB", with: "\u{00A0}MB").replacingOccurrences(of: " GB", with: "\u{00A0}GB") }
            if ordered.count > shown { lines.append("And \(ordered.count - shown) more.") }
            var seen = Set<String>()
            let tips = done.flatMap { $0.tips }.filter { seen.insert($0).inserted }
            a.informativeText = lines.joined(separator: "\n") + (tips.isEmpty ? "" : "\n\n" + tips.joined(separator: " "))
        }
        if !made.isEmpty { a.addButton(withTitle: "Show in Finder") }
        a.addButton(withTitle: made.isEmpty ? "OK" : "Done")
        if present(a) == .alertFirstButtonReturn && !made.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(made)
        }
    }
}
