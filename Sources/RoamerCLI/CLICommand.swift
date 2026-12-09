import Foundation
import RoamerCore

/// The command identity used by dispatch, discovery, detailed help, and usage errors.
enum CLICommand: String, CaseIterable {
    case devices, status, launch, wait, terminate, reboot
    case screenshot, observe, press, scene
    case test
    case testSession = "test-session"
    case home, pose, handoff, crown, indicator, key, type, gaze, click
    case longPress = "long-press"
    case doubleClick = "double-click"
    case drag, magnify, rotate
    case audio
    case audioStatus = "audio status"
    case audioCapture = "audio capture"
    case record

    private struct Definition {
        let summary: String
        var arguments = ""
        var options = ""
        var body = ""
    }

    private var words: [String] { rawValue.split(separator: " ").map(String.init) }

    private var children: [Self] {
        Self.allCases.filter { $0.words.count == words.count + 1 && $0.words.starts(with: words) }
    }

    private static var roots: [Self] {
        allCases.filter { $0.words.count == 1 }
    }

    static let defaultLongPressMilliseconds = 700.0
    static let defaultGestureMilliseconds = 500.0

    private static let helpOptions = """
      -h, --help     Print help without executing the command.
    """

    private static let targetOptions = """
      --device <udid>       Select a booted AVP Simulator by exact UDID.
      --device-set <path>   Use an existing CoreSimulator device set directory.
    """

    /// Global options are a prefix, so positional text and paths are never
    /// reinterpreted as device selectors. No lookup is needed for help.
    static func parseTarget(_ arguments: [String]) throws -> (arguments: [String], udid: UUID?, deviceSetPath: String?) {
        var index = 0
        var udid: UUID?
        var deviceSetPath: String?
        while index < arguments.count {
            let option = arguments[index]
            guard option == "--device" || option == "--device-set" else { break }
            guard index + 1 < arguments.count, !arguments[index + 1].isEmpty,
                  !arguments[index + 1].hasPrefix("--") else {
                throw RoamerError.message("\(option) requires a value")
            }
            let value = arguments[index + 1]
            if option == "--device" {
                guard udid == nil else { throw RoamerError.message("Specify --device only once") }
                guard let id = UUID(uuidString: value) else {
                    throw RoamerError.message("--device requires an exact Simulator UDID, not a name or booted alias")
                }
                udid = id
            } else {
                guard deviceSetPath == nil else { throw RoamerError.message("Specify --device-set only once") }
                deviceSetPath = value
            }
            index += 2
        }
        return (Array(arguments.dropFirst(index)), udid, deviceSetPath)
    }

    static func isHelpFlag(_ argument: String) -> Bool {
        argument == "--help" || argument == "-h"
    }

    /// Resolve only whole argument tokens, preferring the complete subcommand path.
    static func resolve(_ arguments: [String]) throws -> (command: Self, rest: [String]) {
        guard let command = allCases.filter({ arguments.starts(with: $0.words) })
            .max(by: { $0.words.count < $1.words.count }) else {
            throw RoamerError.message("Unknown command: \(arguments.first ?? "")\n\n\(rootHelp)")
        }
        return (command, Array(arguments.dropFirst(command.words.count)))
    }

    static func help(for path: [String]) throws -> String {
        if path.isEmpty { return rootHelp }
        let (command, rest) = try resolve(path)
        guard rest.isEmpty else {
            throw RoamerError.message("Unknown help path: \(path.joined(separator: " "))\nUsage: \(command.usage)")
        }
        return command.help
    }

    private static func commandList(_ commands: [Self]) -> String {
        let entries = commands.map { (name: $0.words.last!, summary: $0.definition.summary) }
        let width = max(15, (entries.map { $0.name.count }.max() ?? 0) + 2)
        return entries.map {
            "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + $0.summary
        }.joined(separator: "\n")
    }

    static var rootHelp: String {
        """
        Roamer — Control Apple Vision Pro Simulator directly

        Usage: roamer [global-options] <command> [arguments] [options]

        Commands:
        \(commandList(roots))
          help           Print help for a command or subcommand.

        Options:
          --version      Print the installed CLI version.
        \(targetOptions)
        \(helpOptions)

        Scope:
          Every operation targets one booted, supported AVP Simulator.
          With multiple booted devices, --device is required. No target is guessed.
          Physical Vision Pro, Mac Virtual Display and AirPlay are not control targets.
          Roamer never drives the Mac pointer, keyboard or Device Hub.

        Examples:
          roamer <command> --help
          roamer audio capture --help
          roamer help record

        Notes:
          Help and version do not require Xcode or a running Simulator.
          Use the help from the executable you actually run; installed releases may differ.
          Spatial gaze, gesture and pose commands enable native Show Gaze Target.
          Read-only device commands never change its visibility (see indicator --help).
          Gaze and gestures at the native camera need no handoff.
          After a separate pose override, use handoff before returning to manual control.
          SIGINT/SIGTERM stop held input and attempt release; do not blindly replay it.
          List devices with roamer devices; global selectors must precede the command.
          No persistent active device is stored.
          Verify app behavior independently of command success.
        """
    }

    var usage: String {
        let suffix = definition.arguments
        return "roamer " + rawValue + (suffix.isEmpty ? "" : " " + suffix)
    }

    var help: String {
        let detail = definition
        let childList = children.isEmpty ? "" : "\n\nCommands:\n" + Self.commandList(children)
            + "\n  help           Print help for a subcommand."
        return """
        \(detail.summary)

        Usage: \(usage)\(childList)

        Options:
        \(Self.helpOptions)\(detail.options.isEmpty ? "" : "\n" + detail.options)

        Global options (before the command):
        \(Self.targetOptions)\(detail.body.isEmpty ? "" : "\n\n" + detail.body)
        """
    }

    private static let pixelNotes = """
          Use original pixels from the latest roamer screenshot, with (0, 0) at the
          top left and coordinates inside the image. Refresh after pose or layout
          changes. Never use a scaled preview, AX nativeFrame, or scene XYZ.
          visionOS determines hit testing and foreground occlusion.
        """

    private static let handOption = "  --hand left|right    Select hand (default: right)."
    private static let durationNotes = "  Explicit duration must be finite, greater than 0 and at most 60000 ms."

    private var definition: Definition {
        switch self {
        case .devices:
            .init(summary: "List Apple Vision Pro Simulators in the selected device set", body: """
            Output:
              JSON array with udid, name, runtime, state, isAvailable and isSupported.
              Includes shutdown and unavailable AVP devices. Does not boot devices.

            Examples:
              roamer devices
              roamer --device-set /path/to/Devices devices

            Notes:
              Read-only inventory. Does not accept --device.
              Copy the exact UDID of a booted, supported device into a global --device option.
            """)
        case .status:
            .init(summary: "Identify the booted Simulator", body: """
            Output:
              UDID=<device-udid> on stdout.

            Notes:
              Select with --device if more than one supported AVP is booted. Read-only; does not
              change native gaze target visibility.
            """)
        case .launch:
            .init(summary: "Launch or activate an installed app", arguments: "<bundle-id>", body: """
            Arguments:
              <bundle-id>    Installed app's bundle identifier.

            Examples:
              roamer launch com.example.app

            Notes:
              Launch success does not establish Accessibility or input readiness.
              Use roamer wait for AX readiness, then inspect actual app state.
            """)
        case .wait:
            .init(summary: "Wait for readable Accessibility on the running app",
                  arguments: "<bundle-id> [timeout-sec]", body: """
            Arguments:
              <bundle-id>      Running app's bundle identifier.
              [timeout-sec]    One absolute timeout, 0.1...300 seconds (default: \(Int(SimulatorAccessibility.defaultWaitTimeoutSeconds))).

            Output:
              simulator accessibility ready: PID=<pid>

            Notes:
              Does not launch the app. A changed PID fails the wait. AX readiness
              does not prove keyboard focus or that the app's content is ready.
            """)
        case .terminate:
            .init(summary: "Terminate the specified app", arguments: "<bundle-id>", body: """
            Arguments:
              <bundle-id>    Running app's bundle identifier.

            Notes:
              Terminates the target app inside the Simulator. Do not terminate
              another session's app or interrupt unsaved work without permission.
            """)
        case .reboot:
            .init(summary: "Reboot the current Simulator", body: """
            Notes:
              Interrupts the entire Simulator, not just one app. Use only when
              authorized. The device UDID stays the same but boot identity changes;
              previously observed nodes and saved head pose are no longer current.
            """)
        case .test:
            .init(summary: "Run XCUITest with an automatically managed Roamer host",
                  arguments: "<bundle-id> [--output <directory>] -- <xcodebuild options>", body: """
            Example:
              roamer --device <udid> test com.example.App -- -project App.xcodeproj -scheme App

            Arguments:
              <bundle-id>  Target App bundle identifier.
              --output     New results directory (default: .build/roamer-tests/<UUID>).
              --           Separates Roamer arguments from Xcode options.

            Xcode options:
              -project or -workspace, -scheme (required), -configuration,
              -testPlan, -derivedDataPath, -clonedSourcePackagesDirPath, -jobs,
              -destination-timeout, -default-test-execution-time-allowance,
              -maximum-test-execution-time-allowance, -only-testing:<selector>,
              -skip-testing:<selector>, -onlyUsePackageVersionsFromResolvedFile,
              -skipPackageUpdates, -disableAutomaticPackageResolution, -quiet,
              and CODE_SIGNING_ALLOWED / ONLY_ACTIVE_ARCH build settings.

            Notes:
              Requires explicit --device in the default CoreSimulator device set.
              Roamer owns the destination, serial test execution, host, socket,
              test action and result bundle; do not specify these separately.
              Link the matching RoamerAutomation product only to the UI test target.
              Each withSession scope binds the running App and restores its camera.
              The host is available for successive scopes during the Xcode test run.
              Concurrent managed test runs on the same device fail before launch.
              No environment or socket configuration is required in the test.
              Results: test.xcresult and artifacts/ inside the output directory.
              Fails if Xcode fails, host recovery fails, or no session completes.
              Advanced custom runners can still use test-session directly.
            """)
        case .testSession:
            .init(summary: "Serve one local Swift automation test session",
                  arguments: "<bundle-id> <socket-path> [artifact-directory]", body: """
            Arguments:
              <bundle-id>    Running target App, bound to its actual PID.
              <socket-path>  New absolute Unix socket path in a private (0700) directory.
              [artifact-directory]  New host output root for recordings and structured captures.
                                    Required only for recording, observation and scene calls; existing paths are not overwritten.

            Notes:
              Requires global --device <udid>. Supports --device-set.
              Use the matching RoamerAutomation Swift product in the test target only.
              Pass TEST_RUNNER_ROAMER_SESSION_SOCKET=<socket-path> to xcodebuild.
              One same-user connection; binds device set, UDID, boot and App PID.
              Exits after the test scope, interruption, disconnect or timeout.
              Rejects existing camera overrides and concurrent Roamer input.
              The test camera scope preserves gaze target visibility.
              No host UI interaction, arbitrary command execution or network listener.
              See docs/testing.md for the integration and verification contract.
            """)
        case .screenshot:
            .init(summary: "Capture the entire Simulator display", arguments: "[path]", body: """
            Arguments:
              [path]    Output PNG path (default: device-specific temporary PNG).

            Output:
              The image path on stdout.

            Examples:
              roamer screenshot /tmp/avp-frame.png

            Notes:
              Use a fresh path to preserve earlier evidence. Gesture coordinates
              come from the original PNG, not macOS screen coordinates.
            """)
        case .observe:
            .init(summary: "Capture a screenshot and native Accessibility",
                  arguments: "<bundle-id> <new-output-dir> [--debug]", options: """
              --debug    Temporarily enable native entity axes and bounds, capture
                         after render/display synchronization, then restore them.
            """, body: """
            Arguments:
              <bundle-id>         Running app's bundle identifier.
              <new-output-dir>    New directory; parent must already exist.

            Output:
              Path to observation.json (schemaVersion 1), alongside screenshot.png.
              The manifest binds deviceUDID, bundleID and pid, records screenshot
              dimensions/path, accessibility.status and optional debugOverlay.

            Examples:
              roamer observe com.example.app /tmp/roamer-observe
              roamer observe com.example.app /tmp/roamer-debug --debug

            Notes:
              The screenshot covers the entire Simulator. AX and screenshot are
              not an atomic frame. Read nodes' attribute errorCode, value and
              supportedActions. AX failed/unavailable means unknown, not an empty
              tree. nativeFrame is a platform/window frame, not screenshot pixels
              or scene XYZ. Prefer native Press when a current node supports it.
              Does not launch the app. Debug capture changes native overlay state
              temporarily; verify debugOverlay.restored and actual recovery.
            """)
        case .press:
            .init(summary: "Perform native Press on an Accessibility node",
                  arguments: "<bundle-id> <node-id>", body: """
            Arguments:
              <bundle-id>    Running app's bundle identifier.
              <node-id>      A node ID from a fresh observe of the same PID.

            Notes:
              Use nodes whose reported supportedActions advertises native Press.
              Old-PID nodes are rejected. Verify the actual app outcome; success means Press
              was accepted, not that the requested business action finished.
            """)
        case .scene:
            .init(summary: "Capture native spatial entities and geometry",
                  arguments: "<bundle-id> <new-output-dir>", body: """
            Arguments:
              <bundle-id>         Running app's bundle identifier.
              <new-output-dir>    New directory; parent must already exist.

            Output:
              Path to scene.json (schemaVersion 1), native scene plist(s),
              screenshot.png and geometry views. Read debuggerDetached,
              scenes, entities, layouts and capturesAreAtomic.

            Notes:
              Briefly attaches to and pauses the target app, then detaches.
              Never takes over an existing debugger. Confirm detachment and
              actual app recovery. localTransformColumns is entity-local;
              referenceTransformColumns composes its parent chain in that scene.
              Each scene has its own reference space; distances are in meters.
              localModelBounds describes only the entity's own model, not
              subtree bounds or collision shapes. Geometry views are not
              click coordinates; native capture and screenshot are non-atomic.
            """)
        case .home:
            .init(summary: "Open the Simulator's Home View", body: """
            Notes:
              Changes the Simulator system UI. Refresh the screenshot and
              observation before interacting with the new foreground content.
            """)
        case .pose:
            .init(summary: "Set the simulated head position and orientation",
                  arguments: "<x-m> <y-m> <z-m> <yaw-deg> <pitch-deg> <roll-deg>", body: """
            Arguments:
              Position in meters; yaw, pitch and roll in degrees, all finite.
              Rotation composes yaw (Y), pitch (X) and roll (Z).

            Examples:
              roamer pose 0 0 0 0 0 0

            Notes:
              Absolute guest camera override, independent of Device Hub's camera.
              Active for this boot until handoff or a new native camera pose
              is published. Take a fresh screenshot. Only change pose when
              a different viewpoint is needed; gaze and gestures do not
              require it. Use roamer handoff to restore native camera alignment.
            """)
        case .handoff:
            .init(summary: "Restore the native mouse-control camera pose",
                  arguments: "[--dry-run]", options: "  --dry-run     Print the native target pose as JSON without changing input or state.", body: """
            Notes:
              Restore the last camera pose published by Device Hub and discard
              Roamer's pose override. The view may move back to the manual camera
              position. Gaze target visibility is unchanged. Move the mouse in
              Device Hub to resume its native gaze; Roamer never moves it for you.
              Run once at the end of an automation sequence that changes pose.
              Do not operate the manual camera simultaneously with this command.
              Verify manual gaze and click alignment independently.
            """)
        case .crown:
            .init(summary: "Adjust immersion with the Digital Crown", arguments: "<delta>", body: """
            Arguments:
              <delta>    Integer -20...20; requested relative change is delta × 0.05.

            Examples:
              roamer crown 1
              roamer crown -1

            Notes:
              Use a progressive immersive space. visionOS determines the actual
              immersion level; zero is a no-op. Verify the visible result.
            """)
        case .indicator:
            .init(summary: "Toggle the native gaze target", arguments: "<on|off>", body: """
            Notes:
              Controls native XROS Show Gaze Target, not a custom overlay.
              Gaze, gesture and pose commands enable the indicator automatically
              after validating their arguments. Other commands preserve visibility.
              This changes visibility only; it does not synchronize Device Hub's
              mouse, gaze or camera state.
            """)
        case .key:
            .init(summary: "Send a keyboard key or chord", arguments: "<key|modifier+key>", body: """
            Arguments:
              Return, Escape, Delete, Tab, Space, arrow keys (up/down/left/right),
              letters and digits. Supported modifiers: Shift, Control, Option.
              Multiple modifiers may be joined with +; Command is unsupported.

            Examples:
              roamer key return
              roamer key control+shift+a

            Notes:
              Sent to the Simulator's actual keyboard focus, not the host.
              Confirm the receiving field and verify its state after input.
            """)
        case .type:
            .init(summary: "Type supported text into the focused field", arguments: "<text>", body: """
            Arguments:
              Nonempty text containing English letters, digits and spaces.
              Quote text containing spaces as one shell argument.

            Examples:
              roamer type "Hello visionOS 27"

            Notes:
              Requires the verified visionOS English (US) input mode. Roamer
              does not switch input modes or paste through the host clipboard.
              A fresh device may need an intentional key event in the focused
              field before the system records its current mode. The explicit
              key control+space chord can switch between configured modes;
              verify the selected mode and resulting text before continuing.
              Conflicting keyboard mode records are rejected.
            """)
        case .gaze:
            .init(summary: "Aim the gaze ray at a screenshot pixel", arguments: "<x-px> <y-px>", body: """
            Arguments:
              Target screenshot x and y in pixels.

            Notes:
            \(Self.pixelNotes)
            """)
        case .click:
            .init(summary: "Perform a single pinch click",
                  arguments: "<x-px> <y-px> [--hand left|right]", options: Self.handOption, body: """
            Arguments:
              Target screenshot x and y in pixels.

            Examples:
              roamer click 900 700
              roamer click 900 700 --hand left

            Notes:
            \(Self.pixelNotes)
              Example coordinates are illustrative; inspect the actual image.
            """)
        case .longPress:
            .init(summary: "Perform a sustained pinch",
                  arguments: "<x-px> <y-px> [duration-ms] [--hand left|right]", options: Self.handOption, body: """
            Arguments:
              Target screenshot x and y; optional duration (default: \(Int(Self.defaultLongPressMilliseconds)) ms).
            \(Self.durationNotes)

            Notes:
            \(Self.pixelNotes)
            """)
        case .doubleClick:
            .init(summary: "Perform a double pinch click",
                  arguments: "<x-px> <y-px> [--hand left|right]", options: Self.handOption, body: """
            Arguments:
              Target screenshot x and y in pixels.

            Notes:
            \(Self.pixelNotes)
            """)
        case .drag:
            .init(summary: "Drag between two screenshot positions",
                  arguments: "<from-x> <from-y> <to-x> <to-y> [duration-ms] [--hand left|right]", options: Self.handOption, body: """
            Arguments:
              Start and end screenshot pixels; optional duration (default: \(Int(Self.defaultGestureMilliseconds)) ms).
            \(Self.durationNotes)

            Notes:
            \(Self.pixelNotes)
            """)
        case .magnify:
            .init(summary: "Perform a two-hand magnification gesture",
                  arguments: "<x-px> <y-px> <scale> [duration-ms]", body: """
            Arguments:
              Target screenshot pixels; scale 0.4...2.5 (1 = unchanged).
              Optional duration (default: \(Int(Self.defaultGestureMilliseconds)) ms).
            \(Self.durationNotes)

            Notes:
            \(Self.pixelNotes)
            """)
        case .rotate:
            .init(summary: "Perform a two-hand rotation gesture",
                  arguments: "<x-px> <y-px> <degrees> [duration-ms]", body: """
            Arguments:
              Target screenshot pixels; finite degrees -180...180.
              Optional duration (default: \(Int(Self.defaultGestureMilliseconds)) ms).
            \(Self.durationNotes)

            Notes:
            \(Self.pixelNotes)
            """)
        case .audio:
            .init(summary: "Inspect audio routes or capture Simulator audio",
                  arguments: "<command>", body: """
            Examples:
              roamer audio status --help
              roamer audio capture --help
              roamer audio help capture
            """)
        case .audioStatus:
            .init(summary: "Read Simulator audio routes and host devices", body: """
            Output:
              JSON on stdout: schemaVersion, deviceUDID, input, output and
              availableHostDevices. Routes include selectionUID,
              usesSystemDefault and effectiveHostDeviceUID.

            Notes:
              Reads current routes without changing them. Does not capture audio.
            """)
        case .audioCapture:
            .init(summary: "Capture Simulator-only PCM audio",
                  arguments: "<duration-sec> <new-output-dir>", body: """
            Arguments:
              <duration-sec>      Positive finite seconds.
              <new-output-dir>    New directory; parent must already exist.

            Output:
              Path to audio.json (schemaVersion 2); audio.wav contains PCM.
              Inspect state, sources, format, frameCount, actualDurationSeconds,
              routeBefore and routeAfter. completed indicates successful capture;
              failed may retain partial evidence.

            Examples:
              roamer audio capture 5 /tmp/roamer-audio

            Notes:
              The source process set is fixed at startup; prepare the target
              app first. Captures the Simulator output, not an isolated app track.
              Other Mac apps and later-added processes are excluded. Routes
              remain unchanged. SIGINT/SIGTERM interrupt capture, not success.
              Verify actual sound and duration, not merely the existence of a WAV.
            """)
        case .record:
            .init(summary: "Record synchronized Simulator audio and video",
                  arguments: "<duration-sec> <new-output-dir> [options]", options: """
              --size WIDTHxHEIGHT   Fit within even dimensions 2...8192, no upscaling
                                    (default: 1920x1080).
              --fps N               Integer 1...120, at most actual refresh rate
                                    (default: 30); no synthetic frames.
              --codec hevc|h264     Hardware video codec (default: hevc).
              --bitrate BPS         Target bitrate 1...100000000 bit/s
                                    (default: 4000000).
              --native              Original dimensions and display refresh rate.
                                    Cannot combine with size, fps or bitrate.
                                    Still lossy, real-time encoding.
              --keep-raw            Keep diagnostic PCM WAV on success.
            """, body: """
            Arguments:
              <duration-sec>      Finite seconds, at least 0.000000001 and
                                  less than the representable host-clock limit.
              <new-output-dir>    New directory; parent must already exist.

            Output:
              Path to recording.json (schemaVersion 3). On success: recording.mov
              and audio.json; audio.wav only with --keep-raw. Read finalRecordingFile,
              finalVideo, finalDurationSeconds, statistics, completionReason and
              state. File names are relative to the output directory; target fps
              is not necessarily actual fps. No intermediate
              video or desktop capture.

            Examples:
              roamer record 10 /tmp/roamer-recording
              roamer record 10 /tmp/roamer-native --native
              roamer record 10 /tmp/roamer-review --size 1280x720 --fps 24 --bitrate 2000000

            Early completion:
              Start a bounded recording in an owned background process (for
              example, retain $! after starting roamer directly). Wait with a
              deadline for the new recording.json to report state=recording.
              Verify its
              recordingProcessPID matches that owned live process before acting.
              To finish early, recheck the process and state, then send SIGUSR1
              to it. Do not signal a stale PID. SIGINT/SIGTERM cancel recording.
              If it already ended, inspect the result instead of signaling it.
              Wait for exit; finalizing is intermediate, completed confirms
              publication and cleanup. Preparation failure or timeout is not success.

            Notes:
              Prepare the scene and audio sources first; see roamer audio capture --help.
              Uses native SDR framebuffer and Simulator-only audio, encoded once.
              Use compact defaults unless original detail or refresh rate matters.
              Record only the required motion or A/V interval, not unrelated setup.
              Verify exit, manifest state and actual media; independently decode
              relevant tracks, duration, frame count and content. Silent audio
              is not evidence of an audible performance. Failures may retain
              partial files; do not publish them as completed recordings.
            """)
        }
    }
}
