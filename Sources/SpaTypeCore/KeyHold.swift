/// Keys typed while an input source switch is still landing, kept in order so they can be typed again once it has.
/// A key-up is held only with its key-down: one pressed before the hold is let go normally.
public struct KeyHold<Event> {
    public private(set) var isHolding = false
    private var events: [Event] = []
    private var downKeys: Set<UInt16> = []

    public init() {}

    public mutating func begin() { isHolding = true }

    /// True when the event was kept, so the caller swallows it.
    public mutating func hold(_ event: @autoclosure () -> Event?, keyCode: UInt16, isDown: Bool) -> Bool {
        guard isHolding, isDown || downKeys.contains(keyCode), let event = event() else { return false }
        if isDown { downKeys.insert(keyCode) } else { downKeys.remove(keyCode) }
        events.append(event)
        return true
    }

    /// Ends the hold and hands back everything kept, oldest first.
    public mutating func release() -> [Event] {
        defer { self = KeyHold() }
        return events
    }
}
