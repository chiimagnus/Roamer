import Darwin
import Foundation
import Synchronization

/// One cooperative cancellation source for a finite input operation.
/// Never terminate between a down event and its corresponding release.
package final class InputInterruption: Sendable {
    private let cancelled = Mutex(false)
    private let wake = DispatchSemaphore(value: 0)

    private let externalCheck: (@Sendable () throws -> Void)?

    package init(externalCheck: (@Sendable () throws -> Void)? = nil) {
        self.externalCheck = externalCheck
    }

    /// CLI input commands are finite and execute serially in a single process.
    /// Catch ordinary termination signals until the owned input is released.
    package static func withSignalHandling<T>(
        _ operation: (InputInterruption) throws -> T
    ) throws -> T {
        let interruption = InputInterruption()
        let queue = DispatchQueue(label: "roamer.input.interruption")
        let registration = DispatchGroup()
        let cancellation = DispatchGroup()
        let signals = [SIGINT, SIGTERM]
        let previous = signals.map { signal($0, SIG_IGN) }
        let sources = signals.map { number -> any DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            registration.enter()
            cancellation.enter()
            source.setRegistrationHandler { registration.leave() }
            source.setEventHandler { interruption.request() }
            source.setCancelHandler { cancellation.leave() }
            source.resume()
            return source
        }
        registration.wait()
        defer {
            sources.forEach { $0.cancel() }
            cancellation.wait()
            for (number, handler) in zip(signals, previous) {
                signal(number, handler)
            }
        }
        try interruption.check()
        let result = try operation(interruption)
        try interruption.check()
        return result
    }

    package func request() {
        let first = cancelled.withLock { value in
            let first = !value
            value = true
            return first
        }
        if first { wake.signal() }
    }

    package func check() throws {
        if cancelled.withLock({ $0 }) {
            throw RoamerError.message("Simulator input interrupted")
        }
        try externalCheck?()
    }

    func pause(seconds: Double) throws {
        try check()
        let deadline = DispatchTime.now() + seconds
        if externalCheck == nil {
            _ = wake.wait(timeout: deadline)
        } else {
            while DispatchTime.now() < deadline {
                _ = wake.wait(timeout: min(deadline, .now() + .milliseconds(100)))
                try check()
            }
        }
        try check()
    }
}
