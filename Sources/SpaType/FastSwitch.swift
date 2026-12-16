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
    // ponytail: keyboards plugged in after this ran keep their key until the next apply (launch or settings change).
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

    private static func int(_ value: Any?) -> Int64 { (value as? NSNumber)?.int64Value ?? -1 }
}
