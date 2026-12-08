import Darwin
import Foundation
import ObjectiveC.runtime
import simd

@objc protocol VirtualHeadsetRemoteMessaging {
    @objc(initWithDevice:)
    func initWithDevice(_ device: AnyObject) -> AnyObject

    @objc(changeImmersionLevel:isAbsolute:)
    func changeImmersionLevel(_ level: Float, isAbsolute: Bool)

    @objc(setCursorVisible:)
    func setCursorVisible(_ visible: Bool)
}

@objc protocol SimulatorHIDClientMessaging {
    @objc(initWithDevice:error:)
    func initWithDevice(
        _ device: Any,
        error: AutoreleasingUnsafeMutablePointer<AnyObject?>?
    ) -> AnyObject?

    @objc(sendWithMessage:freeWhenDone:completionQueue:completion:)
    func send(
        withMessage message: UnsafeMutableRawPointer,
        freeWhenDone: Bool,
        completionQueue: DispatchQueue,
        completion: @escaping @Sendable (Error?) -> Void
    )
}

final class PrivateRuntime {
    let developerDir: String
    let simulatorKitHandle: UnsafeMutableRawPointer
    private var xrosPluginHandle: UnsafeMutableRawPointer?

    init() throws {
        developerDir = try Self.resolveDeveloperDir()

        let coreSimulator = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
        let xcodeContents = URL(fileURLWithPath: developerDir)
            .deletingLastPathComponent()
            .path
        let simulatorKit = xcodeContents + "/SharedFrameworks/SimulatorKit.framework/SimulatorKit"

        _ = try Self.loadFramework(coreSimulator)
        simulatorKitHandle = try Self.loadFramework(simulatorKit)
    }

    func resolveDevice(_ target: SimulatorDevice) throws -> AnyObject {
        try target.verifyBoot()
        guard let contextClass = NSClassFromString("SimServiceContext") else {
            throw RoamerError.message("找不到 SimServiceContext")
        }

        let sharedContext = try Self.requireClassMethod(
            contextClass,
            "sharedServiceContextForDeveloperDir:error:"
        )
        guard
            let context = (contextClass as AnyObject)
                .perform(
                    sharedContext,
                    with: developerDir as NSString,
                    with: nil
                )?
                .takeUnretainedValue() as AnyObject?
        else {
            throw RoamerError.message("无法创建 SimServiceContext")
        }

        let contextClassInstance: AnyClass = try Self.runtimeClass(of: context)
        let setObject: AnyObject?
        if let path = target.deviceSetPath {
            let selector = try Self.requireInstanceMethod(contextClassInstance, "deviceSetWithPath:error:")
            guard let method = class_getInstanceMethod(contextClassInstance, selector),
                  let encoding = method_getTypeEncoding(method),
                  String(cString: encoding) == "@32@0:8@16^@24" else {
                throw RoamerError.message("Xcode private API deviceSetWithPath:error: ABI mismatch")
            }
            setObject = context.perform(selector, with: path as NSString, with: nil)?.takeUnretainedValue()
        } else {
            let selector = try Self.requireInstanceMethod(contextClassInstance, "defaultDeviceSetWithError:")
            setObject = context.perform(selector, with: nil)?.takeUnretainedValue()
        }
        guard let deviceSet = setObject else {
            throw RoamerError.message("Cannot open selected CoreSimulator device set")
        }

        let deviceSetClass: AnyClass = try Self.runtimeClass(of: deviceSet)
        let devicesByUDID = try Self.requireInstanceMethod(
            deviceSetClass,
            "devicesByUDID"
        )
        guard
            let devices = deviceSet
                .perform(devicesByUDID)?
                .takeUnretainedValue() as? NSDictionary
        else {
            throw RoamerError.message("无法读取 Simulator device 列表")
        }

        for (key, value) in devices {
            if String(describing: key).caseInsensitiveCompare(target.udid) == .orderedSame {
                let native = value as AnyObject
                let dataPath = try Self.objectResult(native, selector: "dataPath", owner: "SimDevice")
                guard let actual = dataPath as? String,
                      URL(fileURLWithPath: actual).resolvingSymlinksInPath().standardizedFileURL.path
                        == target.canonicalDataPath else {
                    throw RoamerError.message("Native Simulator data path does not match selected device; refusing input")
                }
                let nativeClass: AnyClass = try Self.runtimeClass(of: native)
                let selector = try Self.requireInstanceMethod(nativeClass, "state")
                guard let method = class_getInstanceMethod(nativeClass, selector),
                      let encoding = method_getTypeEncoding(method),
                      String(cString: encoding) == "Q16@0:8" else {
                    throw RoamerError.message("Xcode private API SimDevice.state ABI mismatch")
                }
                typealias Getter = @convention(c) (AnyObject, Selector) -> UInt64
                let getter = unsafeBitCast(method_getImplementation(method), to: Getter.self)
                // CoreSimulator SimDeviceStateBooted == 3.
                guard getter(native, selector) == 3 else {
                    throw RoamerError.message("Selected Simulator is no longer booted: \(target.udid)")
                }
                try target.verifyBoot()
                return native
            }
        }

        throw RoamerError.message("Cannot find selected Simulator: \(target.udid)")
    }

    func makeVirtualHeadsetRemoteService(
        device: AnyObject
    ) throws -> VirtualHeadsetRemoteMessaging {
        _ = try xrosPlugin()

        guard let serviceClass = NSClassFromString("SimVirtualHeadsetRemoteService") else {
            throw RoamerError.message("找不到 SimVirtualHeadsetRemoteService")
        }
        _ = try Self.requireInstanceMethod(serviceClass, "initWithDevice:")
        _ = try Self.requireInstanceMethod(
            serviceClass,
            "changeImmersionLevel:isAbsolute:"
        )
        let cursorSelector = try Self.requireInstanceMethod(serviceClass, "setCursorVisible:")
        guard let cursorMethod = class_getInstanceMethod(serviceClass, cursorSelector),
              let cursorEncoding = method_getTypeEncoding(cursorMethod),
              String(cString: cursorEncoding) == "v20@0:8B16" else {
            throw RoamerError.message("Xcode private API setCursorVisible: ABI 不匹配")
        }

        guard
            let allocated = (serviceClass as AnyObject)
                .perform(NSSelectorFromString("alloc"))?
                .takeUnretainedValue()
        else {
            throw RoamerError.message("无法分配 SimVirtualHeadsetRemoteService")
        }

        let service = unsafeBitCast(allocated, to: VirtualHeadsetRemoteMessaging.self)
            .initWithDevice(device)
        return unsafeBitCast(service, to: VirtualHeadsetRemoteMessaging.self)
    }

    /// This is the last pose published by the native XROS host controller, not
    /// a readback of the separate Paloma HID pose injected by Roamer.
    func nativeHeadPose(device: AnyObject) throws -> HeadPose {
        let remote = try makeVirtualHeadsetRemoteService(device: device)
        let remoteClass: AnyClass = try Self.runtimeClass(of: remote as AnyObject)
        let selector = try Self.requireInstanceMethod(remoteClass, "getPose:")
        guard let method = class_getInstanceMethod(remoteClass, selector),
              let encoding = method_getTypeEncoding(method),
              String(cString: encoding) == "B24@0:8^{?=[4]}16" else {
            throw RoamerError.message("Xcode private API getPose: ABI mismatch")
        }
        typealias Getter = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let get = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let missing = SIMD4<Float>(repeating: .nan)
        var transform = simd_float4x4(columns: (missing, missing, missing, missing))
        let success = withUnsafeMutablePointer(to: &transform) {
            get(remote as AnyObject, selector, UnsafeMutableRawPointer($0))
        }
        guard success else {
            throw RoamerError.message("XROS native head pose is unavailable")
        }
        return try HeadPose.fromNativeTransform(transform)
    }

    func makeSimulatorHIDClient(device: AnyObject) throws -> SimulatorHIDClientMessaging {
        guard let clientClass = NSClassFromString("SimulatorKit.SimDeviceLegacyHIDClient") else {
            throw RoamerError.message("找不到 SimDeviceLegacyHIDClient")
        }
        _ = try Self.requireInstanceMethod(clientClass, "initWithDevice:error:")
        _ = try Self.requireInstanceMethod(
            clientClass,
            "sendWithMessage:freeWhenDone:completionQueue:completion:"
        )

        guard
            let allocated = (clientClass as AnyObject)
                .perform(NSSelectorFromString("alloc"))?
                .takeUnretainedValue()
        else {
            throw RoamerError.message("无法分配 SimDeviceLegacyHIDClient")
        }

        var initError: AnyObject?
        guard
            let initialized = unsafeBitCast(allocated, to: SimulatorHIDClientMessaging.self)
                .initWithDevice(device, error: &initError)
        else {
            throw RoamerError.message("无法连接 Simulator HID：\(String(describing: initError))")
        }

        return unsafeBitCast(initialized, to: SimulatorHIDClientMessaging.self)
    }

    func symbol<T>(_ name: String, as type: T.Type) throws -> T {
        guard let raw = dlsym(simulatorKitHandle, name) else {
            throw RoamerError.message("找不到 HID symbol：\(name)")
        }
        return unsafeBitCast(raw, to: T.self)
    }

    func xrosSymbol(_ name: String) throws -> UnsafeMutableRawPointer {
        let handle = try xrosPlugin()
        guard let raw = dlsym(handle, name) else {
            throw RoamerError.message("找不到 XROS HID symbol：\(name)")
        }
        return raw
    }

    private func xrosPlugin() throws -> UnsafeMutableRawPointer {
        if let xrosPluginHandle {
            return xrosPluginHandle
        }

        let plugin = developerDir
            + "/Platforms/XROS.platform/Library/Developer/CoreSimulator/Profiles/UserInterface/"
            + "XROS.simdeviceui/Contents/MacOS/XROS"
        let handle = try Self.loadFramework(plugin)
        xrosPluginHandle = handle
        return handle
    }

    private static func resolveDeveloperDir() throws -> String {
        if let override = ProcessInfo.processInfo.environment["DEVELOPER_DIR"],
           !override.isEmpty {
            return override
        }

        let result = try ProcessRunner.run("/usr/bin/xcode-select", ["-p"])
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw RoamerError.message("xcode-select -p 没有返回 DeveloperDir")
        }
        return value
    }

    private static func requireClassMethod(
        _ runtimeClass: AnyClass,
        _ name: String
    ) throws -> Selector {
        let selector = NSSelectorFromString(name)
        guard class_getClassMethod(runtimeClass, selector) != nil else {
            throw RoamerError.message(
                "Xcode private API 缺少 class selector：\(NSStringFromClass(runtimeClass)).\(name)"
            )
        }
        return selector
    }

    static func requireInstanceMethod(
        _ runtimeClass: AnyClass,
        _ name: String
    ) throws -> Selector {
        let selector = NSSelectorFromString(name)
        guard class_getInstanceMethod(runtimeClass, selector) != nil else {
            throw RoamerError.message(
                "Xcode private API 缺少 instance selector：\(NSStringFromClass(runtimeClass)).\(name)"
            )
        }
        return selector
    }

    private static func runtimeClass(of object: AnyObject) throws -> AnyClass {
        guard let runtimeClass = object_getClass(object) else {
            throw RoamerError.message("无法读取 Xcode private API 对象类型")
        }
        return runtimeClass
    }

    private static func loadFramework(_ path: String) throws -> UnsafeMutableRawPointer {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL) else {
            let detail = dlerror().map { String(cString: $0) } ?? "未知错误"
            throw RoamerError.message("无法加载 \(path)：\(detail)")
        }
        return handle
    }
    static func objectResult(
        _ object: AnyObject,
        selector name: String,
        owner: String
    ) throws -> AnyObject {
        let selector = NSSelectorFromString(name)
        guard let nsObject = object as? NSObject,
              nsObject.responds(to: selector) else {
            throw RoamerError.message("\(owner) 缺少 selector：\(name)")
        }
        guard let value = object.perform(selector)?.takeUnretainedValue() as AnyObject? else {
            throw RoamerError.message("\(owner).\(name) 没有返回对象")
        }
        return value
    }

    static func requireProtocol(
        _ name: String,
        methods: [(String, String)]
    ) throws -> Protocol {
        guard let runtimeProtocol = NSProtocolFromString(name) else {
            throw RoamerError.message("Xcode private API 缺少 protocol：\(name)")
        }
        for (methodName, expectedEncoding) in methods {
            let selector = NSSelectorFromString(methodName)
            let description = protocol_getMethodDescription(
                runtimeProtocol,
                selector,
                true,
                true
            )
            guard description.name != nil,
                  let types = description.types,
                  String(cString: types) == expectedEncoding else {
                let actual = description.types.map { String(cString: $0) } ?? "missing"
                throw RoamerError.message(
                    "Xcode private protocol \(name).\(methodName) ABI 不匹配：\(actual)"
                )
            }
        }
        return runtimeProtocol
    }

    static func requireConformance(
        _ object: AnyObject,
        to runtimeProtocol: Protocol,
        name: String
    ) throws {
        guard let nsObject = object as? NSObject,
              nsObject.conforms(to: runtimeProtocol) else {
            throw RoamerError.message("Simulator remote object 不符合 \(name)")
        }
    }
}
