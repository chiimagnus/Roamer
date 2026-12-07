import CoreAudio
import CoreVideo
import Foundation
import IOSurface
import VideoToolbox

/// The encoder must never retain a view of a framebuffer which the simulator
/// can rewrite. Transfer into a small, bounded pool of independently owned
/// surfaces, at the *output* dimensions, before handing them to AVFoundation.
final class SimulatorFramebufferSnapshot {
    struct Frame {
        let pixels: CVPixelBuffer
        let hostTime: UInt64
        let seed: UInt32
    }

    let width: Int
    let height: Int
    let framesPerSecond: Int
    let sourceRefreshRate: Double
    let averageBitRate: Int
    let colorPrimaries: String
    let transferFunction: String

    private let surface: IOSurfaceRef
    private let input: CVPixelBuffer
    private let pool: CVPixelBufferPool
    private let transfer: VTPixelTransferSession
    private(set) var concurrentWrites = 0
    private(set) var poolExhaustions = 0
    private var lastSeed: UInt32?
    private var lastPixels: CVPixelBuffer?

    init(
        surface: IOSurfaceRef, format: SimulatorFramebufferRuntime.Format,
        options: SimulatorRecordingOptions
    ) throws {
        self.surface = surface
        let widthLimit = options.maximumWidth ?? format.width
        let heightLimit = options.maximumHeight ?? format.height
        guard format.width >= 2, format.height >= 2,
              format.width == IOSurfaceGetWidth(surface), format.height == IOSurfaceGetHeight(surface),
              format.refreshRate.isFinite, (1...120).contains(format.refreshRate) else {
            throw RoamerError.message("framebuffer 格式无效")
        }
        let scale = min(1, Double(widthLimit) / Double(format.width),
                        Double(heightLimit) / Double(format.height))
        width = Int(Double(format.width) * scale / 2) * 2
        height = Int(Double(format.height) * scale / 2) * 2
        guard width >= 2, height >= 2 else {
            throw RoamerError.message("保持比例后的录制尺寸不足两个像素")
        }
        sourceRefreshRate = format.refreshRate
        let nativeRate = Int(format.refreshRate.rounded())
        if let requested = options.framesPerSecond, requested > nativeRate {
            throw RoamerError.message("请求帧率 \(requested) FPS 超过 Simulator 原生刷新率 \(nativeRate) Hz")
        }
        framesPerSecond = options.framesPerSecond ?? nativeRate
        // Native means original pixel dimensions/cadence, not lossless video.
        // Use the same target bits per pixel per frame as the compact default.
        averageBitRate = options.averageBitRate ?? Int(min(
            100_000_000,
            max(4_000_000, 4_000_000 * Double(width) * Double(height)
                * Double(framesPerSecond) / (1920 * 1080 * 30))
        ))
        colorPrimaries = format.colorPrimaries
        transferFunction = format.transferFunction

        var wrappedSource: Unmanaged<CVPixelBuffer>?
        try Self.check(
            CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, surface, nil, &wrappedSource),
            "包装 Simulator IOSurface"
        )
        guard let source = wrappedSource?.takeRetainedValue() else { throw RoamerError.message("未生成 framebuffer pixel buffer") }
        input = source
        CVBufferSetAttachment(source, kCVImageBufferColorPrimariesKey, format.colorPrimaries as CFString, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferTransferFunctionKey, format.transferFunction as CFString, .shouldPropagate)

        var targetPool: CVPixelBufferPool?
        try Self.check(CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ] as CFDictionary, &targetPool), "创建录制像素池")
        guard let targetPool else { throw RoamerError.message("未生成录制像素池") }
        pool = targetPool

        var session: VTPixelTransferSession?
        try Self.check(VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &session),
                       "创建原生像素转换")
        guard let session else { throw RoamerError.message("未生成像素转换会话") }
        transfer = session
        for (key, value) in [
            (kVTPixelTransferPropertyKey_DestinationColorPrimaries, format.colorPrimaries as CFString),
            (kVTPixelTransferPropertyKey_DestinationTransferFunction, format.transferFunction as CFString),
            (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kVTPixelTransferPropertyKey_ScalingMode, kVTScalingMode_Normal),
        ] {
            try Self.check(VTSessionSetProperty(session, key: key, value: value), "设置像素转换属性")
        }
    }

    deinit { VTPixelTransferSessionInvalidate(transfer) }

    /// Returns nil on a concurrent surface write or bounded pool exhaustion.
    /// Re-observing an unchanged seed can reuse the last immutable snapshot.
    func capture() throws -> Frame? {
        var seed: UInt32 = 0
        try Self.check(IOSurfaceLock(surface, .readOnly, &seed), "锁定 framebuffer 读访问")
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let hostTime = AudioGetCurrentHostTime()
        if seed == lastSeed, let lastPixels {
            return Frame(pixels: lastPixels, hostTime: hostTime, seed: seed)
        }
        var destination: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool,
            [kCVPixelBufferPoolAllocationThresholdKey: 8] as CFDictionary, &destination
        )
        if status == kCVReturnWouldExceedAllocationThreshold {
            poolExhaustions += 1
            return nil
        }
        try Self.check(status, "分配录制像素")
        guard let destination else { throw RoamerError.message("未生成录制像素") }
        try Self.check(VTPixelTransferSessionTransferImage(transfer, from: input, to: destination),
                       "缩放与转换 framebuffer")
        guard IOSurfaceGetSeed(surface) == seed else {
            concurrentWrites += 1
            return nil
        }
        let pixels = destination
        lastSeed = seed
        lastPixels = pixels
        return Frame(pixels: pixels, hostTime: hostTime, seed: seed)
    }

    // The displayed frame may remain valid across a delayed first audio callback.
    // Compare the actual surface generation; elapsed time alone cannot prove a change.
    func isUnchanged(_ frame: Frame) throws -> Bool {
        var seed: UInt32 = 0
        try Self.check(IOSurfaceLock(surface, .readOnly, &seed), "校验首帧 framebuffer")
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        return seed == frame.seed
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：\(status)")
        }
    }
}
