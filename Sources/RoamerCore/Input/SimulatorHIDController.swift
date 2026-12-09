import Darwin
import Foundation

private final class SendErrorBox: @unchecked Sendable {
    var error: Error?
}

package final class SimulatorHIDController {
    private let client: SimulatorHIDClientMessaging
    private let messages: IndigoMessages
    private let headPose: HeadPose
    private let showIndicator: () throws -> Void
    private let interruption: InputInterruption

    package init(
        device: SimulatorDevice,
        headPose: HeadPose = .identity,
        interruption: InputInterruption = InputInterruption(),
        showNativeIndicator: Bool = true
    ) throws {
        self.interruption = interruption
        let runtime = try PrivateRuntime()
        let nativeDevice = try runtime.resolveDevice(device)
        client = try runtime.makeSimulatorHIDClient(device: nativeDevice)
        messages = IndigoMessages(runtime: runtime)
        self.headPose = headPose
        showIndicator = {
            guard showNativeIndicator else { return }
            _ = SimulatorControlIndicator(remote: try runtime.makeVirtualHeadsetRemoteService(device: nativeDevice))
        }
    }

    init(
        client: SimulatorHIDClientMessaging,
        messages: IndigoMessages,
        headPose: HeadPose = .identity,
        interruption: InputInterruption = InputInterruption(),
        showIndicator: @escaping () throws -> Void = {}
    ) {
        self.client = client
        self.messages = messages
        self.showIndicator = showIndicator
        self.interruption = interruption
        self.headPose = headPose
    }

    package func home() throws {
        try interruption.check()
        do {
            try send(messages.homeButton(eventType: 1))
            try interruption.pause(seconds: 0.06)
            try send(messages.homeButton(eventType: 2))
        } catch {
            throw inputFailure(error, releasing: [
                { try self.send(self.messages.homeButton(eventType: 2)) }
            ])
        }
        try interruption.check()
    }

    func setHeadPose(_ pose: HeadPose, showNativeIndicator: Bool) throws {
        try interruption.check()
        if showNativeIndicator { try showIndicator() }
        try send(messages.pose(pose))
    }

    package func keyChord(_ usageCodes: [UInt32]) throws {
        guard !usageCodes.isEmpty else {
            throw RoamerError.message("key chord 不能为空")
        }

        var pressed: [UInt32] = []
        do {
            for usageCode in usageCodes {
                try interruption.check()
                pressed.append(usageCode)
                try send(messages.keyboard(usageCode: usageCode, isDown: true))
                try interruption.pause(seconds: 0.015)
            }
            while let usageCode = pressed.last {
                try send(messages.keyboard(usageCode: usageCode, isDown: false))
                pressed.removeLast()
                try interruption.pause(seconds: 0.015)
            }
        } catch {
            throw inputFailure(error, releasing: pressed.reversed().map { usageCode in
                { try self.send(self.messages.keyboard(usageCode: usageCode, isDown: false)) }
            })
        }
    }

    package func typeText(_ plan: KeyboardTextPlan) throws {
        for (index, stroke) in plan.strokes.enumerated() {
            try keyChord(stroke.usageCodes)
            if index + 1 < plan.strokes.count {
                try interruption.pause(seconds: 0.02)
            }
        }
    }

    package func gaze(
        x: Double,
        y: Double,
        geometry: DisplayGeometry
    ) throws {
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        try prepareSpatialInput()
        try send(
            messages.collection(
                headPose: headPose,
                gazeAngles: angles,
                pinchingRight: false
            )
        )
        try interruption.check()
    }

    package func click(
        x: Double,
        y: Double,
        hand: HandSide = .right,
        geometry: DisplayGeometry
    ) throws {
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        try prepareSpatialInput()
        try pinch(at: angles, holdMilliseconds: 80, hand: hand)
    }

    package func longPress(
        x: Double,
        y: Double,
        durationMilliseconds: Double,
        hand: HandSide = .right,
        geometry: DisplayGeometry
    ) throws {
        try HandTrajectory.validateDuration(durationMilliseconds, gesture: "long-press")
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        try prepareSpatialInput()
        try pinch(at: angles, holdMilliseconds: durationMilliseconds, hand: hand)
    }

    package func doubleClick(
        x: Double,
        y: Double,
        hand: HandSide = .right,
        geometry: DisplayGeometry
    ) throws {
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        try prepareSpatialInput()
        try pinch(at: angles, holdMilliseconds: 80, hand: hand)
        try interruption.pause(seconds: 0.16)
        try pinch(at: angles, holdMilliseconds: 80, hand: hand)
    }

    package func magnify(
        x: Double,
        y: Double,
        scale: Double,
        durationMilliseconds: Double,
        geometry: DisplayGeometry
    ) throws {
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        let samples = try HandTrajectory.magnifySamples(
            scale: scale,
            durationMilliseconds: durationMilliseconds
        )
        try prepareSpatialInput()
        try twoHandGesture(
            gazeAngles: angles,
            samples: samples,
            durationMilliseconds: durationMilliseconds
        )
    }

    package func rotate(
        x: Double,
        y: Double,
        degrees: Double,
        durationMilliseconds: Double,
        geometry: DisplayGeometry
    ) throws {
        let angles = try ScreenProjection.angles(x: x, y: y, geometry: geometry)
        let samples = try HandTrajectory.rotateSamples(
            degrees: degrees,
            durationMilliseconds: durationMilliseconds
        )
        try prepareSpatialInput()
        try twoHandGesture(
            gazeAngles: angles,
            samples: samples,
            durationMilliseconds: durationMilliseconds
        )
    }

    package func drag(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        durationMilliseconds: Double,
        hand: HandSide = .right,
        geometry: DisplayGeometry
    ) throws {
        let start = try ScreenProjection.angles(
            x: fromX,
            y: fromY,
            geometry: geometry
        )
        let end = try ScreenProjection.angles(
            x: toX,
            y: toY,
            geometry: geometry
        )
        let poses = try HandTrajectory.samples(
            from: start,
            to: end,
            durationMilliseconds: durationMilliseconds
        )
        let firstPose = poses[0]
        let lastPose = poses[poses.count - 1]

        try prepareSpatialInput()
        try send(
            collection(
                gazeAngles: start,
                hand: hand,
                pinching: false,
                handPose: firstPose
            )
        )
        try interruption.pause(seconds: 0.05)

        var releasePose = firstPose
        try interruption.check()
        do {
            try send(
                collection(
                    gazeAngles: start,
                    hand: hand,
                    pinching: true,
                    handPose: firstPose
                )
            )
            try interruption.pause(seconds: 0.08)

            let delay = durationMilliseconds / (1000 * Double(poses.count - 1))
            for pose in poses.dropFirst() {
                releasePose = pose
                try send(
                    collection(
                        gazeAngles: start,
                        hand: hand,
                        pinching: true,
                        handPose: pose
                    )
                )
                try interruption.pause(seconds: delay)
            }

            try send(
                collection(
                    gazeAngles: start,
                    hand: hand,
                    pinching: false,
                    handPose: lastPose
                )
            )
        } catch {
            throw inputFailure(error, releasing: [{
                try self.send(self.collection(
                    gazeAngles: start, hand: hand, pinching: false, handPose: releasePose
                ))
            }])
        }
        try interruption.check()
    }

    private func pinch(
        at angles: GazeAngles,
        holdMilliseconds: Double,
        hand: HandSide
    ) throws {
        try send(
            collection(
                gazeAngles: angles,
                hand: hand,
                pinching: false
            )
        )
        try interruption.pause(seconds: 0.05)

        try interruption.check()
        do {
            try send(
                collection(
                    gazeAngles: angles,
                    hand: hand,
                    pinching: true
                )
            )
            try interruption.pause(seconds: holdMilliseconds / 1000)
            try send(
                collection(
                    gazeAngles: angles,
                    hand: hand,
                    pinching: false
                )
            )
        } catch {
            throw inputFailure(error, releasing: [{
                try self.send(self.collection(gazeAngles: angles, hand: hand, pinching: false))
            }])
        }
        try interruption.check()
    }

    private func twoHandGesture(
        gazeAngles: GazeAngles,
        samples: [HandPosePair],
        durationMilliseconds: Double
    ) throws {
        let first = samples[0]
        let last = samples[samples.count - 1]

        try send(
            messages.collection(
                headPose: headPose,
                gazeAngles: gazeAngles,
                leftHandPose: first.left,
                rightHandPose: first.right
            )
        )
        try interruption.pause(seconds: 0.05)

        var releasePose = first
        try interruption.check()
        do {
            try send(
                messages.collection(
                    headPose: headPose,
                    gazeAngles: gazeAngles,
                    pinchingLeft: true,
                    leftHandPose: first.left,
                    pinchingRight: true,
                    rightHandPose: first.right
                )
            )
            try interruption.pause(seconds: 0.08)

            let delay = durationMilliseconds / (1000 * Double(samples.count - 1))
            for sample in samples.dropFirst() {
                releasePose = sample
                try send(
                    messages.collection(
                        headPose: headPose,
                        gazeAngles: gazeAngles,
                        pinchingLeft: true,
                        leftHandPose: sample.left,
                        pinchingRight: true,
                        rightHandPose: sample.right
                    )
                )
                try interruption.pause(seconds: delay)
            }

            try send(
                messages.collection(
                    headPose: headPose,
                    gazeAngles: gazeAngles,
                    leftHandPose: last.left,
                    rightHandPose: last.right
                )
            )
        } catch {
            throw inputFailure(error, releasing: [{
                try self.send(self.messages.collection(
                    headPose: self.headPose,
                    gazeAngles: gazeAngles, leftHandPose: releasePose.left, rightHandPose: releasePose.right
                ))
            }])
        }
        try interruption.check()
    }

    private func prepareSpatialInput() throws {
        try interruption.check()
        try showIndicator()
        try interruption.check()
    }

    private func inputFailure(_ operationError: Error, releasing actions: [() throws -> Void]) -> Error {
        var releaseErrors: [Error] = []
        for action in actions {
            do { try action() } catch { releaseErrors.append(error) }
        }
        guard !releaseErrors.isEmpty else { return operationError }
        let detail = releaseErrors.map { String(describing: $0) }.joined(separator: "; ")
        return RoamerError.message("\(operationError); input release failed: \(detail). Simulator input state is uncertain.")
    }

    private func collection(
        gazeAngles: GazeAngles,
        hand: HandSide,
        pinching: Bool,
        handPose: HandPose = .selection
    ) throws -> UnsafeMutableRawPointer {
        switch hand {
        case .left:
            return try messages.collection(
                headPose: headPose,
                gazeAngles: gazeAngles,
                pinchingLeft: pinching,
                leftHandPose: handPose
            )
        case .right:
            return try messages.collection(
                headPose: headPose,
                gazeAngles: gazeAngles,
                pinchingRight: pinching,
                rightHandPose: handPose
            )
        }
    }

    private func send(_ message: UnsafeMutableRawPointer) throws {
        let semaphore = DispatchSemaphore(value: 0)
        let box = SendErrorBox()
        let queue = DispatchQueue(label: "roamer.simulator-hid")

        client.send(
            withMessage: message,
            freeWhenDone: true,
            completionQueue: queue
        ) { error in
            box.error = error
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + 5) == .timedOut {
            throw RoamerError.message("Simulator HID 发送超时")
        }
        if let error = box.error {
            throw RoamerError.message("Simulator HID 发送失败：\(error)")
        }
    }
}
