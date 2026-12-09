import Foundation

/// A capture's original host-side evidence, plus the two principal attachments.
/// The complete existing CLI manifest is the source of truth; the host retains
/// any additional files (e.g. native scene plists and geometry layouts).
public struct RoamerCapture: Sendable {
    public let directoryName: String
    public let manifestData: Data
    public let screenshotPNG: Data

    package init(directoryName: String, manifestData: Data, screenshotPNG: Data) {
        self.directoryName = directoryName
        self.manifestData = manifestData
        self.screenshotPNG = screenshotPNG
    }

    public func decodeManifest<T: Decodable>(_ type: T.Type) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: manifestData)
    }
}

/// Read-only projections of the canonical observation JSON. Attribute failures
/// remain distinguishable from successful empty values.
public struct RoamerAXAttribute<Value: Decodable & Sendable>: Decodable, Sendable {
    public let errorCode: Int
    public let value: Value?
}

public struct RoamerAXFrame: Decodable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct RoamerAXNode: Decodable, Sendable {
    public let id: String
    public let label: RoamerAXAttribute<String>
    public let value: RoamerAXAttribute<String>
    /// Native platform/window frame. Never use this as screenshot pixels.
    public let nativeFrame: RoamerAXAttribute<RoamerAXFrame>
    public let role: RoamerAXAttribute<Int>
    public let traits: RoamerAXAttribute<UInt64>
    public let children: RoamerAXAttribute<[String]>
    public let supportedActions: RoamerAXAttribute<[String]>
}

public struct RoamerObservation: Decodable, Sendable {
    public struct Accessibility: Decodable, Sendable {
        public enum Status: String, Decodable, Sendable { case available, unavailable, failed }
        public let status: Status
        public let error: String?
        public let coordinateSpace: String
        public let nodes: [RoamerAXNode]?
    }
    public let deviceUDID: UUID
    public let bundleID: String
    public let pid: Int32
    public let capturesAreAtomic: Bool
    public let accessibility: Accessibility
}

public struct RoamerScene: Decodable, Sendable {
    public struct Bounds: Decodable, Sendable {
        public let min: [Double]
        public let max: [Double]
    }
    public struct Entity: Decodable, Sendable {
        public let id: String
        public let name: String
        public let parentID: String?
        public let children: [String]
        public let active: Bool?
        public let enabled: Bool?
        public let enabledInHierarchy: Bool?
        public let anchored: Bool?
        public let localTransformColumns: [[Double]]
        public let referenceTransformColumns: [[Double]]
        public let localModelBounds: Bounds?
        public let geometryError: String?
    }
    public struct Space: Decodable, Sendable {
        public let index: Int
        public let units: String
        public let referenceSpace: String
        public let contentOrigin: [Double]
        public let entities: [Entity]
    }
    public let deviceUDID: UUID
    public let bundleID: String
    public let pid: Int32
    public let debuggerDetached: Bool
    public let capturesAreAtomic: Bool
    public let scenes: [Space]
}
