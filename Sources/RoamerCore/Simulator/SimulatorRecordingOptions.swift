import Foundation

package struct SimulatorRecordingOptions: Codable, Equatable, Sendable {
    package enum Codec: String, Codable, Sendable {
        case hevc, h264
    }

    package let native: Bool
    package let maximumWidth: Int?
    package let maximumHeight: Int?
    package let framesPerSecond: Int?
    package let averageBitRate: Int?
    package let codec: Codec
    package let keepRaw: Bool

    package init(arguments: [String]) throws {
        var native = false
        var keepRaw = false
        var width: Int?
        var height: Int?
        var fps: Int?
        var bitrate: Int?
        var codec: Codec = .hevc
        var seen = Set<String>()
        var remaining = arguments[...]
        while let flag = remaining.popFirst() {
            guard seen.insert(flag).inserted else {
                throw RoamerError.message("重复录制参数：\(flag)")
            }
            switch flag {
            case "--native": native = true
            case "--keep-raw": keepRaw = true
            case "--size":
                guard let value = remaining.popFirst() else {
                    throw RoamerError.message("--size 缺少 WIDTHxHEIGHT")
                }
                let parts = value.split(separator: "x", omittingEmptySubsequences: false)
                guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else {
                    throw RoamerError.message("--size 需要 WIDTHxHEIGHT")
                }
                width = w
                height = h
            case "--fps":
                guard let value = remaining.popFirst(), let parsed = Int(value) else {
                    throw RoamerError.message("--fps 需要整数")
                }
                fps = parsed
            case "--bitrate":
                guard let value = remaining.popFirst(), let parsed = Int(value) else {
                    throw RoamerError.message("--bitrate 需要整数 bit/s")
                }
                bitrate = parsed
            case "--codec":
                guard let value = remaining.popFirst(), let parsed = Codec(rawValue: value) else {
                    throw RoamerError.message("--codec 需要 hevc 或 h264")
                }
                codec = parsed
            default:
                throw RoamerError.message("未知录制参数：\(flag)")
            }
        }
        try self.init(
            native: native, maximumWidth: width, maximumHeight: height,
            framesPerSecond: fps, averageBitRate: bitrate, codec: codec, keepRaw: keepRaw
        )
    }

    package init(
        native: Bool = false,
        maximumWidth: Int? = nil,
        maximumHeight: Int? = nil,
        framesPerSecond: Int? = nil,
        averageBitRate: Int? = nil,
        codec: Codec = .hevc,
        keepRaw: Bool = false
    ) throws {
        if native && (maximumWidth != nil || maximumHeight != nil
                      || framesPerSecond != nil || averageBitRate != nil) {
            throw RoamerError.message("--native 不与 --size、--fps 或 --bitrate 同时使用")
        }
        guard (maximumWidth == nil) == (maximumHeight == nil) else {
            throw RoamerError.message("--size 必须包含宽度与高度")
        }
        let width = maximumWidth ?? 1920
        let height = maximumHeight ?? 1080
        let fps = framesPerSecond ?? 30
        let bitrate = averageBitRate ?? 4_000_000
        guard (2...8192).contains(width), (2...8192).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            throw RoamerError.message("--size 需要 2–8192 范围内的偶数宽高")
        }
        guard (1...120).contains(fps) else {
            throw RoamerError.message("--fps 需要 1–120 的整数")
        }
        guard (1...100_000_000).contains(bitrate) else {
            throw RoamerError.message("--bitrate 需要 1–100000000 的整数 bit/s")
        }
        self.native = native
        self.maximumWidth = native ? nil : width
        self.maximumHeight = native ? nil : height
        self.framesPerSecond = native ? nil : fps
        self.averageBitRate = native ? nil : bitrate
        self.codec = codec
        self.keepRaw = keepRaw
    }
}
