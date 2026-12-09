import Foundation
import XCTest
@testable import RoamerCore

/// Exercise the executable, not just its help formatter. No Simulator or usable
/// Xcode installation should be necessary to discover a command.
final class CLIHelpTests: XCTestCase {
    private let commandPaths: [[String]] = [
        ["devices"], ["status"], ["audio"], ["audio", "status"], ["audio", "capture"],
        ["record"], ["screenshot"], ["observe"], ["press"], ["scene"], ["test"], ["test-session"],
        ["launch"], ["wait"], ["terminate"], ["reboot"], ["home"], ["pose"], ["handoff"],
        ["crown"], ["indicator"], ["key"], ["type"], ["gaze"], ["click"],
        ["long-press"], ["double-click"], ["magnify"], ["rotate"], ["drag"],
    ]

    private func invoke(_ arguments: [String]) throws -> ProcessResult {
        let binary = Bundle(for: Self.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("roamer")
        return try ProcessRunner.run(
            "/usr/bin/env",
            ["DEVELOPER_DIR=/nonexistent-roamer-test-xcode", binary.path] + arguments,
            deadline: .now() + .seconds(10)
        )
    }

    private func assertFailure(
        _ arguments: [String],
        contains expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try invoke(arguments), arguments.joined(separator: " "),
                             file: file, line: line) { error in
            guard case let RoamerError.commandFailed(_, status, stderr) = error else {
                return XCTFail("Expected CLI failure, got \(error)", file: file, line: line)
            }
            XCTAssertEqual(status, 1, file: file, line: line)
            XCTAssertTrue(stderr.contains(expected), stderr, file: file, line: line)
            XCTAssertFalse(stderr.contains("xcrun:"), stderr, file: file, line: line)
        }
    }

    func testRootHelpAndAliases() throws {
        let root = try invoke(["--help"])
        XCTAssertTrue(root.stderr.isEmpty)
        XCTAssertTrue(root.stdout.contains("Commands:"))
        XCTAssertTrue(root.stdout.contains("Options:"))
        XCTAssertTrue(root.stdout.contains("roamer <command> --help"))
        for alias in [[], ["-h"], ["help"]] {
            let result = try invoke(alias)
            XCTAssertEqual(result.stdout, root.stdout)
            XCTAssertTrue(result.stderr.isEmpty)
        }
        for path in commandPaths where path.count == 1 {
            XCTAssertTrue(root.stdout.split(separator: "\n").contains { line in
                line.split(whereSeparator: \.isWhitespace).first == path[0][...]
            }, "Missing command: \(path)")
        }
    }

    func testEveryCommandHasOfflineHelp() throws {
        for path in commandPaths {
            let canonical = try invoke(path + ["--help"])
            XCTAssertTrue(canonical.stderr.isEmpty, "\(path)")
            let prefix: String
            switch path {
            case ["test"]: prefix = "roamer --device <udid> "
            case ["test-session"]: prefix = "roamer --device <udid> [--device-set <path>] "
            default: prefix = "roamer "
            }
            XCTAssertTrue(canonical.stdout.contains("Usage: " + prefix + path.joined(separator: " ")), "\(path)")
            XCTAssertTrue(canonical.stdout.contains("-h, --help"), "\(path)")
            for alias in [path + ["-h"], ["help"] + path] {
                let result = try invoke(alias)
                XCTAssertEqual(result.stdout, canonical.stdout, "\(alias)")
                XCTAssertTrue(result.stderr.isEmpty, "\(alias)")
            }
        }
        let group = try invoke(["audio", "--help"]).stdout
        for leaf in ["status", "capture"] {
            XCTAssertTrue(group.split(separator: "\n").contains { line in
                line.split(whereSeparator: \.isWhitespace).first == leaf[...]
            })
            XCTAssertEqual(try invoke(["audio", "help", leaf]).stdout,
                           try invoke(["audio", leaf, "--help"]).stdout)
        }
        XCTAssertEqual(try invoke(["audio", "help"]).stdout, group)
    }

    func testMalformedHelpRequestsDoNotExecuteCommands() {
        for (arguments, expected) in [
            (["--help", "status"], "Usage: roamer --help"),
            (["-h", "extra"], "Usage: roamer --help"),
            (["help", "--help"], "Unknown command"),
            (["help", "unknown"], "Unknown command"),
            (["unknown", "--help"], "Unknown command"),
            (["help", "status", "extra"], "Unknown help path"),
            (["help", "audio", "unknown"], "Unknown help path"),
            (["help", "audio status"], "Unknown command"),
            (["help", "audio", "capture", "--help"], "Unknown help path"),
            (["audio", "unknown", "--help"], "Usage: roamer audio"),
            (["audio", "help", "unknown"], "Unknown help path"),
            (["audio", "--help", "status"], "Help must follow"),
            (["status", "--help", "extra"], "Help must follow"),
            (["screenshot", "--help", "--help"], "Help must follow"),
            (["launch", "com.example.app", "--help"], "Help must follow"),
            (["record", "10", "/tmp/unused-roamer-test-output", "--help"], "Help must follow"),
            (["audio", "capture", "--help", "extra"], "Help must follow"),
            (["--version", "--help"], "does not accept extra arguments"),
        ] {
            assertFailure(arguments, contains: expected)
        }
    }

    func testUsageErrorsReuseCommandSyntax() throws {
        let noArguments = [["devices"], ["status"], ["audio", "status"], ["screenshot"], ["reboot"], ["home"], ["handoff"]]
        for path in commandPaths {
            let help = try invoke(path + ["--help"]).stdout
            let usage = try XCTUnwrap(help.split(separator: "\n").first {
                $0.hasPrefix("Usage: roamer ")
            })
            let invalid = noArguments.contains(path)
                ? path + (path == ["screenshot"] ? ["one", "two"] : ["extra"])
                : path
            assertFailure(invalid, contains: String(usage))
        }
    }

    func testScreenshotDoesNotAcceptCameraOverride() throws {
        let help = try invoke(["screenshot", "--help"]).stdout
        XCTAssertFalse(help.contains("--pose"))
        let pose = ["--pose", "0", "0", "0", "0", "0", "0"]
        for path in [[], ["/tmp/unused.png"]] {
            assertFailure(["screenshot"] + path + pose, contains: "Usage: roamer screenshot [path]")
        }
    }

    func testHelpDescribesConsumerContracts() throws {
        let record = try invoke(["record", "--help"]).stdout
        for term in ["--size", "--fps", "--codec", "--bitrate", "--native", "--keep-raw",
                     "recordingProcessPID", "SIGUSR1", "SIGINT", "SIGTERM", "finalizing",
                     "completed", "finalRecordingFile", "audio.json", "Examples:"] {
            XCTAssertTrue(record.contains(term), "record: missing \(term)")
        }
        for (path, terms) in [
            (["observe"], ["observation.json", "nativeFrame", "supportedActions", "errorCode", "failed", "unavailable"]),
            (["scene"], ["scene.json", "debuggerDetached", "localModelBounds"]),
            (["audio", "capture"], ["audio.wav", "audio.json", "source", "completed"]),
            (["click"], ["screenshot", "--hand", "right"]),
            (["wait"], ["30", "0.1", "300"]),
            (["status"], ["Read-only", "gaze target visibility"]),
            (["indicator"], ["after validating", "preserve visibility", "does not synchronize"]),
        ] {
            let help = try invoke(path + ["--help"]).stdout
            for term in terms {
                XCTAssertTrue(help.contains(term), "\(path): missing \(term)")
            }
        }
    }

    func testGlobalTargetOptionsAreOfflineAndConsistent() throws {
        let id = "11111111-1111-4111-8111-111111111111"
        let selectors = ["--device-set", "/nonexistent set with spaces", "--device", id]
        let root = try invoke(["--help"]).stdout
        XCTAssertTrue(root.contains("--device <udid>"))
        XCTAssertTrue(root.contains("--device-set <path>"))
        for path in commandPaths {
            let expected = try invoke(path + ["--help"]).stdout
            XCTAssertEqual(try invoke(selectors + path + ["--help"]).stdout, expected)
            XCTAssertEqual(try invoke(selectors + ["help"] + path).stdout, expected)
        }
        XCTAssertEqual(try invoke(selectors + ["--version"]).stdout, try invoke(["--version"]).stdout)
    }

    func testMalformedSelectorsFailWithoutXcode() {
        let id = "11111111-1111-4111-8111-111111111111"
        for (arguments, expected) in [
            (["--device"], "requires"),
            (["--device", "--help"], "requires"),
            (["--device", "booted", "status"], "UDID"),
            (["--device", "../other", "status"], "UDID"),
            (["--device", id, "--device", id, "status"], "once"),
            (["--device-set"], "requires"),
            (["--device-set", "", "status"], "requires"),
            (["--device-set", "/one", "--device-set", "/two", "status"], "once"),
            (["--device", id, "devices"], "does not accept --device")
        ] {
            assertFailure(arguments, contains: expected)
        }
    }

    func testAutomationHelpExplainsTheConsumerWorkflow() throws {
        let version = try XCTUnwrap(try invoke(["--version"]).stdout.split(separator: " ").last)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let root = try invoke(["--help"]).stdout
        let managed = try invoke(["test", "--help"]).stdout
        let manual = try invoke(["test-session", "--help"]).stdout
        let guide = "https://github.com/chiimagnus/Roamer/blob/v\(version)/docs/features/automation.md"
        XCTAssertTrue(root.contains("/blob/v\(version)/README.md"))
        for term in ["Add Package Dependencies", "RoamerAutomation", "UI Testing target",
                     "RoamerSession.withSession", "captureScreenshot", "test.xcresult",
                     "artifacts/<UUID>", "parent must exist", "Direct Xcode Test actions",
                     "Default device set only", guide] {
            XCTAssertTrue(managed.contains(term), "test: missing \(term)")
        }
        for term in ["READY <udid>", "240 seconds", "30 seconds", "120 seconds",
                     "TEST_RUNNER_ROAMER_SESSION_SOCKET", guide] {
            XCTAssertTrue(manual.contains(term), "test-session: missing \(term)")
        }
        XCTAssertFalse(try invoke(["devices", "--help"]).stdout.contains("--device <udid>"))
        XCTAssertFalse(managed.contains("--device-set <path>"))
        XCTAssertTrue(manual.contains("--device-set <path>"))
    }

    func testManagedTestHelpOptionsAreAcceptedBeforeDeviceLookup() throws {
        // A missing device is an intentional, safe stopping point after parsing.
        // Exercise every supported Xcode option, including paths with spaces.
        let base = ["test", "com.example.App", "--", "-scheme", "App"]
        let options: [[String]] = [
            ["-project", "My App.xcodeproj"], ["-workspace", "My App.xcworkspace"],
            ["-configuration", "Debug"], ["-testPlan", "UI tests"],
            ["-derivedDataPath", "/tmp/path with spaces"],
            ["-clonedSourcePackagesDirPath", "/tmp/packages"],
            ["-jobs", "2"], ["-destination-timeout", "60"],
            ["-default-test-execution-time-allowance", "120"],
            ["-maximum-test-execution-time-allowance", "300"],
            ["-only-testing:Target/Class/method"], ["-skip-testing:Target/Other"],
            ["-onlyUsePackageVersionsFromResolvedFile"], ["-skipPackageUpdates"],
            ["-disableAutomaticPackageResolution"], ["-quiet"],
            ["CODE_SIGNING_ALLOWED=YES"], ["CODE_SIGNING_ALLOWED=NO"],
            ["ONLY_ACTIVE_ARCH=YES"], ["ONLY_ACTIVE_ARCH=NO"]
        ]
        let help = try invoke(["test", "--help"]).stdout
        for option in options {
            let name = option[0].split(separator: ":").first.map(String.init) ?? option[0]
            XCTAssertTrue(help.contains(name), "Undocumented Xcode option: \(option)")
            assertFailure(base + option, contains: "explicit --device")
        }
        for option in options where option.count == 2 {
            assertFailure(base + [option[0]], contains: "requires a value")
        }
        assertFailure(["test", "com.example.App", "--output", "/tmp/unused",
                       "--", "-scheme", "App"], contains: "explicit --device")
        for forbidden in ["-only-testing:", "-skip-testing:", "-test-timeouts-enabled",
                          "CODE_SIGNING_ALLOWED=MAYBE", "ONLY_ACTIVE_ARCH=MAYBE"] {
            assertFailure(base + [forbidden], contains: "Unsupported xcodebuild argument")
        }
    }

    func testManagedTestRejectsConflictingOptionsBeforeDeviceLookup() {
        let target = ["--device", "11111111-1111-4111-8111-111111111111"]
        let options = ["test", "com.example.app", "--", "-project", "My App.xcodeproj", "-scheme", "App"]
        assertFailure(options, contains: "explicit --device")
        assertFailure(target + ["--device-set", "/tmp/set"] + options, contains: "default device set")
        for value in ["-destination", "-resultBundlePath", "-parallel-testing-enabled", "archive", "-xctestrun", "TEST_RUNNER_ROAMER_SESSION_SOCKET=/tmp/other"] {
            assertFailure(target + options + [value], contains: "Unsupported xcodebuild argument")
        }
        assertFailure(target + ["test", "com.example.app", "--"], contains: "scheme")
        assertFailure(target + options + ["-scheme", "Another"], contains: "once")
        assertFailure(target + options + ["-workspace", "Other.xcworkspace"], contains: "once")
    }

    func testVersionRemainsAvailable() throws {
        let version = try invoke(["--version"])
        XCTAssertTrue(version.stdout.hasPrefix("roamer "))
        XCTAssertTrue(version.stderr.isEmpty)
    }
}
