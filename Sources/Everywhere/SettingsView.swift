import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Settings

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            IndexSettings().tabItem { Label("Index", systemImage: "internaldrive") }
        }
        .frame(width: 540)
        .padding(20)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Prefs.Key.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(Prefs.Key.hotKeyEnabled) private var hotKeyEnabled = false
    @AppStorage(Prefs.Key.doubleCommandEnabled) private var doubleCommandEnabled = true
    @AppStorage(Prefs.Key.persistIndex) private var persistIndex = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Toggle("Show Everywhere in the menu bar", isOn: $showMenuBarIcon)
                .onChange(of: showMenuBarIcon) { _ in
                    NotificationCenter.default.post(name: .menuBarSettingsChanged, object: nil)
                }
            Toggle("Show the window by pressing ⌘ twice", isOn: $doubleCommandEnabled)
                .onChange(of: doubleCommandEnabled) { _ in
                    NotificationCenter.default.post(name: .hotKeySettingsChanged, object: nil)
                }
            HStack {
                Text("If Siri opens too, change its keyboard shortcut.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open Siri Settings…") { Access.openSiriSettings() }
                    .controlSize(.small)
            }
            HStack {
                Toggle("Show the window with a keyboard shortcut:", isOn: $hotKeyEnabled)
                    .onChange(of: hotKeyEnabled) { _ in
                        NotificationCenter.default.post(name: .hotKeySettingsChanged, object: nil)
                    }
                ShortcutRecorder().frame(width: 130, height: 22).disabled(!hotKeyEnabled)
            }
            Text("With any of these on, Everywhere keeps running after its window is closed.")
                .font(.callout).foregroundStyle(.secondary)

            Toggle("Open Everywhere when you log in", isOn: $openAtLogin)
                .onChange(of: openAtLogin) { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError = nil
                    } catch {
                        loginError = error.localizedDescription
                    }
                }
                .padding(.top, 8)
            if let loginError {
                Text(loginError).font(.callout).foregroundStyle(.red)
            }

            Toggle("Keep the index between launches", isOn: $persistIndex)
                .onChange(of: persistIndex) { _ in
                    NotificationCenter.default.post(name: .indexSettingsChanged, object: "persist")
                }
                .padding(.top, 8)
            Text("The index lists the names of your files. It is stored only on this Mac, readable only by you. "
                + "Turn this off to rebuild it from scratch each time instead.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }
}

private struct IndexSettings: View {
    @State private var roots = Prefs.roots
    @State private var excludes = Prefs.excludes

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AccessStatus()
            Divider()
            FolderList(title: "Folders to index", folders: $roots)
            FolderList(title: "Folders to skip", folders: $excludes)
            Text("To include an external drive, add it under “Folders to index” and leave /Volumes in the skip list.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Rebuild Index") { NotificationCenter.default.post(name: .indexSettingsChanged, object: nil) }
                Button("Restore Defaults") {
                    roots = Prefs.defaultRoots
                    excludes = Prefs.defaultExcludes
                }
            }
        }
        .onChange(of: roots) { value in
            Prefs.roots = value
            NotificationCenter.default.post(name: .indexSettingsChanged, object: nil)
        }
        .onChange(of: excludes) { value in
            Prefs.excludes = value
            NotificationCenter.default.post(name: .indexSettingsChanged, object: nil)
        }
        .padding(.vertical, 8)
    }
}

private struct FolderList: View {
    let title: String
    @Binding var folders: [String]
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            List(folders, id: \.self, selection: $selection) { folder in
                Text(folder).lineLimit(1).truncationMode(.middle)
            }
            .frame(height: 96)
            .border(Color(nsColor: .separatorColor))
            HStack(spacing: 0) {
                Button { add() } label: { Image(systemName: "plus").frame(width: 20, height: 16) }
                Button {
                    folders.removeAll { $0 == selection }
                    selection = nil
                } label: { Image(systemName: "minus").frame(width: 20, height: 16) }
                    .disabled(selection == nil)
            }
            .buttonStyle(.bordered)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url.path) { folders.append(url.path) }
    }
}

/// Shows whether Full Disk Access is granted, checking again every few seconds.
struct AccessStatus: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let granted = Access.hasFullDiskAccess
            HStack(spacing: 8) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(granted ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(granted ? "Full Disk Access is on" : "Full Disk Access is off").font(.headline)
                    if !granted {
                        Text("Some folders (Mail, Messages, Safari, other apps’ data) cannot be indexed.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if !granted {
                    Button("Open System Settings…") { Access.openSettings() }
                }
            }
        }
    }
}

// MARK: - Shortcut recorder

/// A button that records the next key combination pressed.
private struct ShortcutRecorder: NSViewRepresentable {
    func makeNSView(context: Context) -> RecorderButton { RecorderButton() }
    func updateNSView(_ view: RecorderButton, context: Context) { view.refresh() }
}

final class RecorderButton: NSButton {
    private var recording = false

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(startRecording)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    func refresh() {
        title = recording ? "Type shortcut…" : (UserDefaults.standard.string(forKey: Prefs.Key.hotKeyLabel) ?? "")
    }

    @objc private func startRecording() {
        recording = true
        window?.makeFirstResponder(self)
        refresh()
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        refresh()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, flags.isEmpty {  // Esc cancels
            recording = false
        } else if !flags.isDisjoint(with: [.command, .control, .option]) {
            Prefs.set(Int(event.keyCode), Prefs.Key.hotKeyCode)
            Prefs.set(Int(HotKey.carbonModifiers(flags)), Prefs.Key.hotKeyModifiers)
            Prefs.set(HotKey.label(for: event), Prefs.Key.hotKeyLabel)
            recording = false
            NotificationCenter.default.post(name: .hotKeySettingsChanged, object: nil)
        } else {
            NSSound.beep()  // A shortcut needs ⌘, ⌃ or ⌥.
        }
        refresh()
    }
}

// MARK: - First launch

struct WelcomeView: View {
    let start: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 96, height: 96)
            Text("Welcome to Everywhere").font(.title).bold()
            Text("Everywhere finds any file or folder on your Mac by name, as fast as you can type.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text("To index the whole disk, give Everywhere Full Disk Access:").font(.headline)
                Text("1. Click “Open System Settings”.\n2. Turn on Everywhere in the list.\n"
                    + "3. Let macOS quit and reopen Everywhere.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Without it, macOS asks about folders one at a time and skips some entirely. "
                    + "Nothing Everywhere indexes ever leaves this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                AccessStatus().padding(.top, 4)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            Button("Start Indexing", action: start)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
        .padding(28)
        .frame(width: 500)
    }
}

// MARK: - Search syntax

struct SyntaxHelpView: View {
    private static let rows: [(String, String)] = [
        ("report", "Names containing “report” (upper or lower case)"),
        ("report 2026", "Names containing both words"),
        ("report | invoice", "Names containing either word"),
        ("report !draft", "“report” but not “draft”"),
        ("\"annual report\"", "The exact phrase, spaces included"),
        ("*.pdf", "Wildcards match the whole name: * is anything, ? is one character"),
        ("Documents/ report", "A slash searches the full path instead of the name"),
        ("path:work", "Full paths containing “work”"),
        ("ext:jpg;png", "Files with one of these extensions"),
        ("folder:   file:", "Only folders, or only files (alone or as folder:name)"),
        ("size:>10mb", "Also <, >=, <=, ranges like 1mb..5mb, and empty, tiny, small, medium, large, huge, gigantic"),
        ("dm:today", "Date modified: today, yesterday, thisweek, lastweek, thismonth, lastmonth, thisyear, lastyear"),
        ("dm:2026-03", "A year, month or day; also dm:>2026-01-01 and dm:2025..2026-06"),
        ("audio:  video:  pic:  doc:  zip:  exe:", "Common file types (alone or as pic:holiday)"),
        ("startwith:img  endwith:.bak", "Names that start or end with the text"),
        ("case:README", "Match upper and lower case exactly"),
        ("regex:^IMG_\\d+", "A regular expression"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Search Syntax").font(.title2).bold()
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(Self.rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text(row.1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 640)
    }
}
