import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorInventoryTests: XCTestCase {
    private let a = "AAAAAAAA-AAAA-4AAA-AAAA-AAAAAAAAAAAA"
    private let b = "BBBBBBBB-BBBB-4BBB-BBBB-BBBBBBBBBBBB"
    private let c = "CCCCCCCC-CCCC-4CCC-CCCC-CCCCCCCCCCCC"
    private let runtime = "com.apple.CoreSimulator.SimRuntime.xrOS-27-2"
    private let olderRuntime = "com.apple.CoreSimulator.SimRuntime.xrOS-26-0"

    private func entry(_ id: String, state: String = "Booted", available: Bool = true,
                       type: String = "Apple-Vision-Pro-4K", name: String = "Same Name") -> [String: Any] {
        ["udid": id, "dataPath": "/fixture/\(id)/data", "state": state,
         "isAvailable": available, "name": name,
         "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.\(type)"]
    }

    private func inventory(_ entries: [String: [[String: Any]]]) throws -> SimulatorInventory {
        try JSONDecoder().decode(SimulatorInventory.self, from: JSONSerialization.data(withJSONObject: ["devices": entries]))
    }

    func testSingleSupportedBootedDeviceAndCaseInsensitiveExactUDID() throws {
        let list = try inventory([runtime: [entry(a), entry(b, state: "Shutdown")], olderRuntime: [entry(c)]])
        XCTAssertEqual(try list.select(udid: nil).udid, a)
        let selected = try list.select(udid: UUID(uuidString: a.lowercased()))
        XCTAssertEqual(selected.udid, a)
        XCTAssertEqual(selected.dataPath, "/fixture/\(a)/data")
    }

    func testExplicitSelectionDoesNotGuessByNameOrderOrOtherDevice() throws {
        for entries in [[entry(a), entry(b)], [entry(b), entry(a)]] {
            let list = try inventory([runtime: entries])
            XCTAssertThrowsError(try list.select(udid: nil)) {
                XCTAssertTrue(String(describing: $0).contains("--device"))
            }
            XCTAssertEqual(try list.select(udid: UUID(uuidString: a)).udid, a)
            XCTAssertEqual(try list.select(udid: UUID(uuidString: b)).udid, b)
            XCTAssertThrowsError(try list.select(udid: UUID(uuidString: c)))
        }
    }

    func testNoEligibleDeviceForEveryNonBootedOrUnsupportedState() throws {
        let conditions = [
            (runtime, entry(a, state: "Shutdown")),
            (runtime, entry(a, state: "Booting")),
            (runtime, entry(a, state: "Shutting Down")),
            (runtime, entry(a, available: false)),
            (runtime, entry(a, type: "iPhone-17")),
            (olderRuntime, entry(a)),
            ("com.apple.CoreSimulator.SimRuntime.iOS-27-2", entry(a))
        ]
        for (runtime, candidate) in conditions {
            let list = try inventory([runtime: [candidate]])
            XCTAssertThrowsError(try list.select(udid: nil))
            XCTAssertThrowsError(try list.select(udid: UUID(uuidString: a)))
        }
        XCTAssertThrowsError(try inventory([:]).select(udid: nil))
    }

    func testInventoryIncludesUnavailableAndShutdownButExcludesNonAVP() throws {
        let list = try inventory([runtime: [entry(a), entry(b, state: "Shutdown"), entry(c, type: "iPhone-17")],
                                  olderRuntime: [entry(c, state: "Shutdown", available: false)]])
        XCTAssertEqual(list.listedDevices.count, 3)
        XCTAssertEqual(list.listedDevices.first?.isSupported, false)
        XCTAssertEqual(list.listedDevices.first?.isAvailable, false)
        XCTAssertEqual(list.listedDevices.filter { $0.state == "Booted" }.map(\.udid), [a])
    }

    func testDuplicateUDIDCannotBeSelected() throws {
        let list = try inventory([runtime: [entry(a), entry(a)]])
        XCTAssertThrowsError(try list.select(udid: UUID(uuidString: a)))
        XCTAssertThrowsError(try list.select(udid: nil))
    }

    func testDeviceNamespaceFollowsActualDataPathAndSeparatesDuplicateUDIDs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let setA = root.appendingPathComponent("set A")
        let setB = root.appendingPathComponent("set B")
        let dataA = setA.appendingPathComponent(a).appendingPathComponent("data")
        let dataB = setB.appendingPathComponent(a).appendingPathComponent("data")
        for path in [dataA, dataB] {
            let bootstrap = path.appendingPathComponent("var/run/launchd_bootstrap.plist")
            try FileManager.default.createDirectory(at: bootstrap.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("boot".utf8).write(to: bootstrap)
        }
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: setA)
        let first = try SimulatorDevice(udid: a, dataPath: dataA.path, deviceSetPath: setA.path)
        let alternate = try SimulatorDevice(udid: a, dataPath: alias.appendingPathComponent(a).appendingPathComponent("data").path)
        let second = try SimulatorDevice(udid: a, dataPath: dataB.path, deviceSetPath: setB.path)
        XCTAssertEqual(first.simctlArguments("io", ["enumerate"]), ["simctl", "--set", setA.path, "io", a, "enumerate"])
        XCTAssertEqual(first.stateKey, alternate.stateKey)
        XCTAssertNotEqual(first.stateKey, second.stateKey)
        XCTAssertEqual(first.defaultScreenshotPath, alternate.defaultScreenshotPath)
        XCTAssertNotEqual(first.defaultScreenshotPath, second.defaultScreenshotPath)

        let store = SimulatorStateStore(rootURL: root.appendingPathComponent("state"))
        let pose = try HeadPose.make(x: 1, y: 2, z: 3, yawDegrees: 10, pitchDegrees: 20, rollDegrees: 30)
        try store.saveHeadPose(pose, nativePose: .identity, udid: first.stateKey, bootIdentifier: "boot")
        XCTAssertEqual(try store.loadHeadPose(udid: alternate.stateKey, bootIdentifier: "boot", nativePose: .identity), pose)
        XCTAssertEqual(try store.loadHeadPose(udid: second.stateKey, bootIdentifier: "boot", nativePose: .identity), .identity)
        try store.withInputLock(udid: first.stateKey) {
            XCTAssertThrowsError(try store.withInputLock(udid: alternate.stateKey) {})
            XCTAssertNoThrow(try store.withInputLock(udid: second.stateKey) {})
        }
    }
}
