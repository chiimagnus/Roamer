import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorInputOwnershipTests: XCTestCase {
    private func withFixture(_ test: (SimulatorService, SimulatorStateStore, SimulatorDevice, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("device")
        let bootstrap = data.appendingPathComponent("var/run/launchd_bootstrap.plist")
        try FileManager.default.createDirectory(at: bootstrap.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("boot".utf8).write(to: bootstrap)
        let device = try SimulatorDevice(udid: "TEST-DEVICE", dataPath: data.path)
        let state = SimulatorStateStore(rootURL: root.appendingPathComponent("state"))
        try test(SimulatorService(stateStore: state), state, device, bootstrap)
    }

    func testInputScopeRejectsBootReplacementAndReleasesLock() throws {
        try withFixture { service, state, device, bootstrap in
            let original = device.bootIdentifier
            // Keep the original inode alive to guarantee the replacement is different.
            XCTAssertThrowsError(try service.withInputLock(for: device) {
                try FileManager.default.moveItem(at: bootstrap, to: bootstrap.appendingPathExtension("old"))
                try Data("reboot".utf8).write(to: bootstrap)
                XCTAssertNotEqual(try SimulatorDevice.readBootIdentifier(dataPath: device.dataPath), original)
                return 1
            }) {
                XCTAssertTrue(String(describing: $0).contains("boot changed"))
            }
            XCTAssertEqual(try state.withInputLock(udid: device.stateKey) { 2 }, 2)
        }
    }

    func testBootReplacementBetweenSelectionAndFirstOperationNeverExecutes() throws {
        try withFixture { service, _, device, bootstrap in
            try FileManager.default.moveItem(at: bootstrap, to: bootstrap.appendingPathExtension("old"))
            try Data("new boot".utf8).write(to: bootstrap)
            XCTAssertThrowsError(try service.withInputLock(for: device) {
                XCTFail("A bound operation must not enter a different boot")
            })
            XCTAssertThrowsError(try device.runSimctl("io", ["enumerate"]))
            let replacement = try SimulatorDevice(udid: device.udid, dataPath: device.dataPath)
            XCTAssertEqual(try service.withInputLock(for: replacement) { 42 }, 42)
        }
    }

    func testMissingBootNeverInvokesInput() throws {
        try withFixture { service, state, device, bootstrap in
            try FileManager.default.removeItem(at: bootstrap)
            XCTAssertThrowsError(try service.withInputLock(for: device) {
                XCTFail("Input must not execute against a missing boot")
            })
            XCTAssertEqual(try state.withInputLock(udid: device.stateKey) { 1 }, 1)
        }
    }

    func testConflictingInputNeverRunsAndOtherDeviceRemainsIndependent() throws {
        try withFixture { service, state, device, _ in
            try state.withInputLock(udid: device.stateKey) {
                XCTAssertThrowsError(try service.withInputLock(for: device) {
                    XCTFail("Conflicting input must not execute")
                }) {
                    XCTAssertTrue(String(describing: $0).contains("Another Roamer input"))
                }
                XCTAssertEqual(try state.withInputLock(udid: "OTHER-DEVICE") { 1 }, 1)
            }
            XCTAssertEqual(try service.withInputLock(for: device) { 2 }, 2)
        }
    }
}
