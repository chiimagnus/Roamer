import Foundation

/// Recording settings are validated by the same host implementation as the CLI.
/// Nil values select the CLI defaults. Native capture uses the source size and refresh rate.
public struct RoamerRecordingOptions: Codable, Equatable, Sendable {
    public enum Codec: String, Codable, Sendable {
        case hevc, h264
    }

    public let native: Bool
    public let maximumWidth: Int?
    public let maximumHeight: Int?
    public let framesPerSecond: Int?
    public let averageBitRate: Int?
    public let codec: Codec
    public let keepRaw: Bool

    public init(native: Bool = false, maximumWidth: Int? = nil, maximumHeight: Int? = nil,
                framesPerSecond: Int? = nil, averageBitRate: Int? = nil,
                codec: Codec = .hevc, keepRaw: Bool = false) {
        self.native = native
        self.maximumWidth = maximumWidth
        self.maximumHeight = maximumHeight
        self.framesPerSecond = framesPerSecond
        self.averageBitRate = averageBitRate
        self.codec = codec
        self.keepRaw = keepRaw
    }
}

/// A completed, validated recording in the host's explicitly selected artifact root.
/// Attach this receipt to XCTest to associate the actual media and canonical manifest.
/// The movie remains on the host; the test does not copy it through the socket.
public struct RoamerRecordingReceipt: Codable, Equatable, Sendable {
    public let directoryName: String
    public let movieFile: String
    public let durationSeconds: Double
    public let manifestData: Data

    public var movieRelativePath: String { directoryName + "/" + movieFile }

    package init(directoryName: String, movieFile: String, durationSeconds: Double, manifestData: Data) {
        self.directoryName = directoryName
        self.movieFile = movieFile
        self.durationSeconds = durationSeconds
        self.manifestData = manifestData
    }
}
