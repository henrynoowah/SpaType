import CoreGraphics
import Foundation
import IOKit.hidsystem
import SpaTypeCore

/// 빠른 한/영 전환 (beta). macOS switches input sources when the key is *released* (Caps Lock even waits
/// a beat), so a letter typed right after the press lands in the old source. We remap the chosen key to F19
/// at the HID level; the event tap sees F19 go down and immediately presses the user's own "Select the
/// previous input source" shortcut, holding what's typed until the switch lands (`FastSwitcher`).
/// Same approach as gksdud (github.com/codingnoye/gksdud, Apache-2.0).
enum FastSwitchKey: Int, CaseIterable {
    case rightCommand = 0, capsLock = 1

    var title: String {
        switch self {
        case .rightCommand: return L("오른쪽 ⌘", "右⌘")
        case .capsLock: return "Caps Lock"
        }
    }

    fileprivate var usage: Int64 {
        switch self {
        case .rightCommand: return 0x7_0000_00E7
        case .capsLock: return 0x7_0000_0039
        }
    }
}

enum FastSwitch {
    /// Virtual key code of F19, what the remapped key arrives as.
    static let keyCode: UInt16 = 80
    private static let f19Usage: Int64 = 0x7_0000_006E
    private static let src = "HIDKeyboardModifierMappingSrc", dst = "HIDKeyboardModifierMappingDst"

    /// Sets the remap to match the preference (nil removes it), keeping any other remaps on each keyboard.
    /// A keyboard that connects later (Bluetooth after sleep, USB plug-in) gets a fresh service: see `watchKeyboards`.
    static func apply(_ key: FastSwitchKey?) {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return }
        let ours = Set(FastSwitchKey.allCases.map(\.usage))
        for service in services {
            let old = IOHIDServiceClientCopyProperty(service, "UserKeyMapping" as CFString) as? [[String: Any]] ?? []
            var new = old.filter { entry in
                !(ours.contains(int(entry[src])) && int(entry[dst]) == f19Usage)
            }
            if let key { new.append([src: key.usage, dst: f19Usage]) }
            if new.count == old.count, key == nil { continue }   // nothing of ours to remove
            IOHIDServiceClientSetProperty(service, "UserKeyMapping" as CFString, new as CFArray)
        }
    }

    private static var port: IONotificationPortRef?
    private static var pending: DispatchWorkItem?

    /// Re-applies the remap whenever a HID service appears, so a reconnected keyboard doesn't fall back to the
    /// stock switch-on-release. Waits a beat: the service reaches the HID event system a moment after IOKit,
    /// and one keyboard registers several services at once.
    static func watchKeyboards() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        Self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        var iterator: io_iterator_t = 0
        let added: IOServiceMatchingCallback = { _, iterator in
            FastSwitch.drain(iterator)
            FastSwitch.pending?.cancel()
            let work = DispatchWorkItem { if let key = Prefs.fastSwitch { FastSwitch.apply(key) } }
            FastSwitch.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOHIDEventService"), added, nil, &iterator)
        drain(iterator)   // arms the notification; these services were already handled by the launch apply
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    private static func int(_ value: Any?) -> Int64 { (value as? NSNumber)?.int64Value ?? -1 }
}

/// Switches on the key press and holds the keys typed until the switch has landed. macOS takes up to a quarter
/// of a second between the shortcut and the new source, and a letter typed in that time came out in the old one,
/// as if the switch had waited for the key release after all. Main thread only.
final class FastSwitcher {
    private let catalog: InputSourceCatalog
    private var held = KeyHold<CGEvent>()
    /// Tells a timer of an earlier switch that its hold is over.
    private var generation = 0
    private var landed: (id: String, at: Date)?
    /// The switch landed: forget the typing before it. Runs before the held keys are typed again.
    var onLanded: (() -> Void)?

    private static let poll: TimeInterval = 0.01
    /// The system reports the new source a moment before the frontmost app types in it.
    private static let settle: TimeInterval = 0.04
    private static let timeout: TimeInterval = 0.5

    init(catalog: InputSourceCatalog) { self.catalog = catalog }

    func start() {
        let from = catalog.currentID
        generation += 1
        held.begin()
        let viaShortcut = requestSwitch()
        waitForSwitch(from: from, since: Date(), generation: generation, canRetry: viaShortcut)
    }

    /// Presses the user's "Select the previous input source" shortcut. When it's turned off in System Settings,
    /// selects the other source directly and returns false. Holds nothing by itself.
    @discardableResult
    func requestSwitch() -> Bool {
        guard let hotkey = Corrector.previousSourceHotkey() else {
            selectOther(than: catalog.currentID)
            return false
        }
        Corrector.press(hotkey.keyCode, modifiers: hotkey.flags, source: CGEventSource(stateID: .privateState))
        return true
    }

    /// True when the key was held back (swallow it). A second press of the switch key waits its turn like any other.
    func hold(_ type: CGEventType, _ event: CGEvent, keyCode: UInt16) -> Bool {
        guard type == .keyDown || type == .keyUp else { return false }
        return held.hold(event.copy(), keyCode: keyCode, isDown: type == .keyDown)
    }

    /// Types the held keys again, unmarked: they come back through the event tap like fresh ones, so detection
    /// sees them, and a held switch key starts the next switch.
    func release() {
        generation += 1
        for event in held.release() { event.post(tap: .cghidEventTap) }
    }

    /// macOS announces one switch more than once; the later ones must not wipe what was typed after it landed.
    var isRepeatedAnnouncement: Bool {
        guard let landed else { return false }
        return landed.id == catalog.currentID && Date().timeIntervalSince(landed.at) < 0.5
    }

    private func waitForSwitch(from: String?, since start: Date, generation: Int, canRetry: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.poll) { [weak self] in
            guard let self, self.generation == generation else { return }
            let elapsed = Date().timeIntervalSince(start)
            if let id = self.catalog.currentID, id != from {
                if Prefs.diagnosticLog { log.notice("fast switch: landed in \(Int(elapsed * 1000))ms") }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.landed = (id, Date())
                    self.onLanded?()
                    self.release()
                }
            } else if elapsed < Self.timeout {
                self.waitForSwitch(from: from, since: start, generation: generation, canRetry: canRetry)
            } else if canRetry {
                if Prefs.diagnosticLog { log.notice("fast switch: shortcut did nothing, selecting directly") }
                self.selectOther(than: from)
                self.waitForSwitch(from: from, since: Date(), generation: generation, canRetry: false)
            } else {
                if Prefs.diagnosticLog { log.notice("fast switch: gave up") }
                self.release()   // never keep the user's keys
            }
        }
    }

    private func selectOther(than id: String?) {
        if let other = catalog.sources.first(where: { $0.id != id }) { catalog.select(other) }
    }
}
