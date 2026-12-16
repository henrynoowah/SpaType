import Foundation
import WinSDK

/// Types a correction one key at a time, on a thread of its own.
///
/// One SendInput with dozens of keys is fine for classic apps, but Windows 11's Notepad (and other apps that take
/// input asynchronously) drops keys from such a burst: Backspaces went missing and the fix landed after the
/// gibberish. The Mac's `Corrector` has always paused a few ms between keys; this does the same. It runs off the
/// main thread because our low-level keyboard hook runs there: sleeping on it would delay every key, our own too.
enum Typist {
    enum Step {
        /// Inputs sent one key (a down…up group, Shift included) at a time, `gap` ms apart.
        case keys([INPUT], gap: DWORD)
        case pause(DWORD)
        /// 한/あ (true) or 영/A through the IME, or by pressing 한/영 (半角/全角) when `useKey` or the IME can't be reached.
        case native(Bool, useKey: Bool)

        /// For logs and the self-test: "keys 12", "pause", "native", "direct".
        var summary: String {
            switch self {
            case .keys(let inputs, _): return "keys \(Typist.groups(inputs).count)"
            case .pause: return "pause"
            case .native(let on, _): return on ? "native" : "direct"
            }
        }
    }

    /// Per key, and between the phases of a correction (deleting, typing, switching).
    static let keyGap: DWORD = 8, phasePause: DWORD = 40

    /// How the last finished job went: whether 한/영 was pressed (nil: no switch in it), and how long it took.
    static var lastResult: (viaKey: Bool?, milliseconds: Int) {
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    private static let lock = NSLock()
    private static var jobs: [[Step]] = []
    private static var result: (viaKey: Bool?, milliseconds: Int) = (nil, 0)
    private static var threadID: DWORD = 0
    private static var notify: HWND?
    private static var doneMessage: UINT = 0
    private static let wake = UINT(WM_APP) + 1

    /// Starts the worker; `message` is posted to `window` after each job.
    static func start(notifying window: HWND?, with message: UINT) {
        notify = window
        doneMessage = message
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            Typist.threadID = GetCurrentThreadId()
            var message = MSG()
            _ = PeekMessageW(&message, nil, 0, 0, UINT(0))  // PM_NOREMOVE: creates the queue before anyone posts
            ready.signal()
            while GetMessageW(&message, nil, 0, 0) {
                guard message.message == Typist.wake else { continue }
                Typist.lock.lock()
                let job = Typist.jobs.isEmpty ? nil : Typist.jobs.removeFirst()
                Typist.lock.unlock()
                guard let job else { continue }
                let outcome = Typist.perform(job)
                Typist.lock.lock()
                Typist.result = outcome
                Typist.lock.unlock()
                PostMessageW(Typist.notify, Typist.doneMessage, 0, 0)
            }
        }
        thread.start()
        ready.wait()
    }

    /// Queues `steps`; jobs run in order, one done message each.
    static func run(_ steps: [Step]) {
        lock.lock()
        jobs.append(steps)
        lock.unlock()
        PostThreadMessageW(threadID, wake, 0, 0)
    }

    private static func perform(_ steps: [Step]) -> (viaKey: Bool?, milliseconds: Int) {
        let start = GetTickCount64()
        var viaKey: Bool?
        for step in steps {
            switch step {
            case .keys(let inputs, let gap):
                for key in groups(inputs) {
                    send(key)
                    Sleep(gap)
                }
            case .pause(let milliseconds):
                Sleep(milliseconds)
            case .native(let on, let useKey):
                // Setting the mode is a sent message, so it lands before the keys that follow.
                let key = useKey || !Focus.setNativeMode(on)
                if key { send(press(Focus.imeLanguage == "ja" ? Key.kanji : Key.hangul)) }
                viaKey = key
            }
        }
        return (viaKey, Int(GetTickCount64() - start))
    }

    /// Splits inputs into whole key presses: a group ends when every key pressed in it is up again
    /// (Shift down, G down, G up, Shift up is one group).
    static func groups(_ inputs: [INPUT]) -> [[INPUT]] {
        var groups: [[INPUT]] = []
        var current: [INPUT] = []
        var down = 0
        for input in inputs {
            current.append(input)
            down += input.ki.dwFlags & 0x2 != 0 ? -1 : 1  // KEYEVENTF_KEYUP
            if down <= 0 {
                groups.append(current)
                current = []
                down = 0
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }
}
