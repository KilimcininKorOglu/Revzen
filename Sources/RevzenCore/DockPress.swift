/// A mouse press on a Dock icon that Revzen holds back until it knows what
/// the user does with it. A short click belongs to Revzen. A press that
/// moves or stays down belongs to the Dock, which drags the icon or opens
/// its menu, so the press is posted again for the Dock.
///
/// The posted press travels through the event tap like any other event. The
/// release can overtake it, and the Dock must then see neither of them.
public struct DockPress<Click: Sendable>: Sendable {
    private enum Phase: Sendable {
        /// No press, or a press that the Dock has.
        case none
        /// Held back from the Dock.
        case held(Click)
        /// Posted for the Dock, not yet back at the event tap.
        case posted(Click)
        /// On an icon, and the Dock got it at once.
        case passed
    }

    private var phase = Phase.none
    private var token = 0
    /// Posted presses that must not reach the Dock when they arrive.
    private var abandoned = 0

    public init() {}

    /// A new press. `click` is the action of a short click, or nil for a
    /// press that Revzen does not handle. Returns the token of this press.
    public mutating func began(_ click: Click?) -> Int {
        if case .posted = phase { abandoned += 1 }
        phase = click.map(Phase.held) ?? .none
        token += 1
        return token
    }

    /// A new press on an icon that goes to the Dock at once, for example on
    /// the icon of an app that is not active. The Dock drags that icon or
    /// opens its menu too. Returns the token of this press.
    public mutating func passedToDock() -> Int {
        let token = began(nil)
        phase = .passed
        return token
    }

    /// True while the press with `token`, which the Dock got at once, is down.
    public func isPassed(_ token: Int) -> Bool {
        guard token == self.token, case .passed = phase else { return false }
        return true
    }

    /// True while the press with `token` is held back.
    public func isHeld(_ token: Int) -> Bool {
        guard token == self.token, case .held = phase else { return false }
        return true
    }

    /// Gives a held press to the Dock. True when the caller must post it.
    public mutating func handOver(_ token: Int) -> Bool {
        guard token == self.token, case .held(let click) = phase else { return false }
        phase = .posted(click)
        return true
    }

    /// The posted press reached the event tap. True when it may go on to
    /// the Dock; the release then follows it.
    public mutating func postedPressArrived() -> Bool {
        guard abandoned == 0 else {
            abandoned -= 1
            return false
        }
        phase = .none
        return true
    }

    /// The button went up. Returns the action to run, and the release then
    /// stays away from the Dock. Nil when the Dock has the press.
    public mutating func released() -> Click? {
        defer { phase = .none }
        switch phase {
        case .none, .passed:
            return nil
        case .held(let click):
            return click
        case .posted(let click):
            abandoned += 1
            return click
        }
    }
}
