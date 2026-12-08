import Foundation
import ObjectiveC.runtime

@objc private protocol SimulatorAudioHostRoutableMessaging {
    @objc var availableHostDevices: NSArray { get }
    @objc var guestInputHostDeviceUID: NSString? { get }
    @objc var guestOutputHostDeviceUID: NSString? { get }
    @objc var effectiveDefaultInputDeviceUID: NSString? { get }
    @objc var effectiveDefaultOutputDeviceUID: NSString? { get }
}

@objc private protocol SimulatorAudioHostDeviceMessaging {
    @objc var uniqueIdentifier: NSString? { get }
    @objc var name: NSString? { get }
    @objc var displayName: NSString? { get }
    @objc var inputChannels: Int64 { get }
    @objc var outputChannels: Int64 { get }
}

enum SimulatorAudioRouteRuntime {
    struct HostDevice: Equatable {
        let uid: String
        let name: String
        let displayName: String
        let inputChannels: Int
        let outputChannels: Int
    }

    struct Snapshot: Equatable {
        let inputSelectionUID: String
        let outputSelectionUID: String
        let effectiveInputUID: String
        let effectiveOutputUID: String
        let availableHostDevices: [HostDevice]
    }

    private static let routeProtocolName = "SimAudioHostRoutable"
    private static let hostDeviceProtocolName = "SimAudioHostDevice"
    private static let hostRoutePortIdentifier = "com.apple.CoreSimulator.Audio.HostRoute"

    static func read(device: SimulatorDevice) throws -> Snapshot {
        let runtime = try PrivateRuntime()
        let nativeDevice = try runtime.resolveDevice(device)
        let io = try PrivateRuntime.objectResult(nativeDevice, selector: "io", owner: "SimDevice")
        let portsValue = try PrivateRuntime.objectResult(io, selector: "ioPorts", owner: "SimDeviceIOClient")
        guard let ports = portsValue as? NSArray else {
            throw RoamerError.message("Simulator audio HostRoute 的 ioPorts 格式无效")
        }

        var matches: [AnyObject] = []
        for case let port as AnyObject in ports {
            let identifier = try optionalStringResult(
                port,
                selector: "portIdentifier",
                owner: "SimDeviceIO port"
            )
            if identifier == hostRoutePortIdentifier {
                matches.append(port)
            }
        }
        guard matches.count == 1, let port = matches.first else {
            throw RoamerError.message(
                "需要唯一的 Simulator audio HostRoute port，实际为 \(matches.count)"
            )
        }

        let descriptor = try PrivateRuntime.objectResult(port, selector: "descriptor", owner: "HostRoute port")
        let routeProtocol = try PrivateRuntime.requireProtocol(
            routeProtocolName,
            methods: [
                ("availableHostDevices", "@16@0:8"),
                ("guestInputHostDeviceUID", "@16@0:8"),
                ("guestOutputHostDeviceUID", "@16@0:8"),
                ("effectiveDefaultInputDeviceUID", "@16@0:8"),
                ("effectiveDefaultOutputDeviceUID", "@16@0:8"),
            ]
        )
        try PrivateRuntime.requireConformance(descriptor, to: routeProtocol, name: routeProtocolName)
        let route = unsafeBitCast(descriptor, to: SimulatorAudioHostRoutableMessaging.self)

        let inputSelectionUID = try requiredString(
            route.guestInputHostDeviceUID,
            name: "guestInputHostDeviceUID"
        )
        let outputSelectionUID = try requiredString(
            route.guestOutputHostDeviceUID,
            name: "guestOutputHostDeviceUID"
        )
        let effectiveInputUID = try requiredString(
            route.effectiveDefaultInputDeviceUID,
            name: "effectiveDefaultInputDeviceUID"
        )
        let effectiveOutputUID = try requiredString(
            route.effectiveDefaultOutputDeviceUID,
            name: "effectiveDefaultOutputDeviceUID"
        )

        let hostProtocol = try PrivateRuntime.requireProtocol(
            hostDeviceProtocolName,
            methods: [
                ("uniqueIdentifier", "@16@0:8"),
                ("name", "@16@0:8"),
                ("displayName", "@16@0:8"),
                ("inputChannels", "q16@0:8"),
                ("outputChannels", "q16@0:8"),
            ]
        )
        let hosts = try route.availableHostDevices.map { value -> HostDevice in
            let hostObject = value as AnyObject
            try PrivateRuntime.requireConformance(hostObject, to: hostProtocol, name: hostDeviceProtocolName)
            let host = unsafeBitCast(hostObject, to: SimulatorAudioHostDeviceMessaging.self)
            let inputChannels = host.inputChannels
            let outputChannels = host.outputChannels
            guard inputChannels >= 0, outputChannels >= 0,
                  inputChannels <= Int64(Int.max), outputChannels <= Int64(Int.max) else {
                throw RoamerError.message("Simulator host audio device 返回无效 channel count")
            }
            return HostDevice(
                uid: try requiredString(host.uniqueIdentifier, name: "host device uniqueIdentifier"),
                name: try requiredString(host.name, name: "host device name"),
                displayName: try requiredString(host.displayName, name: "host device displayName"),
                inputChannels: Int(inputChannels),
                outputChannels: Int(outputChannels)
            )
        }

        return Snapshot(
            inputSelectionUID: inputSelectionUID,
            outputSelectionUID: outputSelectionUID,
            effectiveInputUID: effectiveInputUID,
            effectiveOutputUID: effectiveOutputUID,
            availableHostDevices: hosts.sorted { $0.uid < $1.uid }
        )
    }

    private static func optionalStringResult(
        _ object: AnyObject,
        selector name: String,
        owner: String
    ) throws -> String? {
        let value = try PrivateRuntime.objectResult(object, selector: name, owner: owner)
        guard let string = value as? NSString else {
            throw RoamerError.message("\(owner).\(name) 返回的不是字符串")
        }
        return string as String
    }

    private static func requiredString(_ value: NSString?, name: String) throws -> String {
        guard let value, !value.isEqual(to: "") else {
            throw RoamerError.message("Simulator audio \(name) 为空")
        }
        return value as String
    }


}
