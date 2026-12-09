import Darwin
import Foundation

package enum SessionWire {
    package static let version = 3
    package static let recordingWaitLimitSeconds = 3600
    static let maxControlFrame = 64 * 1024
    static let maxPayloadFrame = 64 * 1024 * 1024
}

package enum SessionRequest: Codable {
    case bind(version: Int, device: UUID, dataPath: String, bundleID: String)
    case pose(RoamerPose)
    case screenshot
    case input(RoamerInput)
    case observe
    case scene
    case waitForAccessibility(timeoutSeconds: Double)
    case press(nodeID: String)
    case startRecording(durationSeconds: Double, options: RoamerRecordingOptions)
    case endRecording(early: Bool, timeoutSeconds: Int)
    case handoff
    case finish
}

package enum SessionReply: Codable {
    case bound(RoamerSessionIdentity)
    case ok
    case png
    case captured(directoryName: String)
    case recorded(RoamerRecordingReceipt)
    case failure(String)
}

/// One local connection, no signal handlers or external process creation.
/// Control frames are bounded JSON; large evidence is separately framed binary data.
package final class SessionSocket: Sendable {
    private let fd: Int32

    private init(_ fd: Int32) { self.fd = fd }
    deinit { Darwin.close(fd) }

    private static func adopt(_ fd: Int32) throws -> SessionSocket {
        guard fd >= 0 else { throw systemError("socket/accept") }
        var enabled: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            let error = systemError("configure socket")
            Darwin.close(fd)
            throw error
        }
        return SessionSocket(fd)
    }

    package static func connect(path: String, deadline: DispatchTime, check: () throws -> Void) throws -> SessionSocket {
        let endpoint = try adopt(socket(AF_UNIX, SOCK_STREAM, 0))
        var address = try address(path)
        try check()
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(endpoint.fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { throw systemError("connect") }
            try endpoint.wait(for: Int16(POLLOUT), until: deadline, check: check)
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(endpoint.fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0 else {
                throw systemError("connect status")
            }
            guard failure == 0 else { throw systemError("connect", code: failure) }
        }
        return endpoint
    }

    package static func listen(path: String) throws -> SessionSocket {
        let endpoint = try adopt(socket(AF_UNIX, SOCK_STREAM, 0))
        var address = try address(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(endpoint.fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw systemError("bind") }
        guard Darwin.listen(endpoint.fd, 1) == 0 else {
            let error = systemError("listen")
            if unlink(path) != 0 { throw RoamerAutomationError.recovery(original: String(describing: error), cleanup: String(describing: systemError("unlink socket"))) }
            throw error
        }
        return endpoint
    }

    package func accept(deadline: DispatchTime, check: () throws -> Void) throws -> SessionSocket {
        try wait(for: Int16(POLLIN), until: deadline, check: check)
        return try Self.adopt(Darwin.accept(fd, nil, nil))
    }

    #if os(macOS)
    package func verifySameUser() throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { throw Self.systemError("getpeereid") }
        guard uid == geteuid() else { throw RoamerAutomationError.configuration("The peer is not the host user") }
    }
    #endif

    /// During a long request the serial client must be waiting for our reply.
    /// Peek without consuming data so a vanished or pipelining peer fails the
    /// operation promptly, rather than leaving an abandoned recorder active.
    package func checkPeerAwaitingReply() throws {
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, MSG_PEEK)
        if count == 0 { throw RoamerAutomationError.transport("Peer disconnected") }
        if count > 0 { throw RoamerAutomationError.protocolViolation("Unexpected request before reply") }
        if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
            throw Self.systemError("peek")
        }
    }

    package func send(_ value: SessionRequest, deadline: DispatchTime, check: () throws -> Void) throws {
        try sendFrame(JSONEncoder().encode(value), limit: SessionWire.maxControlFrame, deadline: deadline, check: check)
    }

    package func send(_ value: SessionReply, deadline: DispatchTime, check: () throws -> Void) throws {
        try sendFrame(JSONEncoder().encode(value), limit: SessionWire.maxControlFrame, deadline: deadline, check: check)
    }

    package func receiveRequest(deadline: DispatchTime, check: () throws -> Void) throws -> SessionRequest {
        try JSONDecoder().decode(SessionRequest.self, from: receiveFrame(limit: SessionWire.maxControlFrame, deadline: deadline, check: check))
    }

    package func receiveReply(deadline: DispatchTime, check: () throws -> Void) throws -> SessionReply {
        try JSONDecoder().decode(SessionReply.self, from: receiveFrame(limit: SessionWire.maxControlFrame, deadline: deadline, check: check))
    }

    package func sendPayload(_ data: Data, deadline: DispatchTime, check: () throws -> Void) throws {
        try sendFrame(data, limit: SessionWire.maxPayloadFrame, deadline: deadline, check: check)
    }

    package func receivePayload(deadline: DispatchTime, check: () throws -> Void) throws -> Data {
        try receiveFrame(limit: SessionWire.maxPayloadFrame, deadline: deadline, check: check)
    }

    private func sendFrame(_ body: Data, limit: Int, deadline: DispatchTime, check: () throws -> Void) throws {
        guard !body.isEmpty, body.count <= limit else {
            throw RoamerAutomationError.protocolViolation("Invalid outbound frame size")
        }
        var length = UInt32(body.count).bigEndian
        try write(withUnsafeBytes(of: &length) { Data($0) }, until: deadline, check: check)
        try write(body, until: deadline, check: check)
    }

    private func receiveFrame(limit: Int, deadline: DispatchTime, check: () throws -> Void) throws -> Data {
        let header = try read(4, until: deadline, check: check)
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= limit else { throw RoamerAutomationError.protocolViolation("Invalid inbound frame size") }
        return try read(size, until: deadline, check: check)
    }

    private func read(_ size: Int, until deadline: DispatchTime, check: () throws -> Void) throws -> Data {
        var data = Data(count: size)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < size {
                try wait(for: Int16(POLLIN), until: deadline, check: check)
                let count = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), size - offset)
                if count > 0 { offset += count }
                else if count == 0 { throw RoamerAutomationError.transport("Peer disconnected") }
                else if errno != EINTR && errno != EAGAIN { throw Self.systemError("read") }
            }
        }
        return data
    }

    private func write(_ data: Data, until deadline: DispatchTime, check: () throws -> Void) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try wait(for: Int16(POLLOUT), until: deadline, check: check)
                let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count > 0 { offset += count }
                else if count == 0 { throw RoamerAutomationError.transport("Peer disconnected") }
                else if errno != EINTR && errno != EAGAIN { throw Self.systemError("write") }
            }
        }
    }

    private func wait(for events: Int16, until deadline: DispatchTime, check: () throws -> Void) throws {
        while true {
            try check()
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw RoamerAutomationError.transport("Socket deadline exceeded") }
            // Bounded polling lets cancellation wake an otherwise idle session.
            let milliseconds = min(100, max(1, (deadline.uptimeNanoseconds - now) / 1_000_000))
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, Int32(milliseconds))
            if result > 0 {
                guard descriptor.revents & events != 0 else { throw RoamerAutomationError.transport("Peer disconnected") }
                return
            }
            if result < 0 && errno != EINTR { throw Self.systemError("poll") }
        }
    }

    private static func address(_ path: String) throws -> sockaddr_un {
        var value = sockaddr_un()
        let bytes = Array(path.utf8)
        guard path.hasPrefix("/"), bytes.count < MemoryLayout.size(ofValue: value.sun_path), !bytes.contains(0) else {
            throw RoamerAutomationError.configuration("Unix socket requires a short absolute path")
        }
        value.sun_family = sa_family_t(AF_UNIX)
        value.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &value.sun_path) { $0.copyBytes(from: bytes) }
        return value
    }

    private static func systemError(_ operation: String, code: Int32 = errno) -> RoamerAutomationError {
        .transport("\(operation): \(String(cString: strerror(code)))")
    }
}
