import Darwin
import Foundation
import Synchronization
import XCTest
@testable import RoamerCore

final class InputInterruptionTests: XCTestCase {
    func testOrdinaryCompletionPreservesResult() throws {
        XCTAssertEqual(try InputInterruption.withSignalHandling { _ in 42 }, 42)
    }

    func testActualPOSIXSignalsWakeAndCancelInput() throws {
        for number in [SIGINT, SIGTERM] {
            let start = ContinuousClock.now
            XCTAssertThrowsError(try InputInterruption.withSignalHandling { interruption in
                XCTAssertEqual(kill(getpid(), number), 0)
                try interruption.pause(seconds: 5)
            }) {
                XCTAssertTrue(String(describing: $0).contains("interrupted"))
            }
            XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        }
        // A new operation has no inherited cancellation.
        XCTAssertEqual(try InputInterruption.withSignalHandling { _ in 7 }, 7)
    }

    func testExternalInterruptionWakesLongInputPause() throws {
        let disconnected = Mutex(false)
        let interruption = InputInterruption(externalCheck: {
            if disconnected.withLock({ $0 }) {
                throw RoamerError.message("Peer disconnected")
            }
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) {
            disconnected.withLock { $0 = true }
        }
        let start = ContinuousClock.now
        XCTAssertThrowsError(try interruption.pause(seconds: 60)) {
            XCTAssertTrue(String(describing: $0).contains("Peer disconnected"))
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }

    func testRepeatedCancellationNeverRevivesInput() throws {
        let interruption = InputInterruption()
        DispatchQueue.concurrentPerform(iterations: 100) { _ in interruption.request() }
        for _ in 0..<10 {
            XCTAssertThrowsError(try interruption.check())
            XCTAssertThrowsError(try interruption.pause(seconds: 60))
        }
    }
}
