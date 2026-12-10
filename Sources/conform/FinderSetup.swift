import Foundation

/// Installs Finder Quick Actions (right-click → Quick Actions) in ~/Library/Services.
/// They are small Automator workflows that call this tool, so no code signing is needed.
enum FinderSetup {
    struct Action { let file: String; let title: String; let mode: String; let icon: String }

    static let actions = [
        Action(file: "Conform - Resize", title: "Resize with Conform…", mode: "reduce", icon: "NSActionTemplate"),
        Action(file: "Conform - Convert", title: "Convert with Conform…", mode: "convert", icon: "NSActionTemplate"),
    ]

    /// Normally ~/Library/Services; `conform setup --dir <folder>` writes elsewhere (for testing and packaging).
    static let defaultServicesDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services")
    static var servicesDir = defaultServicesDir

    /// A path that stays valid across `brew upgrade` (…/bin/conform rather than …/Cellar/conform/0.1.0/bin).
    static func stableExecutablePath() -> String {
        let raw = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let real = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        if let r = real.range(of: "/Cellar/") {
            let linked = String(real[..<r.lowerBound]) + "/bin/conform"
            if FileManager.default.isExecutableFile(atPath: linked) { return linked }
        }
        return real
    }

    /// Names used by earlier versions, removed on setup and uninstall so the menu has no duplicates.
    static let formerActions = [
        Action(file: "Conform - Reduce Size", title: "Reduce Size with Conform…", mode: "reduce", icon: "NSActionTemplate"),
    ]

    static func install() throws -> [URL] {
        for old in formerActions { try? FileManager.default.removeItem(at: servicesDir.appendingPathComponent(old.file + ".workflow")) }
        let exe = stableExecutablePath()
        try FileManager.default.createDirectory(at: servicesDir, withIntermediateDirectories: true)
        var made: [URL] = []
        for action in actions {
            let bundle = servicesDir.appendingPathComponent(action.file + ".workflow")
            try? FileManager.default.removeItem(at: bundle)
            let contents = bundle.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try plist(infoPlist(action)).write(to: contents.appendingPathComponent("Info.plist"))
            try plist(workflow(script: script(exe: exe, mode: action.mode))).write(to: contents.appendingPathComponent("document.wflow"))
            made.append(bundle)
        }
        setFinderMenu(enabled: true)
        refreshServices()
        return made
    }

    static func uninstall() -> [URL] {
        var removed: [URL] = []
        for action in actions + formerActions {
            let bundle = servicesDir.appendingPathComponent(action.file + ".workflow")
            if (try? FileManager.default.removeItem(at: bundle)) != nil { removed.append(bundle) }
        }
        setFinderMenu(enabled: false)
        refreshServices()
        return removed
    }

    /// Finder lists only the Quick Actions switched on in System Settings > Login Items & Extensions > Finder.
    /// Those switches live in the `pbs` preferences; turn Conform's on (or remove them on uninstall),
    /// leaving every other entry as it is.
    static func setFinderMenu(enabled: Bool) {
        guard servicesDir.standardizedFileURL.path == defaultServicesDir.standardizedFileURL.path else { return }
        let domain = "pbs" as CFString
        var active = CFPreferencesCopyAppValue("FinderActive" as CFString, domain) as? [String: Any] ?? [:]
        var status = CFPreferencesCopyAppValue("NSServicesStatus" as CFString, domain) as? [String: Any] ?? [:]
        for old in formerActions {
            let key = "(null) - \(old.title) - runWorkflowAsService"
            active.removeValue(forKey: key)
            status.removeValue(forKey: key)
        }
        for action in actions {
            let key = "(null) - \(action.title) - runWorkflowAsService"
            if enabled {
                active[key] = true
                status[key] = [
                    "enabled_context_menu": true,
                    "enabled_services_menu": true,
                    "presentation_modes": ["ContextMenu": true, "ServicesMenu": true, "FinderPreview": true, "TouchBar": true],
                ]
            } else {
                active.removeValue(forKey: key)
                status.removeValue(forKey: key)
            }
        }
        CFPreferencesSetAppValue("FinderActive" as CFString, active as CFDictionary, domain)
        CFPreferencesSetAppValue("NSServicesStatus" as CFString, status as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
    }

    static func refreshServices() {
        _ = try? runProcess("/System/Library/CoreServices/pbs", ["-flush"], timeout: 20)
        _ = try? runProcess("/System/Library/CoreServices/pbs", ["-update"], timeout: 20)
    }

    static func script(exe: String, mode: String) -> String {
        let q = "'" + exe.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return """
        CONFORM=\(q)
        if [ ! -x "$CONFORM" ]; then
          osascript -e 'display alert "Conform is not installed." message "To reinstall it, run: brew install vardhanak/conform/conform. To remove this Quick Action, delete it in System Settings > General > Login Items & Extensions > Finder."'
          exit 0
        fi
        "$CONFORM" ui \(mode) "$@" >/dev/null 2>&1
        exit 0
        """
    }

    private static func plist(_ obj: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
    }

    private static func infoPlist(_ a: Action) -> [String: Any] {
        ["NSServices": [[
            "NSBackgroundColorName": "background",
            "NSIconName": a.icon,
            "NSMenuItem": ["default": a.title],
            "NSMessage": "runWorkflowAsService",
            "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
            "NSSendFileTypes": ["public.item"],
        ]]]
    }

    private static func workflow(script: String) -> [String: Any] {
        func arg(_ name: String, _ def: Any, _ i: Int) -> [String: Any] {
            ["default value": def, "name": name, "required": "0", "type": "0", "uuid": "\(i)"]
        }
        let action: [String: Any] = [
            "AMAccepts": ["Container": "List", "Optional": true, "Types": ["com.apple.cocoa.string"]],
            "AMActionVersion": "2.0.3",
            "AMApplication": ["Automator"],
            "AMParameterProperties": ["COMMAND_STRING": [:], "CheckedForUserDefaultShell": [:], "inputMethod": [:], "shell": [:], "source": [:]],
            "AMProvides": ["Container": "List", "Types": ["com.apple.cocoa.string"]],
            "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
            "ActionName": "Run Shell Script",
            "ActionParameters": [
                "COMMAND_STRING": script,
                "CheckedForUserDefaultShell": true,
                "inputMethod": 1,          // pass input as arguments
                "shell": "/bin/zsh",
                "source": "",
            ],
            "BundleIdentifier": "com.apple.RunShellScript",
            "CFBundleVersion": "2.0.3",
            "CanShowSelectedItemsWhenRun": false,
            "CanShowWhenRun": true,
            "Category": ["AMCategoryUtilities"],
            "Class Name": "RunShellScriptAction",
            "InputUUID": UUID().uuidString,
            "Keywords": ["Shell", "Script", "Command", "Run", "Unix"],
            "OutputUUID": UUID().uuidString,
            "UUID": UUID().uuidString,
            "UnlocalizedApplications": ["Automator"],
            "arguments": [
                "0": arg("inputMethod", 0, 0),
                "1": arg("CheckedForUserDefaultShell", false, 1),
                "2": arg("source", "", 2),
                "3": arg("COMMAND_STRING", "", 3),
                "4": arg("shell", "/bin/sh", 4),
            ],
            "conversionLabel": 0,
            "isViewVisible": 1,
            "location": "309.000000:305.000000",
            "nibPath": "/System/Library/Automator/Run Shell Script.action/Contents/Resources/Base.lproj/main.nib",
        ]
        return [
            "AMApplicationBuild": "534",
            "AMApplicationVersion": "2.10",
            "AMDocumentVersion": "2",
            "actions": [["action": action, "isViewVisible": 1]],
            "connectors": [:] as [String: Any],
            "workflowMetaData": [
                "applicationBundleID": "com.apple.finder",
                "applicationBundleIDsByPath": ["/System/Library/CoreServices/Finder.app": "com.apple.finder"],
                "applicationPath": "/System/Library/CoreServices/Finder.app",
                "applicationPaths": ["/System/Library/CoreServices/Finder.app"],
                "inputTypeIdentifier": "com.apple.Automator.fileSystemObject",
                "outputTypeIdentifier": "com.apple.Automator.nothing",
                "presentationMode": 15,
                "processesInput": false,
                "serviceApplicationBundleID": "com.apple.finder",
                "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
                "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
                "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
                "serviceProcessesInput": false,
                "systemImageName": "NSActionTemplate",
                "useAutomaticInputType": false,
                "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
            ],
        ]
    }
}
