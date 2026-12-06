import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let controller = IndexController()
    private var mainWindow: MainWindowController!
    private var statusItem: NSStatusItem?
    private let hotKey = HotKey()
    private let doubleCommand = DoubleCommandTap()
    private var auxiliaryWindows: [String: NSWindow] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.register()
        NSApp.mainMenu = buildMenu()
        mainWindow = MainWindowController(controller: controller)
        hotKey.action = { [weak self] in self?.toggleMainWindow() }
        doubleCommand.action = { [weak self] in self?.toggleMainWindow() }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applyMenuBarSetting), name: .menuBarSettingsChanged, object: nil)
        center.addObserver(self, selector: #selector(applyHotKeySetting), name: .hotKeySettingsChanged, object: nil)
        center.addObserver(self, selector: #selector(indexSettingsChanged), name: .indexSettingsChanged, object: nil)
        applyMenuBarSetting()
        applyHotKeySetting()

#if DEBUG
        if prepareScreenshot() { return }
#endif
        if Prefs.bool(Prefs.Key.onboardingDone) {
            controller.start()
            mainWindow.show()
            offerSiriShortcutHint()
        } else {
            showWelcome()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay resident only if there is another way back to the window.
        Prefs.bool(Prefs.Key.onboardingDone)
            && !Prefs.bool(Prefs.Key.showMenuBarIcon) && !Prefs.bool(Prefs.Key.hotKeyEnabled)
            && !Prefs.bool(Prefs.Key.doubleCommandEnabled)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, Prefs.bool(Prefs.Key.onboardingDone) { mainWindow.show() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }

    // MARK: Settings

    @objc private func applyMenuBarSetting() {
        if Prefs.bool(Prefs.Key.showMenuBarIcon) {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Everywhere")
            item.button?.target = self
            item.button?.action = #selector(statusItemClicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusItem = item
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// Click shows or hides the window; right-click (or Control-click) opens a menu.
    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true else {
            toggleMainWindow()
            return
        }
        let menu = NSMenu()
        for (title, action) in [("Show Everywhere", #selector(showMainWindow)),
                                ("Settings…", #selector(showSettings))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Everywhere", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func applyHotKeySetting() {
        if Prefs.bool(Prefs.Key.doubleCommandEnabled) { doubleCommand.start() } else { doubleCommand.stop() }
        guard Prefs.bool(Prefs.Key.hotKeyEnabled) else {
            hotKey.unregister()
            return
        }
        let registered = hotKey.register(keyCode: UInt32(Prefs.int(Prefs.Key.hotKeyCode)),
                                         modifiers: UInt32(Prefs.int(Prefs.Key.hotKeyModifiers)))
        if !registered {
            let alert = NSAlert()
            alert.messageText = "That shortcut is already in use"
            alert.informativeText = "Choose a different shortcut in Settings."
            alert.runModal()
        }
    }

    /// Shown once: macOS may answer the same keys with Type to Siri.
    private func offerSiriShortcutHint() {
        guard Prefs.bool(Prefs.Key.doubleCommandEnabled), !Prefs.bool(Prefs.Key.siriHintShown),
              let window = mainWindow.window else { return }
        Prefs.set(true, Prefs.Key.siriHintShown)
        let alert = NSAlert()
        alert.messageText = "Press ⌘ twice to show Everywhere"
        alert.informativeText = "This works in any app. macOS can use the same keys for Type to Siri. "
            + "If Siri opens too, go to Apple Intelligence & Siri in System Settings and set "
            + "Keyboard shortcut to Off or to different keys."
        alert.addButton(withTitle: "Open Siri Settings")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { Access.openSiriSettings() }
        }
    }

    @objc private func indexSettingsChanged(_ note: Notification) {
        guard Prefs.bool(Prefs.Key.onboardingDone) else { return }
        if note.object as? String == "persist" {
            controller.save()
        } else {
            controller.rebuild()
        }
    }

    // MARK: Windows

    @objc func toggleMainWindow() {
        guard Prefs.bool(Prefs.Key.onboardingDone) else { return }
        if NSApp.isActive, mainWindow.window?.isKeyWindow == true {
            mainWindow.window?.orderOut(nil)
            NSApp.hide(nil)
        } else {
            mainWindow.show()
        }
    }

    @objc func showMainWindow(_ sender: Any?) {
        if Prefs.bool(Prefs.Key.onboardingDone) { mainWindow.show() }
    }

    private func show<Content: View>(_ key: String, title: String, _ content: @autoclosure () -> Content) {
        if auxiliaryWindows[key] == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            auxiliaryWindows[key] = window
        }
        NSApp.activate(ignoringOtherApps: true)
        auxiliaryWindows[key]?.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings(_ sender: Any?) {
        show("settings", title: "Everywhere Settings", SettingsView())
    }

    @objc func showSyntaxHelp(_ sender: Any?) {
        show("syntax", title: "Search Syntax", SyntaxHelpView())
    }

    private func showWelcome() {
        show("welcome", title: "Everywhere", WelcomeView { [weak self] in
            guard let self else { return }
            Prefs.set(true, Prefs.Key.onboardingDone)
            self.controller.start()
            self.mainWindow.show()
            self.auxiliaryWindows["welcome"]?.close()
            self.auxiliaryWindows["welcome"] = nil
            self.offerSiriShortcutHint()
        })
    }

    @objc func rebuildIndex(_ sender: Any?) {
        controller.rebuild()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(rebuildIndex) {
            return Prefs.bool(Prefs.Key.onboardingDone) && controller.state == .ready
        }
        return true
    }

    // MARK: Menu bar

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            build(submenu)
            item.submenu = submenu
            main.addItem(item)
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }

        menu("Everywhere") { m in
            add(m, "About Everywhere", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            m.addItem(.separator())
            add(m, "Settings…", #selector(showSettings), ",", target: self)
            add(m, "Rebuild Index", #selector(rebuildIndex), target: self)
            m.addItem(.separator())
            add(m, "Hide Everywhere", #selector(NSApplication.hide(_:)), "h")
            add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
            m.addItem(.separator())
            add(m, "Quit Everywhere", #selector(NSApplication.terminate(_:)), "q")
        }
        menu("File") { m in
            add(m, "Open", #selector(MainWindowController.openSelection), "o")
            add(m, "Reveal in Finder", #selector(MainWindowController.revealInFinder), "\r")
            add(m, "Quick Look", #selector(MainWindowController.togglePreview), "y")
            m.addItem(.separator())
            add(m, "Move to Trash", #selector(MainWindowController.moveToTrash), "\u{8}")
            m.addItem(.separator())
            add(m, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        }
        menu("Edit") { m in
            add(m, "Undo", Selector(("undo:")), "z")
            add(m, "Redo", Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cut", #selector(NSText.cut(_:)), "x")
            add(m, "Copy", #selector(NSText.copy(_:)), "c")
            add(m, "Paste", #selector(NSText.paste(_:)), "v")
            add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
            m.addItem(.separator())
            add(m, "Copy Path", #selector(MainWindowController.copyPath), "c", [.command, .option])
            add(m, "Copy Name", #selector(MainWindowController.copyName), "c", [.command, .shift])
        }
        menu("Search") { m in
            add(m, "Find", #selector(MainWindowController.focusSearch), "f")
            m.addItem(.separator())
            for (title, key, pref) in [("Match Case", "i", Prefs.Key.matchCase),
                                       ("Match Path", "u", Prefs.Key.matchPath),
                                       ("Regular Expression", "r", Prefs.Key.regex)] {
                add(m, title, #selector(MainWindowController.toggleOption), key).representedObject = pref
            }
        }
        menu("View") { m in
            for (tag, title) in ["Name", "Path", "Size", "Date Modified"].enumerated() {
                add(m, "Sort by \(title)", #selector(MainWindowController.sortBy), "\(tag + 1)").tag = tag
            }
        }
        menu("Window") { m in
            add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, "Zoom", #selector(NSWindow.performZoom(_:)))
            m.addItem(.separator())
            add(m, "Everywhere", #selector(showMainWindow), "0", target: self)
            NSApp.windowsMenu = m
        }
        menu("Help") { m in
            add(m, "Search Syntax", #selector(showSyntaxHelp), "?", target: self)
            NSApp.helpMenu = m
        }
        return main
    }

    // MARK: Screenshots (debug builds only)

#if DEBUG
    /// `-screenshot <png> [-query <text>] [-dark YES] [-alias <shown path>] [-select <row>] [-delay <seconds>]
    /// `[-shot settings|syntax|welcome]`
    private func prepareScreenshot() -> Bool {
        let args = UserDefaults.standard
        guard let output = args.string(forKey: "screenshot") else { return false }
        if args.object(forKey: "dark") != nil {
            NSApp.appearance = NSAppearance(named: args.bool(forKey: "dark") ? .darkAqua : .aqua)
        }

        switch args.string(forKey: "shot") {
        case "settings": showSettings(nil)
        case "syntax": showSyntaxHelp(nil)
        case "welcome": showWelcome()
        default:
            if let alias = args.string(forKey: "alias"), let root = Prefs.roots.first,
               let real = realpath(root, nil) {
                mainWindow.displayAlias = (String(cString: real), alias)
                free(real)
            }
            controller.start()
            mainWindow.show()
            mainWindow.window?.setContentSize(NSSize(width: 980, height: 600))
        }
        var waited = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [self] timer in
            waited += 1
            let main = args.string(forKey: "shot") == nil
            guard !main || controller.state == .ready || waited > 60 else { return }
            timer.invalidate()
            if main {
                mainWindow.searchText = args.string(forKey: "query") ?? ""
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + args.double(forKey: "delay")) { [self] in
                let window = main ? mainWindow.window : NSApp.keyWindow
                if main, args.object(forKey: "select") != nil {
                    (window?.contentView?.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
                        .first)?.selectRowIndexes(IndexSet(integer: args.integer(forKey: "select")),
                                                  byExtendingSelection: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if let window { Self.capture(window, to: output) }
                    NSApp.terminate(nil)
                }
            }
        }
        return true
    }

    private static func capture(_ window: NSWindow, to path: String) {
        guard let frame = window.contentView?.superview,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let size = frame.bounds.size
        let image = NSImage(size: size)
        image.lockFocus()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 10, yRadius: 10).addClip()
        rep.draw(in: NSRect(origin: .zero, size: size))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
#endif
}
