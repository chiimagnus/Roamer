import Foundation
import XCTest
import simd
@testable import RoamerCore

final class SimulatorHIDControllerTests: XCTestCase {
    func testSpatialMessagesUseOneRigidTransformForGazeAndBothHands() throws {
        let geometry = DisplayGeometry(width: 3840, height: 2160)
        let operations: [(String, (SimulatorHIDController) throws -> Void)] = [
            ("gaze", { try $0.gaze(x: 1000, y: 700, geometry: geometry) }),
            ("click-left", { try $0.click(x: 1000, y: 700, hand: .left, geometry: geometry) }),
            ("click-right", { try $0.click(x: 1000, y: 700, hand: .right, geometry: geometry) }),
            ("long-press-left", { try $0.longPress(x: 1000, y: 700, durationMilliseconds: 1, hand: .left, geometry: geometry) }),
            ("double-click", { try $0.doubleClick(x: 1000, y: 700, geometry: geometry) }),
            ("drag-left", { try $0.drag(fromX: 800, fromY: 800, toX: 2800, toY: 1700, durationMilliseconds: 1, hand: .left, geometry: geometry) }),
            ("drag-right", { try $0.drag(fromX: 2800, fromY: 1700, toX: 800, toY: 800, durationMilliseconds: 1, hand: .right, geometry: geometry) }),
            ("magnify", { try $0.magnify(x: 1000, y: 700, scale: 2.5, durationMilliseconds: 1, geometry: geometry) }),
            ("rotate", { try $0.rotate(x: 1000, y: 700, degrees: -180, durationMilliseconds: 1, geometry: geometry) })
        ]
        let poses: [HeadPose] = [
            try .make(x: 0.4, y: -0.2, z: 1.1, yawDegrees: 0, pitchDegrees: 0, rollDegrees: 0),
            try .make(x: 0, y: 0, z: 0, yawDegrees: 90, pitchDegrees: 0, rollDegrees: 0),
            try .make(x: 0, y: 0, z: 0, yawDegrees: 0, pitchDegrees: -90, rollDegrees: 0),
            try .make(x: 0, y: 0, z: 0, yawDegrees: 0, pitchDegrees: 0, rollDegrees: 180),
            try .make(x: -0.683, y: 0.007, z: 0.777, yawDegrees: -17, pitchDegrees: -12, rollDegrees: 33)
        ]
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        for (name, operation) in operations {
            let baseline = FailingHIDClient(failureIndex: nil)
            try operation(SimulatorHIDController(client: baseline, messages: messages))
            for pose in poses {
                let client = FailingHIDClient(failureIndex: nil)
                try operation(SimulatorHIDController(client: client, messages: messages, headPose: pose))
                XCTAssertEqual(client.handStates, baseline.handStates, name)
                XCTAssertEqual(client.spatialFrames.count, baseline.spatialFrames.count, name)
                let rotation = simd_quatf(ix: pose.quaternionX, iy: pose.quaternionY, iz: pose.quaternionZ, r: pose.quaternionW)
                let position = SIMD3(pose.x, pose.y, pose.z)
                var positionError: Float = 0
                var orientationError: Float = 0
                var rayError: Float = 0
                for (local, world) in zip(baseline.spatialFrames, client.spatialFrames) {
                    for (p, q) in [(local.leftPosition, world.leftPosition), (local.rightPosition, world.rightPosition)] {
                        positionError = max(positionError, simd_length(q - (position + rotation.act(p))))
                    }
                    for (p, q) in [(local.leftOrientation, world.leftOrientation), (local.rightOrientation, world.rightOrientation)] {
                        let expected = simd_mul(rotation, simd_quatf(vector: p)).vector
                        orientationError = max(orientationError, min(simd_length(q - expected), simd_length(q + expected)))
                    }
                    rayError = max(rayError,
                        simd_length(world.origin - (position + rotation.act(local.origin))),
                        simd_length(world.direction - rotation.act(local.direction)))
                }
                XCTAssertLessThan(positionError, 0.0001, "\(name) world hand position at \(pose)")
                XCTAssertLessThan(orientationError, 0.0001, "\(name) world hand orientation at \(pose)")
                XCTAssertLessThan(rayError, 0.0001, "\(name) world gaze at \(pose)")
            }
        }
    }

    func testSpatialOperationsEnableNativeIndicatorExactlyOnceBeforeSending() throws {
        let geometry = DisplayGeometry(width: 3840, height: 2160)
        let operations: [(SimulatorHIDController) throws -> Void] = [
            { try $0.gaze(x: 1920, y: 1080, geometry: geometry) },
            { try $0.click(x: 1920, y: 1080, hand: .left, geometry: geometry) },
            { try $0.click(x: 1920, y: 1080, hand: .right, geometry: geometry) },
            { try $0.longPress(x: 1920, y: 1080, durationMilliseconds: 1, geometry: geometry) },
            { try $0.doubleClick(x: 1920, y: 1080, geometry: geometry) },
            { try $0.drag(fromX: 1920, fromY: 1080, toX: 2200, toY: 1080, durationMilliseconds: 1, geometry: geometry) },
            { try $0.magnify(x: 1920, y: 1080, scale: 1.5, durationMilliseconds: 1, geometry: geometry) },
            { try $0.rotate(x: 1920, y: 1080, degrees: 45, durationMilliseconds: 1, geometry: geometry) },
            { try $0.setHeadPose(.identity, showNativeIndicator: true) }
        ]
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        for operation in operations {
            let client = FailingHIDClient(failureIndex: nil)
            var indicatorCalls = 0
            let controller = SimulatorHIDController(client: client, messages: messages) {
                XCTAssertEqual(client.sentCount, 0)
                indicatorCalls += 1
            }
            try operation(controller)
            XCTAssertEqual(indicatorCalls, 1)
            XCTAssertGreaterThan(client.sentCount, 0)
        }
    }

    func testInvalidSpatialArgumentsAndNonSpatialInputDoNotEnableIndicator() throws {
        let geometry = DisplayGeometry(width: 3840, height: 2160)
        let client = FailingHIDClient(failureIndex: nil)
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime())
        ) { XCTFail("Unexpected indicator change") }

        XCTAssertThrowsError(try controller.gaze(x: -1, y: 0, geometry: geometry))
        XCTAssertThrowsError(try controller.click(x: 3840, y: 0, geometry: geometry))
        XCTAssertThrowsError(try controller.longPress(x: 0, y: 0, durationMilliseconds: 0, geometry: geometry))
        XCTAssertThrowsError(try controller.doubleClick(x: 0, y: 2160, geometry: geometry))
        XCTAssertThrowsError(try controller.drag(fromX: 0, fromY: 0, toX: -1, toY: 0, durationMilliseconds: 100, geometry: geometry))
        XCTAssertThrowsError(try controller.magnify(x: 0, y: 0, scale: 0, durationMilliseconds: 100, geometry: geometry))
        XCTAssertThrowsError(try controller.rotate(x: 0, y: 0, degrees: .infinity, durationMilliseconds: 100, geometry: geometry))
        XCTAssertThrowsError(try HeadPose.make(x: .nan, y: 0, z: 0, yawDegrees: 0, pitchDegrees: 0, rollDegrees: 0))
        XCTAssertEqual(client.sentCount, 0)
        try controller.home()
        try controller.keyChord([0x04])
        XCTAssertEqual(client.sentCount, 4)
    }

    func testHandoffPosePreservesIndicatorAndSendsNativeTransform() throws {
        let client = FailingHIDClient(failureIndex: nil)
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime())
        ) { XCTFail("Handoff must preserve indicator visibility") }
        let pose = try HeadPose.make(x: -0.683, y: 0.007, z: 0.777, yawDegrees: -17, pitchDegrees: -12, rollDegrees: 0)
        try controller.setHeadPose(pose, showNativeIndicator: false)
        XCTAssertEqual(client.sentCount, 1)
        XCTAssertEqual(client.headPoses.count, 1)
        let delivered = try XCTUnwrap(client.headPoses.first)
        XCTAssertEqual(delivered[0], pose.x, accuracy: 0.0001)
        XCTAssertEqual(delivered[1], pose.y, accuracy: 0.0001)
        XCTAssertEqual(delivered[2], pose.z, accuracy: 0.0001)
        XCTAssertEqual(delivered[3], pose.quaternionX, accuracy: 0.0001)
        XCTAssertEqual(delivered[4], pose.quaternionY, accuracy: 0.0001)
        XCTAssertEqual(delivered[5], pose.quaternionZ, accuracy: 0.0001)
        XCTAssertEqual(delivered[6], pose.quaternionW, accuracy: 0.0001)
    }

    func testIndicatorFailureDoesNotSendInput() throws {
        let client = FailingHIDClient(failureIndex: nil)
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime())
        ) { throw RoamerError.message("Indicator unavailable") }
        XCTAssertThrowsError(try controller.click(x: 1920, y: 1080, geometry: .init(width: 3840, height: 2160)))
        XCTAssertEqual(client.sentCount, 0)
    }

    func testReleaseRetryDoesNotResendAlreadyReleasedKeys() throws {
        let client = FailingHIDClient(failureIndex: 5)
        let controller = SimulatorHIDController(client: client, messages: IndigoMessages(runtime: try PrivateRuntime()))
        XCTAssertThrowsError(try controller.keyChord([0xE0, 0xE1, 0x04]))
        XCTAssertEqual(client.keys.map(\.usage), [0xE0, 0xE1, 0x04, 0x04, 0xE1, 0xE1, 0xE0])
        XCTAssertEqual(client.keys.map(\.operation), [1, 1, 1, 2, 2, 2, 2])
    }

    func testCleanupFailureIsReportedWithOriginalInputFailure() throws {
        let client = FailingHIDClient(failureIndices: [2, 3])
        let controller = SimulatorHIDController(
            client: client,
            messages: IndigoMessages(runtime: try PrivateRuntime())
        )

        XCTAssertThrowsError(try controller.click(
            x: 1920, y: 1080,
            geometry: DisplayGeometry(width: 3840, height: 2160)
        )) { error in
            XCTAssertTrue(String(describing: error).contains("release failed"))
            XCTAssertTrue(String(describing: error).contains("DeliveredHIDCompletionFailure"))
        }
        XCTAssertEqual(client.pinches, [false, true, false])
    }

    func testKeyboardCleanupAttemptsAllRemainingKeysAndReportsFailure() throws {
        let client = FailingHIDClient(failureIndices: [3, 4])
        let controller = SimulatorHIDController(
            client: client,
            messages: IndigoMessages(runtime: try PrivateRuntime())
        )

        XCTAssertThrowsError(try controller.keyChord([0xE0, 0xE1, 0x04])) { error in
            XCTAssertTrue(String(describing: error).contains("release failed"))
        }
        XCTAssertEqual(client.keys.map(\.usage), [0xE0, 0xE1, 0x04, 0x04, 0xE1, 0xE0])
        XCTAssertEqual(client.keys.map(\.operation), [1, 1, 1, 2, 2, 2])
    }

    func testInterruptionBeforeInputDoesNotSendOrChangeIndicator() throws {
        let cancellation = InputInterruption()
        cancellation.request()
        let client = FailingHIDClient(failureIndex: nil)
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime()),
            interruption: cancellation
        ) { XCTFail("Cancelled input changed indicator visibility") }
        XCTAssertThrowsError(try controller.home())
        XCTAssertThrowsError(try controller.gaze(x: 1920, y: 1080, geometry: .init(width: 3840, height: 2160)))
        XCTAssertThrowsError(try controller.keyChord([0x04]))
        XCTAssertEqual(client.sentCount, 0)
    }

    func testInterruptionAfterPinchDownReleasesAndStopsSequence() throws {
        let geometry = DisplayGeometry(width: 3840, height: 2160)
        let operations: [(SimulatorHIDController) throws -> Void] = [
            { try $0.click(x: 1920, y: 1080, hand: .left, geometry: geometry) },
            { try $0.click(x: 1920, y: 1080, hand: .right, geometry: geometry) },
            { try $0.longPress(x: 1920, y: 1080, durationMilliseconds: 500, geometry: geometry) },
            { try $0.doubleClick(x: 1920, y: 1080, geometry: geometry) },
            { try $0.drag(fromX: 1920, fromY: 1080, toX: 2200, toY: 1080, durationMilliseconds: 200, hand: .left, geometry: geometry) },
            { try $0.drag(fromX: 1920, fromY: 1080, toX: 2200, toY: 1080, durationMilliseconds: 200, hand: .right, geometry: geometry) },
            { try $0.magnify(x: 1920, y: 1080, scale: 1.5, durationMilliseconds: 200, geometry: geometry) },
            { try $0.rotate(x: 1920, y: 1080, degrees: 45, durationMilliseconds: 200, geometry: geometry) }
        ]
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        for operation in operations {
            let cancellation = InputInterruption()
            let client = FailingHIDClient(failureIndex: nil)
            client.onSend = { index in if index == 2 { cancellation.request() } }
            let controller = SimulatorHIDController(client: client, messages: messages, interruption: cancellation)
            XCTAssertThrowsError(try operation(controller)) {
                XCTAssertTrue(String(describing: $0).contains("interrupted"))
            }
            XCTAssertEqual(client.pinches, [false, true, false])
        }
    }

    func testInterruptionAfterNeutralGazeDoesNotStartPinch() throws {
        let cancellation = InputInterruption()
        let client = FailingHIDClient(failureIndex: nil)
        client.onSend = { _ in cancellation.request() }
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime()), interruption: cancellation
        )
        XCTAssertThrowsError(try controller.click(x: 1920, y: 1080, geometry: .init(width: 3840, height: 2160)))
        XCTAssertEqual(client.pinches, [false])
    }

    func testInterruptionReleasesHomeAndAllOwnedKeys() throws {
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        let homeCancellation = InputInterruption()
        let homeClient = FailingHIDClient(failureIndex: nil)
        homeClient.onSend = { _ in homeCancellation.request() }
        let home = SimulatorHIDController(client: homeClient, messages: messages, interruption: homeCancellation)
        XCTAssertThrowsError(try home.home())
        XCTAssertEqual(homeClient.keys.map(\.operation), [1, 2])

        let keyCancellation = InputInterruption()
        let keyClient = FailingHIDClient(failureIndex: nil)
        keyClient.onSend = { index in if index == 2 { keyCancellation.request() } }
        let key = SimulatorHIDController(client: keyClient, messages: messages, interruption: keyCancellation)
        XCTAssertThrowsError(try key.keyChord([0xE0, 0xE1, 0x04]))
        XCTAssertEqual(keyClient.keys.map(\.usage), [0xE0, 0xE1, 0xE1, 0xE0])
        XCTAssertEqual(keyClient.keys.map(\.operation), [1, 1, 2, 2])
    }

    func testEveryGestureMessageBoundaryStopsAndReleasesExactlyOwnedInput() throws {
        let geometry = DisplayGeometry(width: 3840, height: 2160)
        let operations: [(String, (SimulatorHIDController) throws -> Void)] = [
            ("click-left", { try $0.click(x: 0, y: 0, hand: .left, geometry: geometry) }),
            ("click-right", { try $0.click(x: 3839, y: 2159, geometry: geometry) }),
            ("long-press", { try $0.longPress(x: 1920, y: 1080, durationMilliseconds: 1, geometry: geometry) }),
            ("double-click", { try $0.doubleClick(x: 1920, y: 1080, geometry: geometry) }),
            ("drag-left", { try $0.drag(fromX: 0, fromY: 0, toX: 3839, toY: 2159, durationMilliseconds: 1, hand: .left, geometry: geometry) }),
            ("drag-right", { try $0.drag(fromX: 3839, fromY: 2159, toX: 0, toY: 0, durationMilliseconds: 1, hand: .right, geometry: geometry) }),
            ("magnify-minimum", { try $0.magnify(x: 1920, y: 1080, scale: 0.4, durationMilliseconds: 1, geometry: geometry) }),
            ("magnify-maximum", { try $0.magnify(x: 1920, y: 1080, scale: 2.5, durationMilliseconds: 1, geometry: geometry) }),
            ("rotate-negative", { try $0.rotate(x: 1920, y: 1080, degrees: -180, durationMilliseconds: 1, geometry: geometry) }),
            ("rotate-positive", { try $0.rotate(x: 1920, y: 1080, degrees: 180, durationMilliseconds: 1, geometry: geometry) })
        ]
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        let pose = try HeadPose.make(x: -0.683, y: 0.007, z: 0.777, yawDegrees: -17, pitchDegrees: -12, rollDegrees: 33)
        for (name, operation) in operations {
            let baseline = FailingHIDClient(failureIndex: nil)
            try operation(SimulatorHIDController(client: baseline, messages: messages, headPose: pose))
            for index in 1...baseline.sentCount {
                let cancellation = InputInterruption()
                let client = FailingHIDClient(failureIndex: nil)
                client.onSend = { sent in if sent == index { cancellation.request() } }
                let controller = SimulatorHIDController(client: client, messages: messages, headPose: pose, interruption: cancellation)
                XCTAssertThrowsError(try operation(controller), "\(name) message \(index)")
                var expected = Array(baseline.pinches.prefix(index))
                if expected.last == true { expected.append(false) }
                XCTAssertEqual(client.pinches, expected, "\(name) message \(index)")
                XCTAssertEqual(client.handStates.last, 0, "\(name) left/right release")
                var expectedFrames = Array(baseline.spatialFrames.prefix(index))
                if baseline.pinches[index - 1] {
                    expectedFrames.append(baseline.spatialFrames[index - 1])
                }
                XCTAssertEqual(client.spatialFrames, expectedFrames, "\(name) interrupted world-space frames at \(index)")
                let failedClient = FailingHIDClient(failureIndex: index)
                let failedController = SimulatorHIDController(client: failedClient, messages: messages, headPose: pose)
                XCTAssertThrowsError(try operation(failedController), "\(name) delivery failure \(index)")
                XCTAssertEqual(Array(failedClient.spatialFrames.prefix(index)), Array(baseline.spatialFrames.prefix(index)))
                if baseline.pinches[index - 1] {
                    XCTAssertEqual(failedClient.handStates.last, 0)
                    XCTAssertEqual(failedClient.spatialFrames.last, baseline.spatialFrames[index - 1])
                }
            }
        }
    }

    func testMaximumHoldIsInterruptibleAndReportsReleaseFailure() throws {
        let cancellation = InputInterruption()
        let client = FailingHIDClient(failureIndex: 3)
        client.onSend = { index in if index == 2 { cancellation.request() } }
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime()), interruption: cancellation
        )
        let start = ContinuousClock.now
        XCTAssertThrowsError(try controller.longPress(
            x: 1920, y: 1080, durationMilliseconds: 60_000,
            geometry: .init(width: 3840, height: 2160)
        )) {
            XCTAssertTrue(String(describing: $0).contains("interrupted"))
            XCTAssertTrue(String(describing: $0).contains("release failed"))
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        XCTAssertEqual(client.pinches, [false, true, false])
    }

    func testEveryKeyBoundaryReleasesRemainingKeysWithoutDuplicateRelease() throws {
        let usages: [UInt32] = [0xE0, 0xE1, 0x04]
        let messages = IndigoMessages(runtime: try PrivateRuntime())
        for stop in 1...6 {
            let cancellation = InputInterruption()
            let client = FailingHIDClient(failureIndex: nil)
            client.onSend = { index in if index == stop { cancellation.request() } }
            let controller = SimulatorHIDController(client: client, messages: messages, interruption: cancellation)
            XCTAssertThrowsError(try controller.keyChord(usages))
            var pressed = Set<UInt32>()
            for event in client.keys {
                if event.operation == 1 {
                    XCTAssertTrue(pressed.insert(event.usage).inserted)
                } else {
                    XCTAssertNotNil(pressed.remove(event.usage), "duplicate or unowned release")
                }
            }
            XCTAssertTrue(pressed.isEmpty)
            XCTAssertEqual(client.keys.count, 2 * min(stop, usages.count))
        }
    }

    func testInterruptedTextDoesNotContinueTyping() throws {
        let cancellation = InputInterruption()
        let client = FailingHIDClient(failureIndex: nil)
        client.onSend = { index in if index == 2 { cancellation.request() } }
        let controller = SimulatorHIDController(
            client: client, messages: IndigoMessages(runtime: try PrivateRuntime()), interruption: cancellation
        )
        XCTAssertThrowsError(try controller.typeText(KeyboardTextPlan("ABC 123")))
        XCTAssertEqual(client.keys.map(\.usage), [0xE1, 0x04, 0x04, 0xE1])
        XCTAssertEqual(client.keys.map(\.operation), [1, 1, 2, 2])
    }

    func testFailedHomeDownStillReleasesButton() throws {
        let client = FailingHIDClient(failureIndex: 1)
        let controller = SimulatorHIDController(
            client: client,
            messages: IndigoMessages(runtime: try PrivateRuntime())
        )

        XCTAssertThrowsError(try controller.home())
        XCTAssertEqual(client.keys.map(\.operation), [1, 2])
    }

    func testFailedPinchDownStillReleasesBothHandSelections() throws {
        for hand in [HandSide.left, .right] {
            let client = FailingHIDClient(failureIndex: 2)
            let controller = SimulatorHIDController(
                client: client,
                messages: IndigoMessages(runtime: try PrivateRuntime())
            )

            XCTAssertThrowsError(try controller.click(
                x: 1920, y: 1080, hand: hand,
                geometry: DisplayGeometry(width: 3840, height: 2160)
            ))
            XCTAssertEqual(client.pinches, [false, true, false])
        }
    }

    func testFailedKeyDownStillReleasesAttemptedKeyAndModifier() throws {
        let client = FailingHIDClient(failureIndex: 2)
        let controller = SimulatorHIDController(
            client: client,
            messages: IndigoMessages(runtime: try PrivateRuntime())
        )

        XCTAssertThrowsError(try controller.keyChord([0xE1, 0x04]))
        XCTAssertEqual(client.keys.map(\.usage), [0xE1, 0x04, 0x04, 0xE1])
        XCTAssertEqual(client.keys.map(\.operation), [1, 1, 2, 2])
    }

    func testKeyChordReleasesInReverseOrderOnSuccess() throws {
        let client = FailingHIDClient(failureIndex: nil)
        let controller = SimulatorHIDController(
            client: client,
            messages: IndigoMessages(runtime: try PrivateRuntime())
        )

        try controller.keyChord([0xE0, 0xE1, 0x04])
        XCTAssertEqual(client.keys.map(\.usage), [0xE0, 0xE1, 0x04, 0x04, 0xE1, 0xE0])
        XCTAssertEqual(client.keys.map(\.operation), [1, 1, 1, 2, 2, 2])
    }

    func testFailedDragMovementReleasesEitherHand() throws {
        for hand in [HandSide.left, .right] {
            let client = FailingHIDClient(failureIndex: 3)
            let controller = SimulatorHIDController(
                client: client,
                messages: IndigoMessages(runtime: try PrivateRuntime())
            )

            XCTAssertThrowsError(try controller.drag(
                fromX: 1920, fromY: 1080, toX: 2200, toY: 1080,
                durationMilliseconds: 100, hand: hand,
                geometry: DisplayGeometry(width: 3840, height: 2160)
            ))
            XCTAssertEqual(client.pinches, [false, true, true, false])
        }
    }

    func testFailedTwoHandMovementReleasesBothHands() throws {
        let gestures: [(SimulatorHIDController) throws -> Void] = [
            { controller in
                try controller.magnify(
                    x: 1920, y: 1080, scale: 1.5, durationMilliseconds: 100,
                    geometry: DisplayGeometry(width: 3840, height: 2160)
                )
            },
            { controller in
                try controller.rotate(
                    x: 1920, y: 1080, degrees: 45, durationMilliseconds: 100,
                    geometry: DisplayGeometry(width: 3840, height: 2160)
                )
            },
        ]
        for gesture in gestures {
            let client = FailingHIDClient(failureIndex: 3)
            let controller = SimulatorHIDController(
                client: client,
                messages: IndigoMessages(runtime: try PrivateRuntime())
            )

            XCTAssertThrowsError(try gesture(controller))
            XCTAssertEqual(client.pinches, [false, true, true, false])
        }
    }
}

private struct SpatialHIDFrame: Equatable {
    let origin: SIMD3<Float>
    let direction: SIMD3<Float>
    let leftPosition: SIMD3<Float>
    let rightPosition: SIMD3<Float>
    let leftOrientation: SIMD4<Float>
    let rightOrientation: SIMD4<Float>

    init(_ message: UnsafeMutableRawPointer) {
        func read(_ offset: Int) -> Float { message.loadUnaligned(fromByteOffset: offset, as: Float.self) }
        func position(_ offset: Int) -> SIMD3<Float> { SIMD3(read(offset), read(offset + 4), read(offset + 8)) }
        func quaternion(_ offset: Int) -> SIMD4<Float> { SIMD4(read(offset), read(offset + 4), read(offset + 8), read(offset + 12)) }
        origin = position(0x47)
        direction = position(0x57)
        leftPosition = position(0x67)
        rightPosition = position(0x87)
        leftOrientation = quaternion(0x77)
        rightOrientation = quaternion(0x97)
    }
}

private final class FailingHIDClient: NSObject, SimulatorHIDClientMessaging {
    let failureIndices: Set<Int>
    var sentCount = 0
    var onSend: ((Int) -> Void)?
    var pinches: [Bool] = []
    var handStates: [UInt8] = []
    var spatialFrames: [SpatialHIDFrame] = []
    var headPoses: [[Float]] = []
    var keys: [(usage: UInt32, operation: UInt32)] = []

    init(failureIndex: Int?) {
        failureIndices = Set(failureIndex.map { [$0] } ?? [])
    }

    init(failureIndices: Set<Int>) {
        self.failureIndices = failureIndices
    }

    func initWithDevice(
        _ device: Any,
        error: AutoreleasingUnsafeMutablePointer<AnyObject?>?
    ) -> AnyObject? {
        self
    }

    func send(
        withMessage message: UnsafeMutableRawPointer,
        freeWhenDone: Bool,
        completionQueue: DispatchQueue,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        sentCount += 1
        onSend?(sentCount)
        if message.loadUnaligned(fromByteOffset: 0x30, as: UInt32.self) == 302 {
            let left = message.loadUnaligned(fromByteOffset: 0x38, as: UInt8.self) != 0
            let right = message.loadUnaligned(fromByteOffset: 0x3f, as: UInt8.self) != 0
            spatialFrames.append(SpatialHIDFrame(message))
            handStates.append((left ? 1 : 0) | (right ? 2 : 0))
            pinches.append(left || right)
        } else if message.loadUnaligned(fromByteOffset: 0x30, as: UInt32.self) == 300 {
            headPoses.append([0x54, 0x58, 0x5c, 0x64, 0x68, 0x6c, 0x70].map {
                message.loadUnaligned(fromByteOffset: $0, as: Float.self)
            })
        } else {
            keys.append((
                usage: message.loadUnaligned(fromByteOffset: 0x3c, as: UInt32.self),
                operation: message.loadUnaligned(fromByteOffset: 0x34, as: UInt32.self)
            ))
        }
        if freeWhenDone { free(message) }
        let error = failureIndices.contains(sentCount)
            ? NSError(domain: "DeliveredHIDCompletionFailure", code: 1)
            : nil
        completionQueue.async { completion(error) }
    }
}
