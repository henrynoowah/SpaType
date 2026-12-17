import Foundation
import IOKit.hidsystem
import SpaTypeCore

/// 빠른 한/영 전환 (beta). macOS switches input sources when the key is *released* (Caps Lock even waits
/// a beat), so a letter typed right after the press lands in the old source. We remap the chosen key to F19
/// at the HID level; the event tap sees F19 go down and immediately presses the user's own "Select the
/// previous input source" shortcut. Same approach as gksdud (github.com/codingnoye/gksdud, Apache-2.0).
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
