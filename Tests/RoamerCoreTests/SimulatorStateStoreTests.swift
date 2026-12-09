import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorStateStoreTests: XCTestCase {
    private var directory: URL!
    private let udid = "TEST-UDID"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func pose(_ x: Double) throws -> HeadPose {
        try HeadPose.make(x: x, y: 0.2, z: -0.3, yawDegrees: 10, pitchDegrees: 20, rollDegrees: 30)
    }

    func testMissingStateUsesNativePose() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native), native)
    }

    func testActiveOverrideDistinguishesNativePoseFromOwnedOverride() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        XCTAssertNil(try store.activeHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native))
        try store.saveHeadPose(native, nativePose: native, udid: udid, bootIdentifier: "boot")
        XCTAssertEqual(try store.activeHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native), native)
        let moved = try pose(2)
        XCTAssertNil(try store.activeHeadPose(udid: udid, bootIdentifier: "boot", nativePose: moved))
        XCTAssertNil(try store.activeHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native))
        try store.markHeadPoseUncertain(udid: udid, bootIdentifier: "boot")
        XCTAssertThrowsError(try store.activeHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native))
        XCTAssertNil(try store.activeHeadPose(udid: udid, bootIdentifier: "replacement", nativePose: native))
    }

    func testSavedPoseLoadsWithinSameBootSession() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        let override = try pose(1)
        try store.saveHeadPose(override, nativePose: native, udid: udid, bootIdentifier: "boot")
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native), override)
    }

    func testBootChangeInvalidatesSavedPose() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        try store.saveHeadPose(try pose(1), nativePose: .identity, udid: udid, bootIdentifier: "old")
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "new", nativePose: native), native)
    }

    func testNativeMovementInvalidatesOverridePermanently() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        let moved = try pose(2)
        try store.saveHeadPose(try pose(1), nativePose: native, udid: udid, bootIdentifier: "boot")
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: moved), moved)
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native), native)
    }

    func testUncertainDeliveryRequiresRecoveryWithinSameBoot() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        try store.saveHeadPose(try pose(1), nativePose: native, udid: udid, bootIdentifier: "boot")
        try store.markHeadPoseUncertain(udid: udid, bootIdentifier: "boot")
        XCTAssertThrowsError(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native))
        try store.clearHeadPose(udid: udid)
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: native), native)
    }

    func testUncertainDeliveryFromPreviousBootUsesNativePose() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let native = try pose(0.5)
        try store.markHeadPoseUncertain(udid: udid, bootIdentifier: "old")
        XCTAssertEqual(try store.loadHeadPose(udid: udid, bootIdentifier: "new", nativePose: native), native)
    }

    func testLegacyCacheRequiresExplicitHandoff() throws {
        struct LegacyState: Encodable {
            let bootIdentifier: String
            let headPose: HeadPose
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(LegacyState(bootIdentifier: "boot", headPose: try pose(1)))
        try data.write(to: directory.appendingPathComponent(udid + ".json"))
        let store = SimulatorStateStore(rootURL: directory)
        XCTAssertThrowsError(try store.loadHeadPose(udid: udid, bootIdentifier: "boot", nativePose: .identity))
    }

    func testInputLockExcludesOtherWritersAndReleasesAfterFailure() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let other = SimulatorStateStore(rootURL: directory)
        XCTAssertThrowsError(try store.withInputLock(udid: udid) {
            XCTAssertThrowsError(try other.withInputLock(udid: udid) { XCTFail("Conflicting writer acquired lock") })
            XCTAssertEqual(try other.withInputLock(udid: "OTHER-UDID") { 1 }, 1)
            throw RoamerError.message("Expected failure")
        })
        XCTAssertEqual(try other.withInputLock(udid: udid) { 2 }, 2)
    }

    func testTestRunLockExcludesSameDeviceAndReleasesAfterFailure() throws {
        let store = SimulatorStateStore(rootURL: directory)
        let other = SimulatorStateStore(rootURL: directory)
        XCTAssertThrowsError(try store.withTestRunLock(udid: udid) {
            XCTAssertThrowsError(try other.withTestRunLock(udid: udid) { XCTFail("Conflicting test run acquired lock") })
            XCTAssertEqual(try other.withTestRunLock(udid: "OTHER-UDID") { 1 }, 1)
            XCTAssertEqual(try store.withInputLock(udid: udid) { 2 }, 2)
            throw RoamerError.message("Expected failure")
        })
        XCTAssertEqual(try other.withTestRunLock(udid: udid) { 3 }, 3)
    }

}
