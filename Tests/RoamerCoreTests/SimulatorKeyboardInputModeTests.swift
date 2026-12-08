import Foundation
import XCTest
@testable import RoamerCore

final class SimulatorKeyboardInputModeTests: XCTestCase {
    func testDecodesCurrentInputMode() throws {
        let data = try plistData([
            "KeyboardsCurrentAndNext": [
                "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic",
                "en_US",
            ],
        ])

        let mode = try SimulatorKeyboardInputMode.decode(from: data)

        XCTAssertEqual(
            mode.identifier,
            "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic"
        )
        XCTAssertFalse(mode.supportsVerifiedTextTyping)
    }

    func testOnlyVerifiedEnglishUSModeAllowsTyping() throws {
        let english = try SimulatorKeyboardInputMode.decode(
            from: try plistData([
                "KeyboardsCurrentAndNext": [
                    "en_US@sw=QWERTY;hw=Automatic",
                    "zh_Hans-Pinyin",
                ],
            ])
        )
        let unverifiedPlainIdentifier = try SimulatorKeyboardInputMode.decode(
            from: try plistData([
                "KeyboardsCurrentAndNext": ["en_US", "zh_Hans-Pinyin"],
            ])
        )

        XCTAssertTrue(english.supportsVerifiedTextTyping)
        XCTAssertFalse(unverifiedPlainIdentifier.supportsVerifiedTextTyping)
    }

    func testMissingCurrentModeFails() throws {
        XCTAssertThrowsError(
            try SimulatorKeyboardInputMode.decode(
                from: try plistData(["KeyboardsCurrentAndNext": []])
            )
        )
        XCTAssertThrowsError(
            try SimulatorKeyboardInputMode.decode(
                from: try plistData([:])
            )
        )
    }

    func testDisagreeingKeyboardRecordsDoNotAuthorizeTyping() throws {
        let english = "en_US@sw=QWERTY;hw=Automatic"
        let pinyin = "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic"
        for (current, lastUsed) in [(english, pinyin), (pinyin, english)] {
            let data = try plistData([
                "KeyboardsCurrentAndNext": [current, current],
                "KeyboardLastUsed": lastUsed,
            ])
            XCTAssertThrowsError(try SimulatorKeyboardInputMode.decode(from: data))
        }
        let stable = try plistData([
            "KeyboardsCurrentAndNext": [english, english, pinyin],
            "KeyboardLastUsed": english,
        ])
        XCTAssertTrue(try SimulatorKeyboardInputMode.decode(from: stable).supportsVerifiedTextTyping)
    }

    func testDecodesLiveDefaultsXMLExport() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["KeyboardsCurrentAndNext": ["en_US@sw=QWERTY;hw=Automatic"]],
            format: .xml,
            options: 0
        )

        XCTAssertTrue(try SimulatorKeyboardInputMode.decode(from: data).supportsVerifiedTextTyping)
    }

    private func plistData(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: value,
            format: .binary,
            options: 0
        )
    }
}
