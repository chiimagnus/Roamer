import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorHIDControllerTests: XCTestCase {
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
            { _ = try $0.pose(x: 0, y: 0, z: 0, yawDegrees: 0, pitchDegrees: 0, rollDegrees: 0) }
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
        XCTAssertThrowsError(try controller.pose(x: .nan, y: 0, z: 0, yawDegrees: 0, pitchDegrees: 0, rollDegrees: 0))
        XCTAssertEqual(client.sentCount, 0)
        try controller.home()
        try controller.keyChord([0x04])
        XCTAssertEqual(client.sentCount, 4)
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

private final class FailingHIDClient: NSObject, SimulatorHIDClientMessaging {
    let failureIndices: Set<Int>
    var sentCount = 0
    var pinches: [Bool] = []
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
        if message.loadUnaligned(fromByteOffset: 0x30, as: UInt32.self) == 302 {
            pinches.append(
                message.loadUnaligned(fromByteOffset: 0x38, as: UInt8.self) != 0
                    || message.loadUnaligned(fromByteOffset: 0x3f, as: UInt8.self) != 0
            )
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
