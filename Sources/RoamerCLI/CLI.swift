import Foundation
import RoamerCore

struct CLI {
    private let simulator: SimulatorService

    static func run(arguments: [String]) async throws {
        let selection = try CLICommand.parseTarget(arguments)
        try await CLI(simulator: SimulatorService(
            udid: selection.udid, deviceSetPath: selection.deviceSetPath
        )).execute(arguments: selection.arguments, hasDeviceSelector: selection.udid != nil)
    }

    private func execute(arguments: [String], hasDeviceSelector: Bool) async throws {
        guard let first = arguments.first else {
            print(CLICommand.rootHelp)
            return
        }
        if first == "--version" {
            guard arguments.count == 1 else {
                throw RoamerError.message("--version does not accept extra arguments")
            }
            print(RoamerVersion.display)
            return
        }
        if CLICommand.isHelpFlag(first) {
            try requireCount(Array(arguments.dropFirst()), 0, usage: "roamer --help")
            print(CLICommand.rootHelp)
            return
        }
        if first == "help" {
            print(try CLICommand.help(for: Array(arguments.dropFirst())))
            return
        }

        let (command, rest) = try CLICommand.resolve(arguments)
        if rest.count == 1, CLICommand.isHelpFlag(rest[0]) {
            print(command.help)
            return
        }
        if command == .audio, rest.first == "help" {
            print(try CLICommand.help(for: ["audio"] + rest.dropFirst()))
            return
        }
        if rest.contains(where: CLICommand.isHelpFlag) {
            throw RoamerError.message("Help must follow the command path without other arguments.\nUsage: \(command.usage)")
        }

        switch command {
        case .devices:
            try requireCount(rest, 0, usage: command.usage)
            guard !hasDeviceSelector else {
                throw RoamerError.message("devices does not accept --device; use --device-set to select an inventory.")
            }
            print(try simulator.devicesJSON())

        case .status:
            try requireCount(rest, 0, usage: command.usage)
            let device = try simulator.bootedAVP()
            print("UDID=\(device.udid)")

        case .audio:
            if let subcommand = rest.first {
                throw RoamerError.message("Unknown audio subcommand: \(subcommand)\nUsage: \(command.usage)")
            }
            throw RoamerError.message("Usage: \(command.usage)")

        case .audioStatus:
            try requireCount(rest, 0, usage: command.usage)
            print(try SimulatorAudioStatus.current(simulator: simulator).json())

        case .audioCapture:
            try requireCount(rest, 2, usage: command.usage)
            let duration = try parseDouble(rest[0], name: "duration-sec")
            print(try SimulatorAudioCaptureCommand.run(
                simulator: simulator,
                requestedDurationSeconds: duration,
                outputPath: rest[1]
            ))

        case .record:
            guard rest.count >= 2 else {
                throw RoamerError.message("Usage: \(command.usage)")
            }
            let duration = try parseDouble(rest[0], name: "duration-sec")
            let options = try SimulatorRecordingOptions(arguments: Array(rest.dropFirst(2)))
            print(try await SimulatorRecordingCommand.run(
                simulator: simulator,
                requestedDurationSeconds: duration,
                outputPath: rest[1],
                options: options
            ))

        case .testSession:
            guard rest.count == 2 || rest.count == 3 else { throw RoamerError.message("Usage: \(command.usage)") }
            guard hasDeviceSelector else {
                throw RoamerError.message("test-session requires an explicit --device")
            }
            try AutomationHost.run(simulator: simulator, bundleID: rest[0], socketPath: rest[1],
                                   recordingPath: rest.count == 3 ? rest[2] : nil)

        case .screenshot:
            guard rest.count <= 1 else {
                throw RoamerError.message("Usage: \(command.usage)")
            }
            let device = try simulator.bootedAVP()
            let path = rest.first ?? device.defaultScreenshotPath
            try simulator.screenshot(path, from: device)
            print(path)

        case .observe:
            guard rest.count == 2 || (rest.count == 3 && rest[2] == "--debug") else {
                throw RoamerError.message("Usage: \(command.usage)")
            }
            print(try SimulatorObservation.capture(
                simulator: simulator,
                bundleID: rest[0],
                outputPath: rest[1],
                debugVisualization: rest.count == 3
            ))

        case .press:
            try requireCount(rest, 2, usage: command.usage)
            try SimulatorAccessibility.press(simulator: simulator, bundleID: rest[0], nodeID: rest[1])
            print("simulator accessibility press: ok")

        case .scene:
            try requireCount(rest, 2, usage: command.usage)
            print(try SimulatorSceneSnapshot.capture(simulator: simulator, bundleID: rest[0], outputPath: rest[1]))

        case .launch:
            try requireCount(rest, 1, usage: command.usage)
            let device = try simulator.bootedAVP()
            let output = try simulator.launch(rest[0], on: device)
            if !output.isEmpty {
                print(output)
            }

        case .wait:
            guard rest.count == 1 || rest.count == 2 else {
                throw RoamerError.message("Usage: \(command.usage)")
            }
            let timeout = try rest.count == 2
                ? parseDouble(rest[1], name: "timeout-sec")
                : SimulatorAccessibility.defaultWaitTimeoutSeconds
            let pid = try SimulatorAccessibility.wait(simulator: simulator, bundleID: rest[0], timeoutSeconds: timeout)
            print("simulator accessibility ready: PID=\(pid)")

        case .terminate:
            try requireCount(rest, 1, usage: command.usage)
            let device = try simulator.bootedAVP()
            try simulator.terminate(rest[0], on: device)

        case .reboot:
            try requireCount(rest, 0, usage: command.usage)
            let device = try simulator.bootedAVP()
            try simulator.reboot(device)
            print("rebooted \(device.udid)")

        case .home:
            try requireCount(rest, 0, usage: command.usage)
            let device = try simulator.bootedAVP()
            try withInterruptibleInput(for: device) { interruption in
                try SimulatorHIDController(device: device, interruption: interruption).home()
            }
            print("simulator home: ok")

        case .pose:
            try requireCount(
                rest,
                6,
                usage: command.usage
            )
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let z = try parseDouble(rest[2], name: "z")
            let yaw = try parseDouble(rest[3], name: "yaw")
            let pitch = try parseDouble(rest[4], name: "pitch")
            let roll = try parseDouble(rest[5], name: "roll")
            let headPose = try HeadPose.make(
                x: x, y: y, z: z, yawDegrees: yaw, pitchDegrees: pitch, rollDegrees: roll
            )
            let device = try simulator.bootedAVP()
            try InputInterruption.withSignalHandling { _ in
                try simulator.setHeadPose(headPose, for: device)
            }
            print("simulator pose: ok")

        case .handoff:
            guard rest.isEmpty || rest == ["--dry-run"] else {
                throw RoamerError.message("Usage: \(command.usage)")
            }
            let device = try simulator.bootedAVP()
            if rest == ["--dry-run"] {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let target = try simulator.nativeHeadPose(for: device)
                print(String(decoding: try encoder.encode(target), as: UTF8.self))
            } else {
                try InputInterruption.withSignalHandling { _ in
                    try simulator.handoff(device)
                }
                print("simulator handoff: native camera pose restored")
            }

        case .crown:
            try requireCount(rest, 1, usage: command.usage)
            let delta = try parseInt(rest[0], name: "delta")
            let device = try simulator.bootedAVP()
            try simulator.withInputLock(for: device) {
                try SimulatorCrownController(device: device).rotate(delta: delta)
            }
            print("simulator crown: ok")

        case .indicator:
            try requireCount(rest, 1, usage: command.usage)
            let visible: Bool
            switch rest[0] {
            case "on": visible = true
            case "off": visible = false
            default: throw RoamerError.message("indicator must be on or off: \(rest[0])")
            }
            let device = try simulator.bootedAVP()
            try simulator.withInputLock(for: device) {
                _ = try SimulatorControlIndicator(device: device, visible: visible)
            }
            print("simulator control indicator: \(visible ? "on" : "off")")

        case .key:
            try requireCount(rest, 1, usage: command.usage)
            let chord = try KeyboardChord(rest[0])
            let device = try simulator.bootedAVP()
            try withInterruptibleInput(for: device) { interruption in
                try SimulatorHIDController(device: device, interruption: interruption).keyChord(chord.usageCodes)
            }
            print("simulator key: ok")

        case .type:
            try requireCount(rest, 1, usage: command.usage)
            let plan = try KeyboardTextPlan(rest[0])
            let device = try simulator.bootedAVP()
            try withInterruptibleInput(for: device) { interruption in
                let inputMode = try simulator.keyboardInputMode(for: device)
                guard inputMode.supportsVerifiedTextTyping else {
                    throw RoamerError.message(
                        "roamer type supports only the verified visionOS English (US) input mode; current mode: \(inputMode.identifier). Explicitly select English (US) inside the Simulator; key control+space may switch to another configured mode. Roamer does not switch modes automatically."
                    )
                }
                try SimulatorHIDController(device: device, interruption: interruption).typeText(plan)
            }
            print("simulator type: ok")

        case .gaze:
            try requireCount(rest, 2, usage: command.usage)
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.gaze(x: x, y: y, geometry: geometry)
            }
            print("simulator gaze: ok")

        case .click:
            let parsed = try parseHandOption(rest)
            try requireCount(
                parsed.arguments,
                2,
                usage: command.usage
            )
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.click(x: x, y: y, hand: parsed.hand, geometry: geometry)
            }
            print("simulator click: ok")

        case .longPress:
            let parsed = try parseHandOption(rest)
            guard parsed.arguments.count == 2 || parsed.arguments.count == 3 else {
                throw RoamerError.message(
                    "Usage: \(command.usage)"
                )
            }
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let duration = try parsed.arguments.count == 3
                ? parseDouble(parsed.arguments[2], name: "duration-ms")
                : CLICommand.defaultLongPressMilliseconds
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.longPress(
                    x: x,
                    y: y,
                    durationMilliseconds: duration,
                    hand: parsed.hand,
                    geometry: geometry
                )
            }
            print("simulator long-press: ok")

        case .doubleClick:
            let parsed = try parseHandOption(rest)
            try requireCount(
                parsed.arguments,
                2,
                usage: command.usage
            )
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.doubleClick(x: x, y: y, hand: parsed.hand, geometry: geometry)
            }
            print("simulator double-click: ok")

        case .magnify:
            guard rest.count == 3 || rest.count == 4 else {
                throw RoamerError.message(
                    "Usage: \(command.usage)"
                )
            }
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let scale = try parseDouble(rest[2], name: "scale")
            let duration = try rest.count == 4
                ? parseDouble(rest[3], name: "duration-ms")
                : CLICommand.defaultGestureMilliseconds
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.magnify(
                    x: x,
                    y: y,
                    scale: scale,
                    durationMilliseconds: duration,
                    geometry: geometry
                )
            }
            print("simulator magnify: ok")

        case .rotate:
            guard rest.count == 3 || rest.count == 4 else {
                throw RoamerError.message(
                    "Usage: \(command.usage)"
                )
            }
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let degrees = try parseDouble(rest[2], name: "degrees")
            let duration = try rest.count == 4
                ? parseDouble(rest[3], name: "duration-ms")
                : CLICommand.defaultGestureMilliseconds
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.rotate(
                    x: x,
                    y: y,
                    degrees: degrees,
                    durationMilliseconds: duration,
                    geometry: geometry
                )
            }
            print("simulator rotate: ok")

        case .drag:
            let parsed = try parseHandOption(rest)
            guard parsed.arguments.count == 4 || parsed.arguments.count == 5 else {
                throw RoamerError.message(
                    "Usage: \(command.usage)"
                )
            }
            let fromX = try parseDouble(parsed.arguments[0], name: "from-x")
            let fromY = try parseDouble(parsed.arguments[1], name: "from-y")
            let toX = try parseDouble(parsed.arguments[2], name: "to-x")
            let toY = try parseDouble(parsed.arguments[3], name: "to-y")
            let duration = try parsed.arguments.count == 5
                ? parseDouble(parsed.arguments[4], name: "duration-ms")
                : CLICommand.defaultGestureMilliseconds
            let device = try simulator.bootedAVP()
            try withSpatialInput(for: device) { input, geometry in
                try input.drag(
                    fromX: fromX,
                    fromY: fromY,
                    toX: toX,
                    toY: toY,
                    durationMilliseconds: duration,
                    hand: parsed.hand,
                    geometry: geometry
                )
            }
            print("simulator drag: ok")
        }
    }

    private func withInterruptibleInput(
        for device: SimulatorDevice,
        _ operation: (InputInterruption) throws -> Void
    ) throws {
        try InputInterruption.withSignalHandling { interruption in
            try simulator.withInputLock(for: device) {
                try interruption.check()
                try operation(interruption)
            }
        }
    }

    private func withSpatialInput(
        for device: SimulatorDevice,
        _ operation: (SimulatorHIDController, DisplayGeometry) throws -> Void
    ) throws {
        try withInterruptibleInput(for: device) { interruption in
            let geometry = try simulator.displayGeometry(for: device)
            let headPose = try simulator.headPose(for: device)
            let input = try SimulatorHIDController(
                device: device, headPose: headPose, interruption: interruption
            )
            try operation(input, geometry)
        }
    }

    private func parseHandOption(
        _ arguments: [String]
    ) throws -> (arguments: [String], hand: HandSide) {
        var positional: [String] = []
        var hand = HandSide.right
        var hasHandOption = false
        var index = 0

        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--hand" {
                guard !hasHandOption, index + 1 < arguments.count else {
                    throw RoamerError.message("Specify --hand left or --hand right only once")
                }
                hand = try parseHand(arguments[index + 1])
                hasHandOption = true
                index += 2
                continue
            }
            if argument.hasPrefix("--") {
                throw RoamerError.message("Unknown option: \(argument)")
            }
            positional.append(argument)
            index += 1
        }

        return (positional, hand)
    }

    private func parseHand(_ value: String) throws -> HandSide {
        switch value {
        case "left": .left
        case "right": .right
        default:
            throw RoamerError.message("hand must be left or right: \(value)")
        }
    }

    private func requireCount(
        _ arguments: [String],
        _ expected: Int,
        usage: String
    ) throws {
        guard arguments.count == expected else {
            throw RoamerError.message("Usage: \(usage)")
        }
    }

    private func parseDouble(_ value: String, name: String) throws -> Double {
        guard let result = Double(value), result.isFinite else {
            throw RoamerError.message("\(name) must be a finite number: \(value)")
        }
        return result
    }

    private func parseInt(_ value: String, name: String) throws -> Int {
        guard let result = Int(value) else {
            throw RoamerError.message("\(name) must be an integer: \(value)")
        }
        return result
    }
}
