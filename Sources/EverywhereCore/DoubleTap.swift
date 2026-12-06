import Foundation

/// Recognises a modifier key tapped twice in a row with nothing else pressed.
///
/// Feed it every modifier change. `activity` is any counter that increases
/// when an ordinary key or mouse button goes down; a change between the first
/// press and the second release means the key was used as a modifier, not tapped.
public struct DoubleTapDetector {
    public enum Change {
        /// The watched key is down and no other modifier is.
        case targetOnly
        /// No modifier is down.
        case none
        /// Any other combination.
        case other
    }

    /// Longest a tap may be held, in seconds.
    public var maxHold: TimeInterval
    /// Longest pause between the two taps, in seconds.
    public var maxGap: TimeInterval

    private enum State {
        case idle
        case firstDown(at: TimeInterval)
        case firstUp(at: TimeInterval)
        case secondDown(at: TimeInterval)
    }

    private var state = State.idle
    private var activity: UInt64 = 0

    public init(maxHold: TimeInterval = 0.35, maxGap: TimeInterval = 0.4) {
        self.maxHold = maxHold
        self.maxGap = maxGap
    }

    public mutating func reset() {
        state = .idle
    }

    /// Returns true when this change completes a double tap.
    public mutating func handle(_ change: Change, at time: TimeInterval, activity now: UInt64) -> Bool {
        let quiet = now == activity
        switch (state, change) {
        case (.firstUp(let released), .targetOnly) where quiet && time - released <= maxGap:
            state = .secondDown(at: time)
        case (.idle, .targetOnly), (.firstUp, .targetOnly):
            activity = now
            state = .firstDown(at: time)
        case (.firstDown(let pressed), .none) where quiet && time - pressed <= maxHold:
            state = .firstUp(at: time)
        case (.secondDown(let pressed), .none) where quiet && time - pressed <= maxHold:
            state = .idle
            return true
        default:
            state = .idle
        }
        return false
    }
}
