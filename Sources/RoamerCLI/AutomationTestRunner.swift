import Darwin
import Foundation
import RoamerAutomation
import RoamerCore

/// The CLI owns the Xcode invocation and its destination. Only forward options
/// that configure the build or select tests, not a second action or target.
struct AutomationTestOptions {
    let bundleID: String
    let outputPath: String?
    let xcodeOptions: [String]

    // The supported Xcode options also supply the command's help.
    private static let valueOptions = [
        ("-project", "<path>"), ("-workspace", "<path>"), ("-scheme", "<name>"),
        ("-configuration", "<name>"), ("-testPlan", "<name>"),
        ("-derivedDataPath", "<path>"), ("-clonedSourcePackagesDirPath", "<path>"),
        ("-jobs", "<count>"), ("-destination-timeout", "<seconds>"),
        ("-default-test-execution-time-allowance", "<seconds>"),
        ("-maximum-test-execution-time-allowance", "<seconds>")
    ]
    private static let flags = [
        "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates",
        "-disableAutomaticPackageResolution", "-quiet"
    ]
    private static let selectorPrefixes = ["-only-testing:", "-skip-testing:"]
    private static let buildSettings = [
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_ALLOWED=NO",
        "ONLY_ACTIVE_ARCH=YES", "ONLY_ACTIVE_ARCH=NO"
    ]

    static var xcodeHelp: String {
        let entries = valueOptions.map { "\($0.0) \($0.1)" } + flags
            + selectorPrefixes.map { "\($0)<target[/class[/method]]>" } + buildSettings
        return entries.map { "  " + $0 }.joined(separator: "\n")
    }

    init(arguments: [String]) throws {
        guard let separator = arguments.firstIndex(of: "--"), separator > 0,
              let bundleID = arguments.first, !bundleID.isEmpty, !bundleID.hasPrefix("-") else {
            throw RoamerError.message("Usage: \(CLICommand.test.usage)")
        }
        let prefix = Array(arguments[..<separator])
        guard prefix.count == 1 || (prefix.count == 3 && prefix[1] == "--output" && !prefix[2].isEmpty) else {
            throw RoamerError.message("Usage: \(CLICommand.test.usage)")
        }
        self.bundleID = bundleID
        outputPath = prefix.count == 3 ? prefix[2] : nil
        xcodeOptions = Array(arguments.dropFirst(separator + 1))

        var seen = Set<String>()
        var index = 0
        while index < xcodeOptions.count {
            let argument = xcodeOptions[index]
            if Self.valueOptions.contains(where: { $0.0 == argument }) {
                let key = argument == "-project" || argument == "-workspace" ? "project/workspace" : argument
                guard seen.insert(key).inserted else {
                    throw RoamerError.message("Specify \(key) only once")
                }
                guard index + 1 < xcodeOptions.count, !xcodeOptions[index + 1].isEmpty,
                      !xcodeOptions[index + 1].hasPrefix("-") else {
                    throw RoamerError.message("\(argument) requires a value")
                }
                index += 2
            } else if Self.flags.contains(argument) ||
                        Self.selectorPrefixes.contains(where: {
                            argument.hasPrefix($0) && argument.count > $0.count
                        }) ||
                        Self.buildSettings.contains(argument) {
                index += 1
            } else {
                throw RoamerError.message("Unsupported xcodebuild argument: \(argument)")
            }
        }
        guard seen.contains("-scheme") else {
            throw RoamerError.message("Specify an Xcode -scheme")
        }
    }

    func arguments(device: SimulatorDevice, output: URL) -> [String] {
        xcodeOptions + [
            "-destination", "platform=visionOS Simulator,id=\(device.udid)",
            "-parallel-testing-enabled", "NO",
            "-test-timeouts-enabled", "YES",
            "-resultBundlePath", output.appendingPathComponent("test.xcresult").path,
            "test"
        ]
    }
}

/// One foreground CLI invocation owns the host and Xcode child. No daemon,
/// per-project launch script, or user-managed socket is needed.
enum AutomationTestRunner {
    static func run(simulator: SimulatorService, options: AutomationTestOptions) throws {
        try InputInterruption.withSignalHandling { interruption in
            let device = try simulator.bootedAVP(deadline: .now() + 10)
            try simulator.withTestRunLock(for: device) {
                try run(simulator: simulator, device: device, options: options, interruption: interruption)
            }
        }
    }

    private static func run(simulator: SimulatorService, device: SimulatorDevice,
                            options: AutomationTestOptions, interruption: InputInterruption) throws {
        let output: URL
        if let path = options.outputPath {
            output = try NewOutputDirectory.create(path: path)
        } else {
            let parent = URL(fileURLWithPath: ".build/roamer-tests", isDirectory: true).standardizedFileURL
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            output = try NewOutputDirectory.create(path: parent.appendingPathComponent(UUID().uuidString).path)
        }
        let artifactRoot = try NewOutputDirectory.create(path: output.appendingPathComponent("artifacts").path)
        let directory = try NewOutputDirectory.create(path: "/tmp/roamer-run-" + UUID().uuidString)
        let path = directory.appendingPathComponent("control.sock").path
        let result = Result {
            try AutomationHost.withListener(path: path) { listener, directory in
                let child = Process()
                child.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
                child.arguments = options.arguments(device: device, output: output)
                var environment = ProcessInfo.processInfo.environment
                environment["TEST_RUNNER_ROAMER_SESSION_SOCKET"] = path
                child.environment = environment
                FileHandle.standardOutput.write(Data("Roamer results: \(output.path)\n".utf8))
                try child.run()
                let run = Result {
                    try serveTests(listener: listener, directory: directory, child: child,
                                   simulator: simulator, device: device, bundleID: options.bundleID,
                                   artifactRoot: artifactRoot, interruption: interruption)
                }
                if child.isRunning {
                    do { try stop(child) }
                    catch {
                        if case let .failure(original) = run {
                            throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: String(describing: error))
                        }
                        throw error
                    }
                }
                try run.get()
            }
        }
        // Only remove the empty directory created by this run. Preserve
        // unexpected contents rather than recursively removing them.
        guard rmdir(directory.path) == 0 else {
            let cleanup = "remove socket directory: \(String(cString: strerror(errno)))"
            if case let .failure(original) = result {
                throw RoamerAutomationError.recovery(original: String(describing: original), cleanup: cleanup)
            }
            throw RoamerAutomationError.transport(cleanup)
        }
        try result.get()
    }

    private enum XcodeFinished: Error { case exited }

    private static func serveTests(listener: SessionSocket, directory: URL, child: Process,
                                   simulator: SimulatorService, device: SimulatorDevice,
                                   bundleID: String, artifactRoot: URL,
                                   interruption: InputInterruption) throws {
        let scopeInterruption = InputInterruption(externalCheck: {
            try interruption.check()
            guard child.isRunning else { throw XcodeFinished.exited }
        })
        var count = 0
        while child.isRunning {
            let peer: SessionSocket
            do {
                peer = try listener.accept(deadline: .distantFuture, check: scopeInterruption.check)
            } catch XcodeFinished.exited {
                break
            }
            try peer.verifySameUser()
            try AutomationHost.serve(peer: peer, simulator: simulator, device: device, bundleID: bundleID,
                                     directory: directory, makeArtifactRoot: { artifactRoot },
                                     interruption: scopeInterruption)
            count += 1
        }
        try interruption.check()
        child.waitUntilExit()
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw RoamerError.message("xcodebuild failed (status \(child.terminationStatus)); inspect test results")
        }
        guard count > 0 else {
            throw RoamerError.message("No Roamer session completed; check the test selection and package integration")
        }
        print("Roamer: \(count) test session(s) completed")
    }

    private static func stop(_ child: Process) throws {
        // Let Xcode cancel its own build/test activity before escalating.
        child.interrupt()
        let grace = DispatchTime.now() + .seconds(15)
        while child.isRunning && DispatchTime.now() < grace { Thread.sleep(forTimeInterval: 0.05) }
        if child.isRunning {
            child.terminate()
            let deadline = DispatchTime.now() + .seconds(5)
            while child.isRunning && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        }
        if child.isRunning {
            kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
            throw RoamerError.message("xcodebuild did not stop cooperatively; its process was killed, check Xcode test state")
        }
        child.waitUntilExit()
    }
}
