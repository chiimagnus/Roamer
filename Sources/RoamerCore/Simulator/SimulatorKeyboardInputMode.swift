import Foundation

package struct SimulatorKeyboardInputMode: Equatable, Sendable {
    package let identifier: String

    package var supportsVerifiedTextTyping: Bool {
        identifier == "en_US@sw=QWERTY;hw=Automatic"
    }

    static func decode(from data: Data) throws -> SimulatorKeyboardInputMode {
        let value: Any
        do {
            value = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            )
        } catch {
            throw RoamerError.message("无法解析 Simulator 键盘偏好：\(error)")
        }

        guard
            let dictionary = value as? [String: Any],
            let modes = dictionary["KeyboardsCurrentAndNext"] as? [String],
            let current = modes.first,
            !current.isEmpty
        else {
            throw RoamerError.message(
                "Simulator keyboard mode is not initialized or cannot be confirmed. Focus the intended field and initialize the keyboard with an intentional key event; inspect the resulting text before typing."
            )
        }

        // On visionOS 27.2 the last-used record can update before
        // KeyboardsCurrentAndNext when a native input-mode switch is made.
        // It is not a substitute for the current record. Disagreement
        // cannot establish which layout will receive the next key.
        if let lastUsed = dictionary["KeyboardLastUsed"] as? String,
           !lastUsed.isEmpty, lastUsed != current {
            throw RoamerError.message(
                "Simulator keyboard mode records disagree (current: \(current); last used: \(lastUsed)). Wait for the input-mode change to settle or inspect the focused field before retrying."
            )
        }

        return SimulatorKeyboardInputMode(identifier: current)
    }
}
