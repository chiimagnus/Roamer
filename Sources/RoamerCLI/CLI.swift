import Foundation
import RoamerCore

struct CLI {
    private let simulator = SimulatorService()

    private static let recordUsage = """
    roamer record <duration-sec> <new-output-dir> [--size WIDTHxHEIGHT] [--fps N]
                  [--codec hevc|h264] [--bitrate BPS] [--native] [--keep-raw]
      Defaults: fit within 1920x1080, 30 fps, HEVC, target video bitrate 4000000 bit/s; no upscaling.
      --native uses original pixel dimensions and display refresh rate; encoding remains lossy and real-time. Codec is configurable.
      --fps cannot exceed the actual Simulator display refresh rate; no synthetic frames.
      --keep-raw retains the original PCM WAV; no intermediate video is generated.
      After recording.json reaches state=recording, send SIGUSR1 to this roamer process to finish early.
      SIGINT/SIGTERM cancel recording.
    """

    func run(arguments: [String]) async throws {
        guard let command = arguments.first else {
            print(Self.help)
            return
        }

        let rest = Array(arguments.dropFirst())

        switch command {
        case "--version":
            guard rest.isEmpty else {
                throw RoamerError.message("--version does not accept extra arguments")
            }
            print(RoamerVersion.display)

        case "help", "-h", "--help":
            guard rest.isEmpty else {
                throw RoamerError.message("help does not accept extra arguments")
            }
            print(Self.help)

        case "status":
            try requireCount(rest, 0, usage: "roamer status")
            let device = try simulator.bootedAVP()
            print("UDID=\(device.udid)")

        case "audio":
            guard let subcommand = rest.first else {
                throw RoamerError.message("Usage: roamer audio <status|capture>")
            }
            let audioArguments = Array(rest.dropFirst())
            switch subcommand {
            case "status":
                try requireCount(audioArguments, 0, usage: "roamer audio status")
                print(try SimulatorAudioStatus.current().json())
            case "capture":
                try requireCount(
                    audioArguments,
                    2,
                    usage: "roamer audio capture <duration-sec> <new-output-dir>"
                )
                let duration = try parseDouble(audioArguments[0], name: "duration-sec")
                print(try SimulatorAudioCaptureCommand.run(
                    requestedDurationSeconds: duration,
                    outputPath: audioArguments[1]
                ))
            default:
                throw RoamerError.message(
                    "Unknown audio subcommand: \(subcommand)\nUsage: roamer audio <status|capture>"
                )
            }

        case "record":
            if rest == ["--help"] || rest == ["-h"] {
                print(Self.recordUsage)
                return
            }
            guard rest.count >= 2 else {
                throw RoamerError.message("Usage: \(Self.recordUsage)")
            }
            let duration = try parseDouble(rest[0], name: "duration-sec")
            let options = try SimulatorRecordingOptions(arguments: Array(rest.dropFirst(2)))
            print(try await SimulatorRecordingCommand.run(
                requestedDurationSeconds: duration,
                outputPath: rest[1],
                options: options
            ))

        case "screenshot":
            guard rest.count <= 1 else {
                throw RoamerError.message("Usage: roamer screenshot [path]")
            }
            let path = rest.first ?? "/tmp/avp-simulator.png"
            let device = try simulator.bootedAVP()
            try simulator.screenshot(path, from: device)
            print(path)

        case "observe":
            guard rest.count == 2 || (rest.count == 3 && rest[2] == "--debug") else {
                throw RoamerError.message("Usage: roamer observe <bundle-id> <new-output-dir> [--debug]")
            }
            print(try SimulatorObservation.capture(
                bundleID: rest[0],
                outputPath: rest[1],
                debugVisualization: rest.count == 3
            ))

        case "press":
            try requireCount(rest, 2, usage: "roamer press <bundle-id> <node-id>")
            try SimulatorAccessibility.press(bundleID: rest[0], nodeID: rest[1])
            print("simulator accessibility press: ok")

        case "scene":
            try requireCount(rest, 2, usage: "roamer scene <bundle-id> <new-output-dir>")
            print(try SimulatorSceneSnapshot.capture(bundleID: rest[0], outputPath: rest[1]))

        case "launch":
            try requireCount(rest, 1, usage: "roamer launch <bundle-id>")
            let device = try simulator.bootedAVP()
            let output = try simulator.launch(rest[0], on: device)
            if !output.isEmpty {
                print(output)
            }

        case "wait":
            guard rest.count == 1 || rest.count == 2 else {
                throw RoamerError.message("Usage: roamer wait <bundle-id> [timeout-sec]")
            }
            let timeout = try rest.count == 2
                ? parseDouble(rest[1], name: "timeout-sec")
                : SimulatorAccessibility.defaultWaitTimeoutSeconds
            let pid = try SimulatorAccessibility.wait(bundleID: rest[0], timeoutSeconds: timeout)
            print("simulator accessibility ready: PID=\(pid)")

        case "terminate":
            try requireCount(rest, 1, usage: "roamer terminate <bundle-id>")
            let device = try simulator.bootedAVP()
            try simulator.terminate(rest[0], on: device)

        case "reboot":
            try requireCount(rest, 0, usage: "roamer reboot")
            let device = try simulator.bootedAVP()
            try simulator.reboot(device)
            print("rebooted \(device.udid)")

        case "home":
            try requireCount(rest, 0, usage: "roamer home")
            let device = try simulator.bootedAVP()
            let input = try SimulatorHIDController(udid: device.udid)
            try input.home()
            print("simulator home: ok")

        case "pose":
            try requireCount(
                rest,
                6,
                usage: "roamer pose <x-m> <y-m> <z-m> <yaw-deg> <pitch-deg> <roll-deg>"
            )
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let z = try parseDouble(rest[2], name: "z")
            let yaw = try parseDouble(rest[3], name: "yaw")
            let pitch = try parseDouble(rest[4], name: "pitch")
            let roll = try parseDouble(rest[5], name: "roll")
            let device = try simulator.bootedAVP()
            let input = try SimulatorHIDController(udid: device.udid)
            let headPose = try input.pose(
                x: x,
                y: y,
                z: z,
                yawDegrees: yaw,
                pitchDegrees: pitch,
                rollDegrees: roll
            )
            try simulator.saveHeadPose(headPose, for: device)
            print("simulator pose: ok")

        case "crown":
            try requireCount(rest, 1, usage: "roamer crown <delta>")
            let delta = try parseInt(rest[0], name: "delta")
            let device = try simulator.bootedAVP()
            let crown = try SimulatorCrownController(udid: device.udid)
            try crown.rotate(delta: delta)
            print("simulator crown: ok")

        case "indicator":
            try requireCount(rest, 1, usage: "roamer indicator <on|off>")
            let visible: Bool
            switch rest[0] {
            case "on": visible = true
            case "off": visible = false
            default: throw RoamerError.message("indicator must be on or off: \(rest[0])")
            }
            let device = try simulator.bootedAVP(showDefaultIndicator: false)
            _ = try SimulatorControlIndicator(udid: device.udid, visible: visible)
            print("simulator control indicator: \(visible ? "on" : "off")")

        case "key":
            try requireCount(rest, 1, usage: "roamer key <key|modifier+key>")
            let chord = try KeyboardChord(rest[0])
            let device = try simulator.bootedAVP()
            let input = try SimulatorHIDController(udid: device.udid)
            try input.keyChord(chord.usageCodes)
            print("simulator key: ok")

        case "type":
            try requireCount(rest, 1, usage: "roamer type <text>")
            let plan = try KeyboardTextPlan(rest[0])
            let device = try simulator.bootedAVP()
            let inputMode = try simulator.keyboardInputMode(for: device)
            guard inputMode.supportsVerifiedTextTyping else {
                throw RoamerError.message(
                    "roamer type supports only the verified visionOS English (US) input mode; current mode: \(inputMode.identifier). Switch input modes manually inside the Simulator. Roamer does not switch them automatically."
                )
            }
            let input = try SimulatorHIDController(udid: device.udid)
            try input.typeText(plan)
            print("simulator type: ok")

        case "gaze":
            try requireCount(rest, 2, usage: "roamer gaze <x-px> <y-px>")
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.gaze(x: x, y: y, geometry: geometry)
            print("simulator gaze: ok")

        case "click":
            let parsed = try parseHandOption(rest)
            try requireCount(
                parsed.arguments,
                2,
                usage: "roamer click <x-px> <y-px> [--hand left|right]"
            )
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.click(x: x, y: y, hand: parsed.hand, geometry: geometry)
            print("simulator click: ok")

        case "long-press":
            let parsed = try parseHandOption(rest)
            guard parsed.arguments.count == 2 || parsed.arguments.count == 3 else {
                throw RoamerError.message(
                    "Usage: roamer long-press <x-px> <y-px> [duration-ms] [--hand left|right]"
                )
            }
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let duration = try parsed.arguments.count == 3
                ? parseDouble(parsed.arguments[2], name: "duration-ms")
                : 700
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.longPress(
                x: x,
                y: y,
                durationMilliseconds: duration,
                hand: parsed.hand,
                geometry: geometry
            )
            print("simulator long-press: ok")

        case "double-click":
            let parsed = try parseHandOption(rest)
            try requireCount(
                parsed.arguments,
                2,
                usage: "roamer double-click <x-px> <y-px> [--hand left|right]"
            )
            let x = try parseDouble(parsed.arguments[0], name: "x")
            let y = try parseDouble(parsed.arguments[1], name: "y")
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.doubleClick(x: x, y: y, hand: parsed.hand, geometry: geometry)
            print("simulator double-click: ok")

        case "magnify":
            guard rest.count == 3 || rest.count == 4 else {
                throw RoamerError.message(
                    "Usage: roamer magnify <x-px> <y-px> <scale> [duration-ms]"
                )
            }
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let scale = try parseDouble(rest[2], name: "scale")
            let duration = try rest.count == 4
                ? parseDouble(rest[3], name: "duration-ms")
                : 500
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.magnify(
                x: x,
                y: y,
                scale: scale,
                durationMilliseconds: duration,
                geometry: geometry
            )
            print("simulator magnify: ok")

        case "rotate":
            guard rest.count == 3 || rest.count == 4 else {
                throw RoamerError.message(
                    "Usage: roamer rotate <x-px> <y-px> <degrees> [duration-ms]"
                )
            }
            let x = try parseDouble(rest[0], name: "x")
            let y = try parseDouble(rest[1], name: "y")
            let degrees = try parseDouble(rest[2], name: "degrees")
            let duration = try rest.count == 4
                ? parseDouble(rest[3], name: "duration-ms")
                : 500
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.rotate(
                x: x,
                y: y,
                degrees: degrees,
                durationMilliseconds: duration,
                geometry: geometry
            )
            print("simulator rotate: ok")

        case "drag":
            let parsed = try parseHandOption(rest)
            guard parsed.arguments.count == 4 || parsed.arguments.count == 5 else {
                throw RoamerError.message(
                    "Usage: roamer drag <from-x> <from-y> <to-x> <to-y> [duration-ms] [--hand left|right]"
                )
            }
            let fromX = try parseDouble(parsed.arguments[0], name: "from-x")
            let fromY = try parseDouble(parsed.arguments[1], name: "from-y")
            let toX = try parseDouble(parsed.arguments[2], name: "to-x")
            let toY = try parseDouble(parsed.arguments[3], name: "to-y")
            let duration = try parsed.arguments.count == 5
                ? parseDouble(parsed.arguments[4], name: "duration-ms")
                : 500
            let device = try simulator.bootedAVP()
            let geometry = try simulator.displayGeometry(for: device)
            let input = try spatialInput(for: device)
            try input.drag(
                fromX: fromX,
                fromY: fromY,
                toX: toX,
                toY: toY,
                durationMilliseconds: duration,
                hand: parsed.hand,
                geometry: geometry
            )
            print("simulator drag: ok")

        default:
            throw RoamerError.message("Unknown command: \(command)\n\n\(Self.help)")
        }
    }

    private func spatialInput(
        for device: SimulatorDevice
    ) throws -> SimulatorHIDController {
        let headPose = try simulator.headPose(for: device)
        return try SimulatorHIDController(
            udid: device.udid,
            headPose: headPose
        )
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

    static let help = """
    roamer — Control Apple Vision Pro Simulator directly

    Usage:
      roamer --version
      roamer status
      roamer audio status
      roamer audio capture <duration-sec> <new-output-dir>
      \(recordUsage)
      roamer screenshot [path]
      roamer observe <bundle-id> <new-output-dir> [--debug]
      roamer press <bundle-id> <node-id>
      roamer scene <bundle-id> <new-output-dir>
      roamer launch <bundle-id>
      roamer wait <bundle-id> [timeout-sec]
      roamer terminate <bundle-id>
      roamer reboot
      roamer home
      roamer pose <x-m> <y-m> <z-m> <yaw-deg> <pitch-deg> <roll-deg>
      roamer crown <delta>
      roamer indicator <on|off>
      roamer key <key|modifier+key>
      roamer type <text>
      roamer gaze <x-px> <y-px>
      roamer click <x-px> <y-px> [--hand left|right]
      roamer long-press <x-px> <y-px> [duration-ms] [--hand left|right]
      roamer double-click <x-px> <y-px> [--hand left|right]
      roamer magnify <x-px> <y-px> <scale> [duration-ms]
      roamer rotate <x-px> <y-px> <degrees> [duration-ms]
      roamer drag <from-x> <from-y> <to-x> <to-y> [duration-ms] [--hand left|right]

    key supports Return/Escape/Delete/Tab/Space, arrow keys, letters, digits, and Shift/Control/Option chords.
    audio status reads the current Simulator input/output routes, effective host devices, and available host audio devices; it does not change routes.
    audio capture captures only the current AVP Simulator output. The source set is frozen at startup; the output directory must not exist.
    record reads the Simulator framebuffer directly, hardware-encodes in real time, and writes synchronized Simulator-only audio and video to MOV. The output directory must not exist.
    type supports letters, digits, and spaces in the verified visionOS English (US) input mode. It does not switch input modes.
    Command modifier input through Roamer is not supported on Xcode 27 Apple Vision Pro Simulator.
    crown accepts delta -20...20, requesting a relative change of delta × 0.05. The Simulator determines the resulting immersion level.
    Roamer enables native XROS Show Gaze Target by default. indicator off is temporary; the next ordinary binding enables it again. No custom overlay is drawn.
    click/long-press/double-click/drag use the right hand by default; --hand left selects the left hand.
    gaze/click/long-press/double-click/magnify/rotate/drag use original pixels from the latest roamer screenshot.
    observe saves the actual screenshot and native AX of the specified running App. --debug captures native XYZ axes and bounds after render synchronization, then restores original settings. Use a new directory with an existing parent; the App is not launched automatically.
    press performs native Press on a current-PID AX node using the node-id returned by observe. Nodes from an old PID are rejected.
    wait requires readable native AX for the current running instance. Default timeout: 30 seconds; range: 0.1...300. It does not launch the App.
    scene briefly attaches to and pauses the target, then detaches. It outputs native entities, a real screenshot, and bounds overview/three orthographic views. It does not take over an existing debugger.
    AX frames are unconverted platform/window coordinates, not screenshot pixels or XYZ. Do not use them as click coordinates. Channel failures are recorded in observation.json.
    Roamer does not operate Device Hub, move the macOS pointer, or steal macOS focus.
    """
}
