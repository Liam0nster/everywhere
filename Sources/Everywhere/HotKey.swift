import AppKit
import Carbon.HIToolbox
import EverywhereCore

/// A system-wide keyboard shortcut. Needs no special permission.
final class HotKey {
    var action: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    deinit { unregister() }

    /// `modifiers` uses Carbon's masks. Returns false if the shortcut is taken.
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        unregister()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, userData in
                guard let userData else { return noErr }
                Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue().action?()
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: 0x4556_5748 /* "EVWH" */, id: 1)
        return RegisterEventHotKey(keyCode, modifiers, id, GetEventDispatcherTarget(), 0, &hotKey) == noErr
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }

    static func label(for event: NSEvent) -> String {
        let flags = event.modifierFlags
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let named: [UInt16: String] = [
            49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 53: "Esc",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return text + (named[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased())
    }
}

/// Calls `action` when ⌘ is pressed twice in a row, in any app.
///
/// Only modifier changes are observed; no keystrokes are read.
final class DoubleCommandTap {
    var action: (() -> Void)?
    private var monitors: [Any] = []
    private var detector = DoubleTapDetector()

    deinit { stop() }

    func start() {
        guard monitors.isEmpty else { return }
        detector.reset()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.handle(event)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control, .function, .capsLock])
        let change: DoubleTapDetector.Change
        if flags == .command {
            change = .targetOnly
        } else if flags.isEmpty {
            change = .none
        } else {
            change = .other
        }
        if detector.handle(change, at: event.timestamp, activity: Self.activityCount()) {
            action?()
        }
    }

    /// Key and mouse presses so far this login session; only the count is available.
    private static func activityCount() -> UInt64 {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(0) {
            $0 + UInt64(CGEventSource.counterForEventType(.combinedSessionState, eventType: $1))
        }
    }
}
