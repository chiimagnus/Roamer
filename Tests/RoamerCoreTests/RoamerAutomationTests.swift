import Foundation
import Synchronization
import XCTest
@testable import RoamerAutomation

final class RoamerAutomationTests: XCTestCase {
    private static let device = UUID(uuidString: "C27F01F5-5D94-41CE-8244-1CE858703B72")!
    private static let bundle = "com.example.AutomationFixture"
    private static let dataPath = "/fixture/simulator/data"
    private static let pose = RoamerPose(x: -1, y: 0.5, z: 0, yawDegrees: -19, pitchDegrees: -7)

    private enum Expected: Error { case body, cancelled }

    private func withPath(_ operation: (String) throws -> Void) throws {
        // Darwin sockaddr_un paths have a short fixed limit.
        let directory = "/tmp/roamer-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try operation(directory + "/socket")
    }

    private func withHost(
        _ serve: @escaping @Sendable (SessionSocket) throws -> Void,
        client: (String) throws -> Void
    ) throws {
        try withPath { path in
            let ready = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let failure = Mutex<String?>(nil)
            DispatchQueue.global().async {
                defer { done.signal() }
                do {
                    let listener = try SessionSocket.listen(path: path)
                    ready.signal()
                    let peer = try listener.accept(deadline: .now() + 5, check: {})
                    try peer.verifySameUser()
                    try serve(peer)
                } catch {
                    failure.withLock { $0 = String(describing: error) }
                    ready.signal()
                }
            }
            XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
            let result = Result { try client(path) }
            XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
            XCTAssertNil(failure.withLock { $0 })
            try result.get()
        }
    }

    private static func bind(_ peer: SessionSocket, identity: RoamerSessionIdentity? = nil) throws {
        guard case let .bind(version, device, dataPath, bundleID) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
            return XCTFail("Expected bind")
        }
        XCTAssertEqual(version, SessionWire.version)
        XCTAssertEqual(device, Self.device)
        XCTAssertEqual(dataPath, Self.dataPath)
        XCTAssertEqual(bundleID, Self.bundle)
        try peer.send(.bound(identity ?? .init(deviceUDID: device, bundleID: bundleID, pid: 123)),
                      deadline: .now() + 5, check: {})
    }

    private func session<T>(_ path: String, _ body: (RoamerSession) throws -> T) throws -> T {
        try RoamerSession.withSession(socketPath: path, device: Self.device, dataPath: Self.dataPath,
                                     appBundleID: Self.bundle, body)
    }

    func testTypedSequenceAndBinaryScreenshot() throws {
        let png = Data(repeating: 0xA5, count: 2 * 1024 * 1024)
        try withHost({ peer in
            try Self.bind(peer)
            guard case let .pose(pose) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected pose")
            }
            XCTAssertEqual(pose, Self.pose)
            try peer.send(.ok, deadline: .now() + 5, check: {})
            guard case .screenshot = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected screenshot")
            }
            try peer.send(.png, deadline: .now() + 5, check: {})
            try peer.sendPayload(png, deadline: .now() + 5, check: {})
            guard case .handoff = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected handoff")
            }
            try peer.send(.ok, deadline: .now() + 5, check: {})
            guard case .finish = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected finish")
            }
            try peer.send(.ok, deadline: .now() + 5, check: {})
        }, client: { path in
            var escaped: RoamerSession?
            try session(path) { session in
                escaped = session
                XCTAssertEqual(session.identity.pid, 123)
                try session.setHeadPose(Self.pose)
                XCTAssertEqual(try session.captureScreenshot(), png)
                try session.handoff()
            }
            XCTAssertThrowsError(try XCTUnwrap(escaped).captureScreenshot())
        })
    }

    func testTypedInputObservationAndSceneSequence() throws {
        let point = RoamerPixel(x: 10, y: 20)
        let destination = RoamerPixel(x: 30, y: 40)
        let inputs: [RoamerInput] = [
            .gaze(point), .click(point), .doubleClick(point, hand: .left),
            .longPress(point, durationMilliseconds: 800),
            .drag(from: point, to: destination, durationMilliseconds: 700, hand: .left),
            .magnify(at: point, scale: 1.5, durationMilliseconds: 500),
            .rotate(at: point, degrees: -45, durationMilliseconds: 500),
            .key("shift+a"), .typeText("Hello 123")
        ]
        let directory = UUID().uuidString
        let png = Data(repeating: 0xA5, count: 1024)
        let observation = Data("""
            {"deviceUDID":"\(Self.device.uuidString)","bundleID":"\(Self.bundle)","pid":123,
             "capturesAreAtomic":false,"accessibility":{"status":"available","coordinateSpace":"native",
             "nodes":[{"id":"123:42","label":{"errorCode":0,"value":"Play"},"value":{"errorCode":-1},
             "role":{"errorCode":0,"value":1},"traits":{"errorCode":0,"value":0},
             "nativeFrame":{"errorCode":0,"value":{"x":1,"y":2,"width":3,"height":4}},
             "children":{"errorCode":0,"value":[]},"supportedActions":{"errorCode":0,"value":[]}}]}}
            """.utf8)
        let scene = Data("""
            {"deviceUDID":"\(Self.device.uuidString)","bundleID":"\(Self.bundle)","pid":123,
             "debuggerDetached":true,"capturesAreAtomic":false,"scenes":[]}
            """.utf8)
        try withHost({ peer in
            try Self.bind(peer)
            for input in inputs {
                guard case let .input(actual) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                    return XCTFail("Expected typed input")
                }
                XCTAssertEqual(actual, input)
                try peer.send(.ok, deadline: .now() + 5, check: {})
            }
            guard case let .waitForAccessibility(timeout) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected AX readiness")
            }
            XCTAssertEqual(timeout, 15)
            try peer.send(.ok, deadline: .now() + 5, check: {})
            guard case .observe = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected observation")
            }
            try peer.send(.captured(directoryName: directory), deadline: .now() + 5, check: {})
            try peer.sendPayload(observation, deadline: .now() + 5, check: {})
            try peer.sendPayload(png, deadline: .now() + 5, check: {})
            guard case let .press(id) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected native press")
            }
            XCTAssertEqual(id, "123:42")
            try peer.send(.ok, deadline: .now() + 5, check: {})
            guard case .scene = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected scene")
            }
            try peer.send(.captured(directoryName: directory), deadline: .now() + 5, check: {})
            try peer.sendPayload(scene, deadline: .now() + 5, check: {})
            try peer.sendPayload(png, deadline: .now() + 5, check: {})
            guard case .finish = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected session finish")
            }
            try peer.send(.ok, deadline: .now() + 5, check: {})
        }, client: { path in
            try session(path) { session in
                for input in inputs { try session.perform(input) }
                for timeout in [Double.nan, .infinity, -1, 0, 301] {
                    XCTAssertThrowsError(try session.waitForAccessibility(timeoutSeconds: timeout))
                }
                try session.waitForAccessibility(timeoutSeconds: 15)
                let capture = try session.observe()
                XCTAssertEqual(capture.directoryName, directory)
                XCTAssertEqual(capture.manifestData, observation)
                XCTAssertEqual(capture.screenshotPNG, png)
                let ax = try capture.decodeManifest(RoamerObservation.self)
                XCTAssertEqual(ax.pid, session.identity.pid)
                XCTAssertEqual(ax.accessibility.status, .available)
                XCTAssertFalse(ax.capturesAreAtomic)
                let node = try XCTUnwrap(ax.accessibility.nodes?.first)
                XCTAssertEqual(node.label.value, "Play")
                XCTAssertEqual(node.value.errorCode, -1)
                XCTAssertNil(node.value.value)
                try session.press(nodeID: node.id)
                let geometry = try session.captureScene()
                XCTAssertEqual(geometry.manifestData, scene)
                XCTAssertEqual(geometry.screenshotPNG, png)
                XCTAssertTrue(try geometry.decodeManifest(RoamerScene.self).debuggerDetached)
            }
        })
    }

    func testRecordingReadyThenInterleavedScreenshotAndCompletion() throws {
        let options = RoamerRecordingOptions(maximumWidth: 1280, maximumHeight: 720,
                                             framesPerSecond: 24, codec: .h264, keepRaw: true)
        let receipt = RoamerRecordingReceipt(directoryName: UUID().uuidString,
                                             movieFile: "recording.mov", durationSeconds: 2,
                                             manifestData: Data("{}".utf8))
        let png = Data(repeating: 0xA5, count: 1024)
        try withHost({ peer in
            try Self.bind(peer)
            for early in [true, false] {
                guard case let .startRecording(duration, settings) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                    return XCTFail("Expected recording start")
                }
                XCTAssertEqual(duration, 2)
                XCTAssertEqual(settings, options)
                try peer.send(.ok, deadline: .now() + 5, check: {})
                guard case .screenshot = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                    return XCTFail("Expected interleaved screenshot")
                }
                try peer.send(.png, deadline: .now() + 5, check: {})
                try peer.sendPayload(png, deadline: .now() + 5, check: {})
                guard case let .endRecording(requestEarly, timeout) = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                    return XCTFail("Expected recording completion")
                }
                XCTAssertEqual(requestEarly, early)
                XCTAssertEqual(timeout, 10)
                try peer.send(.recorded(receipt), deadline: .now() + 5, check: {})
            }
            guard case .finish = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected session finish")
            }
            try peer.send(.ok, deadline: .now() + 5, check: {})
        }, client: { path in
            try session(path) { session in
                for early in [true, false] {
                    try session.startRecording(durationSeconds: 2, options: options)
                    XCTAssertEqual(try session.captureScreenshot(), png)
                    let actual = try early ? session.finishRecording(timeoutSeconds: 10)
                                           : session.waitForRecording(timeoutSeconds: 10)
                    XCTAssertEqual(actual, receipt)
                    XCTAssertEqual(actual.movieRelativePath, receipt.directoryName + "/recording.mov")
                }
            }
        })
    }

    func testLongRequestPeerCheckDoesNotConsumeInput() throws {
        try withPath { path in
            let listener = try SessionSocket.listen(path: path)
            var client: SessionSocket? = try SessionSocket.connect(path: path, deadline: .now() + 1, check: {})
            let peer = try listener.accept(deadline: .now() + 1, check: {})
            XCTAssertNoThrow(try peer.checkPeerAwaitingReply())
            try XCTUnwrap(client).send(.finish, deadline: .now() + 1, check: {})
            XCTAssertThrowsError(try peer.checkPeerAwaitingReply()) { error in
                XCTAssertTrue(String(describing: error).contains("Unexpected request"))
            }
            guard case .finish = try peer.receiveRequest(deadline: .now() + 1, check: {}) else {
                return XCTFail("Peek must not consume request")
            }
            client = nil
            XCTAssertThrowsError(try peer.checkPeerAwaitingReply()) { error in
                XCTAssertTrue(String(describing: error).contains("disconnected"))
            }
        }
    }

    func testBodyErrorStillFinishesScope() throws {
        try withHost({ peer in
            try Self.bind(peer)
            guard case .finish = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Scope must finish after caller error")
            }
            try peer.send(.ok, deadline: .now() + 5, check: {})
        }, client: { path in
            XCTAssertThrowsError(try session(path) { _ in throw Expected.body }) { error in
                XCTAssertTrue(error is Expected)
            }
        })
    }

    func testCleanupFailurePreservesOriginalError() throws {
        try withHost({ peer in
            try Self.bind(peer)
            guard case .finish = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected finish")
            }
            try peer.send(.failure("native recovery failed"), deadline: .now() + 5, check: {})
        }, client: { path in
            XCTAssertThrowsError(try session(path) { _ in throw Expected.body }) { error in
                guard case let RoamerAutomationError.recovery(original, cleanup) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertTrue(original.contains("body"))
                XCTAssertTrue(cleanup.contains("native recovery failed"))
            }
        })
    }

    func testRemoteFailureClosesConnectionAndNeverReplays() throws {
        try withHost({ peer in
            try Self.bind(peer)
            guard case .pose = try peer.receiveRequest(deadline: .now() + 5, check: {}) else {
                return XCTFail("Expected pose")
            }
            try peer.send(.failure("target PID changed"), deadline: .now() + 5, check: {})
            XCTAssertThrowsError(try peer.receiveRequest(deadline: .now() + 2, check: {})) { error in
                XCTAssertTrue(String(describing: error).contains("disconnected"))
            }
        }, client: { path in
            XCTAssertThrowsError(try session(path) { session in
                XCTAssertThrowsError(try session.setHeadPose(Self.pose)) { error in
                    XCTAssertTrue(String(describing: error).contains("target PID changed"))
                }
                XCTAssertThrowsError(try session.setHeadPose(Self.pose)) { error in
                    XCTAssertTrue(String(describing: error).contains("closed"))
                }
                // Swallowing the operation failure cannot make the scope succeed.
            })
        })
    }

    func testWrongIdentityNeverEntersBody() throws {
        try withHost({ peer in
            try Self.bind(peer, identity: .init(deviceUDID: UUID(), bundleID: Self.bundle, pid: 123))
            XCTAssertThrowsError(try peer.receiveRequest(deadline: .now() + 2, check: {}))
        }, client: { path in
            XCTAssertThrowsError(try session(path) { _ in XCTFail("Wrong identity accepted") })
        })
    }

    func testTransportTimeoutCancellationAndMissingHost() throws {
        try withPath { path in
            XCTAssertThrowsError(try session(path) { _ in XCTFail("Missing host accepted") })
            let listener = try SessionSocket.listen(path: path)
            XCTAssertThrowsError(try listener.accept(deadline: .now() + .milliseconds(20), check: {})) {
                XCTAssertTrue(String(describing: $0).contains("deadline"))
            }
            XCTAssertThrowsError(try listener.accept(deadline: .now() + 5, check: { throw Expected.cancelled })) {
                XCTAssertTrue($0 is Expected)
            }
            let client = try SessionSocket.connect(path: path, deadline: .now() + 1, check: {})
            let peer = try listener.accept(deadline: .now() + 1, check: {})
            XCTAssertThrowsError(try client.sendPayload(Data(), deadline: .now() + 1, check: {}))
            XCTAssertThrowsError(try peer.receiveReply(deadline: .now() + .milliseconds(20), check: {}))
        }
    }
}
