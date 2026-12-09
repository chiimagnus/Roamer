# Keyboard input

Owns `key` and `type`. The `key` command sends verified HID usages and
chords. The `type` command maps a limited character set to keystrokes after
confirming that the visionOS input mode is supported. The
[Swift test API](automation.md#spatial-input-and-scene-inspection) uses the same input path.

## Invariants

- Both commands use Simulator HID, not macOS keyboard events.
- Keystrokes go to the current Simulator input focus. AX readiness or an
  App's first-responder state does not prove that it receives Simulator keys.
- Modifiers require complete down/up pairs. Release them on failure.
- `type` supports the verified visionOS English (US) input mode only.
  Roamer does not switch input modes automatically.
- Do not fall back to paste, clipboard injection, or the host IME.
- Xcode 27 AVP Simulator does not currently support the Command modifier
  through Roamer. Do not add support based only on the HID table.

## Mechanism and recovery

`KeyboardChord` parses chords. `KeyboardTextPlan` limits characters to
representable input. `SimulatorHIDController` sends keys and modifiers
inside the Simulator. Before sending text, check the actual input mode
without changing the user's keyboard settings.

On a freshly booted visionOS 27.2 device, the keyboard preference
`KeyboardsCurrentAndNext` may be absent until the focused field receives a
real key event. Do not substitute the preferred system language, installed
keyboard list, or last-used keyboard for the current mode. If
`KeyboardLastUsed` and the current record disagree, refuse text input:
the mode switch can update the records at different times.

Focus an intended text field and send a deliberate `key` event if the
keyboard has not initialized. Inspect its effect. The explicit
`key control+space` chord switched Pinyin to English (US) in the isolated
visionOS 27.2 acceptance test. Other configurations may cycle differently.
Wait for the mode records to agree, then retry `type` and independently
read back the text. Roamer never switches modes as an implicit part of
typing.

On interruption or failure, release modifiers and keys already held.
CLI `ok` does not prove the foreground App received text; use an independent
keyboard oracle.

## When changing behavior

Verify USB HID usages and modifiers before adding keys or characters,
then update parser and planning tests. An encodable character does not
prove the Simulator produces the intended text.

Input-mode checks reject unverified `type` operations; they do not change
the user's settings.

## Verification

Use the Fixture's **Key events** and **Raw key codes** pages to verify down/up,
`modifierFlags`, and final text. Include a fresh device before and after
the first intentional key event, a native mode change, contradictory
mode records, and successful text entry after the mode stabilizes.

See [Testing and acceptance](../testing.md).
