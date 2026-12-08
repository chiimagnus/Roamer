import Foundation

package final class SimulatorControlIndicator {
    private let remote: VirtualHeadsetRemoteMessaging

    package init(device: SimulatorDevice, visible: Bool = true) throws {
        let runtime = try PrivateRuntime()
        let nativeDevice = try runtime.resolveDevice(device)
        remote = try runtime.makeVirtualHeadsetRemoteService(device: nativeDevice)
        remote.setCursorVisible(visible)
    }

    init(remote: VirtualHeadsetRemoteMessaging, visible: Bool = true) {
        self.remote = remote
        remote.setCursorVisible(visible)
    }

    package func setVisible(_ visible: Bool) {
        remote.setCursorVisible(visible)
    }
}
