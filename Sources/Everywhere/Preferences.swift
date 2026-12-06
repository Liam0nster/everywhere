import AppKit

extension Notification.Name {
    static let indexSettingsChanged = Notification.Name("indexSettingsChanged")
    static let hotKeySettingsChanged = Notification.Name("hotKeySettingsChanged")
    static let menuBarSettingsChanged = Notification.Name("menuBarSettingsChanged")
    static let indexStateChanged = Notification.Name("indexStateChanged")
}

/// Settings stored in the app's preferences.
enum Prefs {
    enum Key {
        static let roots = "roots"
        static let excludes = "excludes"
        static let persistIndex = "persistIndex"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let hotKeyEnabled = "hotKeyEnabled"
        static let hotKeyCode = "hotKeyCode"
        static let hotKeyModifiers = "hotKeyModifiers"
        static let hotKeyLabel = "hotKeyLabel"
        static let doubleCommandEnabled = "doubleCommandEnabled"
        static let siriHintShown = "siriHintShown"
        static let onboardingDone = "onboardingDone"
        static let matchCase = "matchCase"
        static let matchPath = "matchPath"
        static let regex = "regex"
    }

    static let defaultRoots = ["/"]
    /// Other volumes, and system mounts that mirror or sit outside the main disk.
    static let defaultExcludes = ["/System/Volumes", "/Volumes", "/dev", "/.vol", "/.nofollow", "/.resolve",
                                  "/private/var/vm"]

    private static var store: UserDefaults { .standard }

    static func register() {
        store.register(defaults: [
            Key.roots: defaultRoots,
            Key.excludes: defaultExcludes,
            Key.persistIndex: true,
            Key.showMenuBarIcon: true,
            Key.hotKeyEnabled: false,
            Key.hotKeyCode: 49,            // Space
            Key.hotKeyModifiers: 0x1800,   // Control + Option
            Key.hotKeyLabel: "⌃⌥Space",
            Key.doubleCommandEnabled: true,
        ])
    }

    static var roots: [String] {
        get { store.stringArray(forKey: Key.roots) ?? defaultRoots }
        set { store.set(newValue, forKey: Key.roots) }
    }

    static var excludes: [String] {
        get { store.stringArray(forKey: Key.excludes) ?? defaultExcludes }
        set { store.set(newValue, forKey: Key.excludes) }
    }

    static func bool(_ key: String) -> Bool { store.bool(forKey: key) }
    static func int(_ key: String) -> Int { store.integer(forKey: key) }
    static func set(_ value: Any, _ key: String) { store.set(value, forKey: key) }
}

/// Whether macOS lets this app read protected folders.
enum Access {
    static var hasFullDiskAccess: Bool {
        // Readable only with Full Disk Access; trying never shows a prompt.
        for path in [NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db",
                     "/Library/Application Support/com.apple.TCC/TCC.db"] {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno != ENOENT { return false }
        }
        return false
    }

    /// Where the Type to Siri shortcut (⌘ twice by default) can be changed.
    static func openSiriSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
