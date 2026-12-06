import Foundation
import IOSurface
import CoreVideo
import ObjectiveC.runtime

@objc private protocol FramebufferRenderableMessaging {
    @objc var framebufferSurface: AnyObject? { get }
}
@objc private protocol FramebufferScreenMessaging {
    @objc var screenProperties: AnyObject? { get }
}
@objc private protocol FramebufferStateMessaging {
    @objc var displayClass: UInt16 { get }
}
@objc private protocol FramebufferPropertiesMessaging {
    @objc var screenID: UInt32 { get }
    @objc var currentMode: AnyObject? { get }
    @objc var uniqueId: NSUUID? { get }
}
@objc private protocol FramebufferModeMessaging {
    @objc var refreshRate: UInt32 { get }
}

/// Read-only access to the one integrated AVP framebuffer. Never subscribes to
/// or changes Device Hub's display configuration.
final class SimulatorFramebufferRuntime {
    struct Format: Codable, Equatable, Sendable {
        let width: Int
        let height: Int
        let refreshRate: Double
        let colorPrimaries: String
        let transferFunction: String
    }

    private let device: SimulatorDevice
    private let boot: String
    private let runtime: PrivateRuntime
    private let renderable: FramebufferRenderableMessaging
    private let screen: FramebufferScreenMessaging
    private let screenID: UInt32
    private let screenUUID: NSUUID
    let surface: IOSurfaceRef
    let format: Format

    init(device: SimulatorDevice) throws {
        self.device = device
        boot = try SimulatorService().bootIdentifier(for: device)
        runtime = try PrivateRuntime()
        let native = try runtime.resolveDevice(udid: device.udid)
        let io = try PrivateRuntime.objectResult(native, selector: "io", owner: "SimDevice")
        let ports = try PrivateRuntime.objectResult(io, selector: "ioPorts", owner: "SimDeviceIOClient")
        guard let ports = ports as? NSArray else {
            throw RoamerError.message("Simulator ioPorts 格式无效")
        }
        let stateProtocol = try PrivateRuntime.requireProtocol("SimDisplayDescriptorState", methods: [
            ("displayClass", "S16@0:8"),
        ])
        var matches: [AnyObject] = []
        for case let port as AnyObject in ports {
            let identifier = try PrivateRuntime.objectResult(port, selector: "portIdentifier", owner: "IO port")
            guard (identifier as? String) == "com.apple.framebuffer.display" else { continue }
            let descriptor = try PrivateRuntime.objectResult(port, selector: "descriptor", owner: "framebuffer port")
            let state = try PrivateRuntime.objectResult(descriptor, selector: "state", owner: "framebuffer descriptor")
            try PrivateRuntime.requireConformance(state, to: stateProtocol, name: "SimDisplayDescriptorState")
            if unsafeBitCast(state, to: FramebufferStateMessaging.self).displayClass == 0 {
                matches.append(descriptor)
            }
        }
        guard matches.count == 1, let descriptor = matches.first else {
            throw RoamerError.message("需要唯一 AVP 主 framebuffer，实际为 \(matches.count)")
        }
        let surfaceProtocol = try PrivateRuntime.requireProtocol("SimDisplayIOSurfaceRenderable", methods: [
            ("framebufferSurface", "@16@0:8"),
        ])
        let screenProtocol = try PrivateRuntime.requireProtocol("SimScreen", methods: [
            ("screenProperties", "@16@0:8"),
        ])
        try PrivateRuntime.requireConformance(descriptor, to: surfaceProtocol, name: "SimDisplayIOSurfaceRenderable")
        try PrivateRuntime.requireConformance(descriptor, to: screenProtocol, name: "SimScreen")
        renderable = unsafeBitCast(descriptor, to: FramebufferRenderableMessaging.self)
        screen = unsafeBitCast(descriptor, to: FramebufferScreenMessaging.self)
        let properties = try Self.properties(of: screen)
        guard let uuid = properties.uniqueId else {
            throw RoamerError.message("Simulator 主显示屏缺少 UUID")
        }
        screenUUID = uuid
        screenID = properties.screenID
        surface = try Self.surface(of: renderable)
        format = try Self.format(of: surface, properties: properties)
        try verifyIdentity()
    }

    private static func properties(of screen: FramebufferScreenMessaging) throws -> FramebufferPropertiesMessaging {
        let proto = try PrivateRuntime.requireProtocol("SimScreenProperties", methods: [
            ("screenID", "I16@0:8"), ("uniqueId", "@16@0:8"),
            ("currentMode", "@16@0:8"),
        ])
        guard let object = screen.screenProperties else {
            throw RoamerError.message("Simulator 显示屏属性已失效")
        }
        try PrivateRuntime.requireConformance(object, to: proto, name: "SimScreenProperties")
        return unsafeBitCast(object, to: FramebufferPropertiesMessaging.self)
    }

    private static func surface(of renderable: FramebufferRenderableMessaging) throws -> IOSurfaceRef {
        guard let object = renderable.framebufferSurface,
              CFGetTypeID(object) == IOSurfaceGetTypeID() else {
            throw RoamerError.message("Simulator framebuffer 未返回 IOSurface")
        }
        return unsafeDowncast(object, to: IOSurfaceRef.self)
    }

    private static func format(
        of surface: IOSurfaceRef, properties: FramebufferPropertiesMessaging
    ) throws -> Format {
        let proto = try PrivateRuntime.requireProtocol("SimScreenMode", methods: [
            ("refreshRate", "I16@0:8"),
        ])
        guard let object = properties.currentMode else {
            throw RoamerError.message("Simulator framebuffer 缺少显示模式")
        }
        try PrivateRuntime.requireConformance(object, to: proto, name: "SimScreenMode")
        let rate = Double(unsafeBitCast(object, to: FramebufferModeMessaging.self).refreshRate) / 100
        // The verified AVP framebuffer is 8-bit BGRA SDR. Do not label unknown
        // or HDR pixels as SDR, or invent a missing color space.
        guard IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              let primaries = IOSurfaceCopyValue(surface, "IOSurfaceColorPrimaries" as CFString) as? String,
              let transfer = IOSurfaceCopyValue(surface, "IOSurfaceTransferFunction" as CFString) as? String,
              [kCVImageBufferColorPrimaries_P3_D65 as String, kCVImageBufferColorPrimaries_ITU_R_709_2 as String].contains(primaries),
              [kCVImageBufferTransferFunction_sRGB as String, kCVImageBufferTransferFunction_ITU_R_709_2 as String].contains(transfer),
              (1...120).contains(rate) else {
            throw RoamerError.message("Simulator framebuffer 像素、色彩或刷新率不符合已验证的 SDR 格式")
        }
        return Format(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
                      refreshRate: rate, colorPrimaries: primaries, transferFunction: transfer)
    }

    /// A replaced surface/boot is a different source, not a reason to keep
    /// encoding a stale framebuffer. The periodic check is off the frame path.
    func verifyIdentity() throws {
        guard try SimulatorService().bootIdentifier(for: device) == boot else {
            throw RoamerError.message("Simulator 在录制期间重新启动")
        }
        let properties = try Self.properties(of: screen)
        let current = try Self.surface(of: renderable)
        guard properties.screenID == screenID, properties.uniqueId == screenUUID,
              IOSurfaceGetID(current) == IOSurfaceGetID(surface),
              try Self.format(of: current, properties: properties) == format else {
            throw RoamerError.message("Simulator 录制期间 framebuffer 已改变")
        }
    }
}
