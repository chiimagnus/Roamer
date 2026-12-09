import RoamerAutomation
import RoamerCore

/// Shared CLI and scoped automation dispatch; the caller owns the device lock.
enum SimulatorInputCommand {
    static func perform(_ input: RoamerInput, simulator: SimulatorService, device: SimulatorDevice,
                                interruption: InputInterruption, showNativeIndicator: Bool = true) throws {
        func hand(_ value: RoamerHand) -> HandSide { value == .left ? .left : .right }
        try interruption.check()
        switch input {
        case let .key(specification):
            let chord = try KeyboardChord(specification)
            try SimulatorHIDController(device: device, interruption: interruption).keyChord(chord.usageCodes)
        case let .typeText(text):
            let plan = try KeyboardTextPlan(text)
            let mode = try simulator.keyboardInputMode(for: device)
            guard mode.supportsVerifiedTextTyping else {
                throw RoamerError.message("roamer type supports only the verified visionOS English (US) input mode; current mode: \(mode.identifier). Explicitly select English (US) inside the Simulator; key control+space may switch to another configured mode. Roamer does not switch modes automatically.")
            }
            try SimulatorHIDController(device: device, interruption: interruption).typeText(plan)
        default:
            let geometry = try simulator.displayGeometry(for: device)
            let controller = try SimulatorHIDController(device: device, headPose: simulator.headPose(for: device),
                                                        interruption: interruption, showNativeIndicator: showNativeIndicator)
            switch input {
            case let .gaze(point):
                try controller.gaze(x: point.x, y: point.y, geometry: geometry)
            case let .click(point, side):
                try controller.click(x: point.x, y: point.y, hand: hand(side), geometry: geometry)
            case let .doubleClick(point, side):
                try controller.doubleClick(x: point.x, y: point.y, hand: hand(side), geometry: geometry)
            case let .longPress(point, duration, side):
                try controller.longPress(x: point.x, y: point.y, durationMilliseconds: duration, hand: hand(side), geometry: geometry)
            case let .drag(from, to, duration, side):
                try controller.drag(fromX: from.x, fromY: from.y, toX: to.x, toY: to.y,
                                    durationMilliseconds: duration, hand: hand(side), geometry: geometry)
            case let .magnify(point, scale, duration):
                try controller.magnify(x: point.x, y: point.y, scale: scale, durationMilliseconds: duration, geometry: geometry)
            case let .rotate(point, degrees, duration):
                try controller.rotate(x: point.x, y: point.y, degrees: degrees, durationMilliseconds: duration, geometry: geometry)
            case .key, .typeText: preconditionFailure("Keyboard input already handled")
            }
        }
        try interruption.check()
    }
}
