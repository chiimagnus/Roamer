import Darwin
import Foundation

// P0 experiment only. Not a released wire or public API contract.
public struct ProbePose: Codable {
    public let x: Double
    public let y: Double
    public let z: Double
    public let yaw: Double
    public let pitch: Double
    public let roll: Double

    public init(_ x: Double, _ y: Double, _ z: Double, _ yaw: Double, _ pitch: Double, _ roll: Double) {
        self.x = x
        self.y = y
        self.z = z
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }
}

public enum ProbeRequest: Codable {
    case bind(device: String)
    case pose(ProbePose)
    case screenshot
    case handoff
    case finish
}

public enum ProbeReply: Codable {
    case ok
    case png(Data)
    case failure(String)
}

public enum ProbeError: Error, CustomStringConvertible {
    case message(String)
    public var description: String {
        switch self { case let .message(text): return text }
    }
}

public final class ProbeSocket {
    private let fd: Int32
    private static let maxFrame = 32 * 1024 * 1024

    private init(_ fd: Int32) throws {
        var enabled: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw Self.systemError("configure socket")
        }
        self.fd = fd
    }

    deinit { Darwin.close(fd) }

    public static func connect(path: String) throws -> ProbeSocket {
        let fd = try openSocket()
        do {
            var address = try address(path)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else { throw systemError("connect") }
            return try ProbeSocket(fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    public static func listen(path: String) throws -> ProbeSocket {
        let fd = try openSocket()
        do {
            var address = try address(path)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else { throw systemError("bind") }
            guard Darwin.listen(fd, 1) == 0 else { throw systemError("listen") }
            return try ProbeSocket(fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    public func accept(timeout: TimeInterval) throws -> ProbeSocket {
        try wait(for: Int16(POLLIN), until: .now() + timeout)
        let accepted = Darwin.accept(fd, nil, nil)
        guard accepted >= 0 else { throw Self.systemError("accept") }
        do { return try ProbeSocket(accepted) }
        catch { Darwin.close(accepted); throw error }
    }

    public func send<T: Encodable>(_ value: T, timeout: TimeInterval = 30) throws {
        let body = try JSONEncoder().encode(value)
        guard !body.isEmpty, body.count <= Self.maxFrame else {
            throw ProbeError.message("Invalid outbound frame size")
        }
        var length = UInt32(body.count).bigEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        let deadline = DispatchTime.now() + timeout
        try write(header, until: deadline)
        try write(body, until: deadline)
    }

    public func receive<T: Decodable>(_ type: T.Type, timeout: TimeInterval = 30) throws -> T {
        let deadline = DispatchTime.now() + timeout
        let header = try read(4, until: deadline)
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= Self.maxFrame else { throw ProbeError.message("Invalid inbound frame size") }
        return try JSONDecoder().decode(type, from: read(size, until: deadline))
    }

    private func read(_ size: Int, until deadline: DispatchTime) throws -> Data {
        var data = Data(count: size)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < size {
                try wait(for: Int16(POLLIN), until: deadline)
                let count = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), size - offset)
                if count > 0 { offset += count }
                else if count == 0 { throw ProbeError.message("Peer disconnected") }
                else if errno != EINTR && errno != EAGAIN { throw Self.systemError("read") }
            }
        }
        return data
    }

    private func write(_ data: Data, until deadline: DispatchTime) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try wait(for: Int16(POLLOUT), until: deadline)
                let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count > 0 { offset += count }
                else if count == 0 { throw ProbeError.message("Peer disconnected") }
                else if errno != EINTR && errno != EAGAIN { throw Self.systemError("write") }
            }
        }
    }

    private func wait(for events: Int16, until deadline: DispatchTime) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw ProbeError.message("Socket deadline exceeded") }
            let milliseconds = min(UInt64(Int32.max), max(1, (deadline.uptimeNanoseconds - now) / 1_000_000))
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, Int32(milliseconds))
            if result > 0 {
                guard descriptor.revents & events != 0 else { throw ProbeError.message("Peer disconnected") }
                return
            }
            if result < 0 && errno != EINTR { throw Self.systemError("poll") }
        }
    }

    private static func openSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw systemError("socket") }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            let error = systemError("close-on-exec")
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    private static func address(_ path: String) throws -> sockaddr_un {
        var value = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: value.sun_path), !bytes.contains(0) else {
            throw ProbeError.message("Unix socket path is invalid or too long")
        }
        value.sun_family = sa_family_t(AF_UNIX)
        value.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &value.sun_path) { storage in
            storage.copyBytes(from: bytes)
        }
        return value
    }

    private static func systemError(_ operation: String) -> ProbeError {
        .message("\(operation): \(String(cString: strerror(errno)))")
    }
}
