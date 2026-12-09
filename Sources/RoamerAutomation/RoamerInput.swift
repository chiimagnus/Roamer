/// Original pixels in the entire Simulator screenshot, not AX coordinates.
public struct RoamerPixel: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public enum RoamerHand: String, Codable, Sendable { case left, right }

/// The same native inputs and units as the CLI. Durations are milliseconds.
public enum RoamerInput: Codable, Equatable, Sendable {
    case gaze(RoamerPixel)
    case click(RoamerPixel, hand: RoamerHand = .right)
    case doubleClick(RoamerPixel, hand: RoamerHand = .right)
    case longPress(RoamerPixel, durationMilliseconds: Double, hand: RoamerHand = .right)
    case drag(from: RoamerPixel, to: RoamerPixel, durationMilliseconds: Double, hand: RoamerHand = .right)
    case magnify(at: RoamerPixel, scale: Double, durationMilliseconds: Double)
    case rotate(at: RoamerPixel, degrees: Double, durationMilliseconds: Double)
    /// The existing CLI chord syntax, e.g. "shift+a".
    case key(String)
    /// English (US) input only, as in the CLI. Does not change keyboard mode.
    case typeText(String)
}
