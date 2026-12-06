import AudioToolbox
import CoreAudio
import Foundation

final class CoreAudioProcessTap {
    struct StreamFormat: Codable, Equatable, Sendable {
        let sampleRate: Double
        let formatID: UInt32
        let formatFlags: UInt32
        let bytesPerPacket: UInt32
        let framesPerPacket: UInt32
        let bytesPerFrame: UInt32
        let channels: UInt32
        let bitsPerChannel: UInt32

        init(_ format: AudioStreamBasicDescription) {
            sampleRate = format.mSampleRate
            formatID = format.mFormatID
            formatFlags = format.mFormatFlags
            bytesPerPacket = format.mBytesPerPacket
            framesPerPacket = format.mFramesPerPacket
            bytesPerFrame = format.mBytesPerFrame
            channels = format.mChannelsPerFrame
            bitsPerChannel = format.mBitsPerChannel
        }
    }

    struct Ready: Equatable, Sendable {
        let format: StreamFormat
        let firstSampleHostTime: UInt64
        let firstSampleHostTimeNanos: UInt64
        let firstSampleAt: Date
    }

    struct Completion: Equatable, Sendable {
        let frameCount: UInt64
        let durationSeconds: Double
    }

    private struct CallbackSnapshot {
        let frameCount: UInt64
        let firstSampleHostTime: UInt64?
        let firstSampleTimestampInvalid: Bool
        let writeError: OSStatus
    }

    private struct SourceOutputListener {
        let objectID: AudioObjectID
        let block: AudioObjectPropertyListenerBlock
    }

    private static let startupTimeout: DispatchTimeInterval = .seconds(5)
    private static let unmuted = CATapMuteBehavior(rawValue: 0)!

    private let sources: [SimulatorAudioSourceProcess]
    private let outputURL: URL
    private let movie: SimulatorLiveMovie?
    private let requestedDurationSeconds: Double
    private let callbackQueue = DispatchQueue(label: "roamer.audio.tap")
    private let sourceActivityQueue = DispatchQueue(label: "roamer.audio.source-activity")
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let terminalSemaphore = DispatchSemaphore(value: 0)
    private let interruptionLock = NSLock()
    private let runtimeFailureLock = NSLock()

    private var interruptionRequested = false
    private var completionRequested = false
    private var runtimeFailure: String?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var writer: ExtAudioFileRef?
    private var deviceStarted = false
    private var tapUID: String?
    private var aggregateUID: String?
    private var tapDescription: CATapDescription?
    private var sourceOutputListeners: [SourceOutputListener] = []

    // Only the realtime callback queue mutates these fields while the device is running.
    private var callbackFrameCount: UInt64 = 0
    private var callbackFirstSampleHostTime: UInt64?
    private var callbackFirstSampleTimestampInvalid = false
    private var callbackWriteError: OSStatus = noErr
    private var callbackTargetFrameCount: UInt64 = 0
    private var callbackCompletionSignaled = false
    private var sampleRate: Double = 0

    init(
        sources: [SimulatorAudioSourceProcess],
        outputURL: URL,
        requestedDurationSeconds: Double,
        movie: SimulatorLiveMovie? = nil
    ) throws {
        guard !sources.isEmpty else {
            throw RoamerError.message("CoreAudio Process Tap source 不能为空")
        }
        guard requestedDurationSeconds.isFinite, requestedDurationSeconds > 0 else {
            throw RoamerError.message("音频采集时长必须是大于 0 的有限秒数")
        }
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RoamerError.message("音频输出文件已存在：\(outputURL.path)")
        }
        self.sources = sources
        self.outputURL = outputURL
        self.movie = movie
        self.requestedDurationSeconds = requestedDurationSeconds
    }

    func start() throws -> Ready {
        do {
            let tapDescription = CATapDescription(
                stereoMixdownOfProcesses: sources.map(\.audioObjectID)
            )
            tapDescription.name = "Roamer Simulator Audio"
            tapDescription.uuid = UUID()
            tapDescription.isPrivate = true
            tapDescription.muteBehavior = Self.unmuted
            tapDescription.isProcessRestoreEnabled = false

            tapUID = tapDescription.uuid.uuidString
            try applyTapSources(tapDescription, ids: survivingSourceIDs(), creating: true)
            self.tapDescription = tapDescription
            try installSourceOutputListeners()

            let stream = try readTapFormat(tapID)
            let format = StreamFormat(stream)
            guard stream.mSampleRate.isFinite,
                  stream.mSampleRate > 0,
                  stream.mChannelsPerFrame > 0,
                  stream.mBytesPerFrame > 0 else {
                throw RoamerError.message("CoreAudio Process Tap 返回无效音频格式")
            }
            sampleRate = stream.mSampleRate

            aggregateUID = "com.chiimagnus.roamer.audio.\(UUID().uuidString)"
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceUIDKey: aggregateUID!,
                kAudioAggregateDeviceNameKey: "Roamer Simulator Audio",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tapUID!],
                ],
            ]
            try check(
                AudioHardwareCreateAggregateDevice(
                    aggregateDescription as CFDictionary,
                    &aggregateID
                ),
                "创建 CoreAudio private aggregate device"
            )

            callbackTargetFrameCount = try Self.targetFrameCount(
                durationSeconds: requestedDurationSeconds,
                sampleRate: stream.mSampleRate
            )
            try createWriter(clientFormat: stream)
            try movie?.prepareAudio(stream)
            let callbackWriter = writer!
            let bytesPerFrame = stream.mBytesPerFrame
            try check(
                AudioDeviceCreateIOProcIDWithBlock(
                    &ioProcID,
                    aggregateID,
                    callbackQueue
                ) { [self] _, inputData, inputTime, _, _ in
                    guard !callbackCompletionSignaled, !isInterruptionRequested,
                          inputData.pointee.mNumberBuffers > 0 else { return }
                    let firstBuffer = inputData.pointee.mBuffers
                    guard firstBuffer.mData != nil,
                          firstBuffer.mDataByteSize > 0,
                          bytesPerFrame > 0 else {
                        return
                    }
                    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
                    let frames = UInt64(firstBuffer.mDataByteSize / bytesPerFrame)
                    guard frames > 0 else { return }
                    do {
                        guard buffers.allSatisfy({
                            $0.mData != nil && $0.mDataByteSize == firstBuffer.mDataByteSize
                        }), firstBuffer.mDataByteSize % bytesPerFrame == 0,
                        callbackFrameCount < callbackTargetFrameCount else {
                            throw RoamerError.message("HAL 音频缓冲区或采样范围无效")
                        }
                        guard let hostTime = Self.validatedHostTime(
                            flags: inputTime.pointee.mFlags,
                            hostTime: inputTime.pointee.mHostTime
                        ) else {
                            callbackFirstSampleTimestampInvalid = true
                            throw RoamerError.message("实时音频 buffer 缺少有效 host time")
                        }
                        let accepted = min(frames, callbackTargetFrameCount - callbackFrameCount)
                        let startingFrame = callbackFrameCount
                        // The tail must be identical in WAV and MOV, including a
                        // request shorter than a single HAL callback.
                        func writeAccepted(_ list: UnsafePointer<AudioBufferList>) throws {
                            let status = ExtAudioFileWriteAsync(callbackWriter, UInt32(accepted), list)
                            guard status == noErr else {
                                callbackWriteError = status
                                throw RoamerError.message("写入 WAV：OSStatus \(status)")
                            }
                            callbackFrameCount += accepted
                            try movie?.enqueueAudio(
                                list, frames: accepted, halFrames: frames, startingFrame: startingFrame, hostTime: hostTime
                            )
                        }
                        if accepted == frames {
                            try writeAccepted(inputData)
                        } else {
                            let tail = AudioBufferList.allocate(maximumBuffers: buffers.count)
                            defer { tail.unsafeMutablePointer.deallocate() }
                            for index in buffers.indices {
                                var buffer = buffers[index]
                                buffer.mDataByteSize = UInt32(accepted * UInt64(bytesPerFrame))
                                tail[index] = buffer
                            }
                            try writeAccepted(UnsafePointer(tail.unsafeMutablePointer))
                        }
                        if callbackFirstSampleHostTime == nil {
                            callbackFirstSampleHostTime = hostTime
                            readySemaphore.signal()
                        }
                    } catch {
                        callbackCompletionSignaled = true
                        recordRuntimeFailure(String(describing: error))
                        return
                    }
                    if callbackFrameCount >= callbackTargetFrameCount,
                       !callbackCompletionSignaled {
                        callbackCompletionSignaled = true
                        movie?.endAudio()
                        terminalSemaphore.signal()
                    }
                },
                "注册 CoreAudio aggregate IOProc"
            )

            try check(
                AudioDeviceStart(aggregateID, ioProcID),
                "启动 CoreAudio aggregate device"
            )
            deviceStarted = true

            guard readySemaphore.wait(timeout: .now() + Self.startupTimeout) == .success else {
                throw RoamerError.message("等待 Simulator 音频首个真实 buffer 超时")
            }
            if isInterruptionRequested {
                throw RoamerError.message("Simulator 音频采集已被中断")
            }

            let snapshot = callbackQueue.sync {
                CallbackSnapshot(
                    frameCount: callbackFrameCount,
                    firstSampleHostTime: callbackFirstSampleHostTime,
                    firstSampleTimestampInvalid: callbackFirstSampleTimestampInvalid,
                    writeError: callbackWriteError
                )
            }
            if let failure = runtimeFailureText {
                throw RoamerError.message(failure)
            }
            try validateFinalization(snapshot: snapshot, cleanupError: nil)
            guard !snapshot.firstSampleTimestampInvalid,
                  let firstHostTime = snapshot.firstSampleHostTime else {
                throw RoamerError.message("CoreAudio 首个真实 buffer 缺少有效 host time；不会伪造 A/V 时间锚点")
            }
            let currentHostTime = AudioGetCurrentHostTime()
            let elapsedNanos = currentHostTime >= firstHostTime
                ? AudioConvertHostTimeToNanos(currentHostTime - firstHostTime)
                : 0

            return Ready(
                format: format,
                firstSampleHostTime: firstHostTime,
                firstSampleHostTimeNanos: AudioConvertHostTimeToNanos(firstHostTime),
                firstSampleAt: Date().addingTimeInterval(-Double(elapsedNanos) / 1_000_000_000)
            )
        } catch {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("\(error)；清理失败：\(cleanupError)")
            }
            throw error
        }
    }

    func waitUntilComplete() throws -> Completion {
        // The frame budget is a media duration, not a guarantee that callbacks
        // continue arriving. A stalled or disconnected source must terminate.
        var previousFrames = callbackQueue.sync { callbackFrameCount }
        while terminalSemaphore.wait(timeout: .now() + Self.startupTimeout) == .timedOut {
            let frames = callbackQueue.sync { callbackFrameCount }
            if frames == previousFrames {
                recordRuntimeFailure("Simulator 音频采集无帧进展")
                break
            }
            previousFrames = frames
        }
        if let runtimeFailure = runtimeFailureText {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("\(runtimeFailure)；清理失败：\(cleanupError)")
            }
            throw RoamerError.message(runtimeFailure)
        }
        if isInterruptionRequested {
            let cleanupError = cleanup()
            if let cleanupError {
                throw RoamerError.message("Simulator 音频采集已被中断；清理失败：\(cleanupError)")
            }
            throw RoamerError.message("Simulator 音频采集已被中断")
        }

        let (snapshot, cleanupError) = stopAndSnapshot()
        try validateFinalization(snapshot: snapshot, cleanupError: cleanupError)
        if let failure = runtimeFailureText { throw RoamerError.message(failure) }
        if isInterruptionRequested {
            throw RoamerError.message("Simulator 音频采集已被中断")
        }
        try Self.validateCapturedFrames(
            snapshot.frameCount, target: callbackTargetFrameCount,
            completionRequested: interruptionLock.withLock { completionRequested }
        )
        return try completion(from: snapshot)
    }

    // A normal finish freezes accepted audio at a callback boundary. It is
    // independent of interruption, which always invalidates the capture.
    func requestCompletion() {
        let accepted = interruptionLock.withLock {
            guard !completionRequested, !interruptionRequested else { return false }
            completionRequested = true
            return true
        }
        if accepted {
            callbackQueue.sync {
                callbackCompletionSignaled = true
                movie?.endAudio()
            }
            terminalSemaphore.signal()
        }
    }

    func requestInterruption() {
        interruptionLock.lock()
        let shouldSignal = !interruptionRequested
        interruptionRequested = true
        interruptionLock.unlock()
        guard shouldSignal else { return }
        readySemaphore.signal()
        terminalSemaphore.signal()
    }

    func stop() throws -> Completion {
        requestInterruption()
        let (snapshot, cleanupError) = stopAndSnapshot()
        try validateFinalization(snapshot: snapshot, cleanupError: cleanupError)
        return try completion(from: snapshot)
    }

    static func validateCapturedFrames(
        _ frames: UInt64, target: UInt64, completionRequested: Bool
    ) throws {
        guard target > 0, frames > 0, frames <= target,
              frames == target || completionRequested else {
            throw RoamerError.message("Simulator 音频未达到请求帧数")
        }
    }

    static func targetFrameCount(
        durationSeconds: Double,
        sampleRate: Double
    ) throws -> UInt64 {
        guard durationSeconds.isFinite, durationSeconds > 0,
              sampleRate.isFinite, sampleRate > 0 else {
            throw RoamerError.message("音频采集时长或 sample rate 无效")
        }
        let rawFrames = ceil(durationSeconds * sampleRate)
        guard rawFrames.isFinite,
              rawFrames > 0,
              rawFrames < Double(UInt64.max) else {
            throw RoamerError.message("音频采集时长超出可表示的 frame 范围")
        }
        return UInt64(rawFrames)
    }

    static func waveFileType(frames: UInt64, channels: UInt32) -> AudioFileTypeID {
        // Reserve header/chunk overhead in ordinary RIFF; RF64 retains PCM
        // and .wav semantics when the 32-bit RIFF size cannot represent it.
        let bytesPerFrame = UInt64(channels) * 2
        let maxRIFFData = UInt64(UInt32.max) - 4096
        return bytesPerFrame > 0 && frames <= maxRIFFData / bytesPerFrame
            ? kAudioFileWAVEType : kAudioFileRF64Type
    }

    static func validatedHostTime(
        flags: AudioTimeStampFlags,
        hostTime: UInt64
    ) -> UInt64? {
        flags.contains(.hostTimeValid) ? hostTime : nil
    }

    private var isInterruptionRequested: Bool {
        interruptionLock.lock()
        defer { interruptionLock.unlock() }
        return interruptionRequested
    }

    private var runtimeFailureText: String? {
        runtimeFailureLock.lock()
        defer { runtimeFailureLock.unlock() }
        return runtimeFailure
    }

    private func installSourceOutputListeners() throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for source in sources {
            let objectID = source.audioObjectID
            guard try SimulatorAudioProcessDiscovery.processPID(objectID: objectID) == source.pid else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.refreshTapWhenSourceStartsOutput(objectID)
            }
            let status = AudioObjectAddPropertyListenerBlock(
                objectID, &address, sourceActivityQueue, block
            )
            if status == kAudioHardwareBadObjectError,
               try !Self.currentProcessIDs().contains(objectID) { continue }
            try check(status, "监听 CoreAudio source output 状态")
            sourceOutputListeners.append(.init(objectID: objectID, block: block))
        }
    }

    private func survivingSourceIDs() throws -> [AudioObjectID] {
        let current = try Self.currentProcessIDs()
        return try sources.compactMap { source in
            guard current.contains(source.audioObjectID),
                  try SimulatorAudioProcessDiscovery.processPID(objectID: source.audioObjectID) == source.pid else {
                return nil
            }
            return source.audioObjectID
        }
    }

    private func applyTapSources(
        _ description: CATapDescription, ids: [AudioObjectID], creating: Bool
    ) throws {
        var remaining = ids
        while !remaining.isEmpty {
            description.processes = remaining
            let status: OSStatus
            if creating {
                status = AudioHardwareCreateProcessTap(description, &tapID)
            } else {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioTapPropertyDescription,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                var object = Unmanaged.passUnretained(description).toOpaque()
                status = AudioObjectSetPropertyData(
                    tapID, &address, 0, nil,
                    UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &object
                )
            }
            if status == noErr { return }
            // Retry only after observing a smaller original source set. No new
            // PID enters the tap, and unrelated HAL errors remain failures.
            if status == kAudioHardwareBadObjectError, !creating || tapID == kAudioObjectUnknown {
                let surviving = Set(try survivingSourceIDs())
                let next = remaining.filter(surviving.contains)
                if next.count < remaining.count {
                    remaining = next
                    continue
                }
            }
            try check(status, creating ? "创建 CoreAudio Process Tap" : "刷新 CoreAudio Process Tap")
        }
        // A live tap may become silent after its last source exits. An empty
        // initial source set, however, cannot identify the requested capture.
        if creating { throw RoamerError.message("录制开始前全部 Simulator 音源已退出") }
    }

    private func refreshTapWhenSourceStartsOutput(_ objectID: AudioObjectID) {
        guard let tapDescription, !isInterruptionRequested,
              tapID != kAudioObjectUnknown else { return }
        do {
            let originalIDs = try survivingSourceIDs()
            guard originalIDs.contains(objectID) else { return }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &running)
            if status == kAudioHardwareBadObjectError,
               try !Self.currentProcessIDs().contains(objectID) { return }
            try check(status, "读取 CoreAudio source output 状态")
            guard size == MemoryLayout<UInt32>.size else {
                throw RoamerError.message("CoreAudio source output 状态长度无效")
            }
            guard running != 0 else { return }
            try applyTapSources(tapDescription, ids: originalIDs, creating: false)
        } catch {
            recordRuntimeFailure("刷新 CoreAudio Process Tap 失败：\(error)")
        }
    }

    private func recordRuntimeFailure(_ failure: String) {
        runtimeFailureLock.lock()
        let shouldSignal = runtimeFailure == nil
        if shouldSignal {
            runtimeFailure = failure
        }
        runtimeFailureLock.unlock()
        if shouldSignal {
            readySemaphore.signal()
            terminalSemaphore.signal()
        }
    }

    static func validateSourceListenerRemoval(
        status: OSStatus, objectID: AudioObjectID,
        currentProcessIDs: () throws -> Set<AudioObjectID>
    ) throws {
        if status == noErr { return }
        // A dead HAL process has no live property listener to remove. Confirm
        // its absence from the current process list; other errors still fail.
        if status == kAudioHardwareBadObjectError,
           try !currentProcessIDs().contains(objectID) { return }
        throw RoamerError.message("AudioObjectRemovePropertyListenerBlock(\(objectID))=\(status)")
    }

    private static func currentProcessIDs() throws -> Set<AudioObjectID> {
        try Set(SimulatorAudioProcessDiscovery.processObjectIDs())
    }

    private func removeSourceOutputListeners() -> [String] {
        var failures: [String] = []
        // Retire the refresh path on its own queue before any native teardown.
        sourceActivityQueue.sync { tapDescription = nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var remaining: [SourceOutputListener] = []
        for listener in sourceOutputListeners {
            let status = AudioObjectRemovePropertyListenerBlock(
                listener.objectID,
                &address,
                sourceActivityQueue,
                listener.block
            )
            do {
                try Self.validateSourceListenerRemoval(
                    status: status, objectID: listener.objectID,
                    currentProcessIDs: Self.currentProcessIDs
                )
            } catch {
                remaining.append(listener)
                failures.append(String(describing: error))
            }
        }
        sourceOutputListeners = remaining
        sourceActivityQueue.sync {}
        return failures
    }

    private func createWriter(clientFormat: AudioStreamBasicDescription) throws {
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: clientFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: clientFormat.mChannelsPerFrame * 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: clientFormat.mChannelsPerFrame * 2,
            mChannelsPerFrame: clientFormat.mChannelsPerFrame,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let fileType = Self.waveFileType(frames: callbackTargetFrameCount, channels: clientFormat.mChannelsPerFrame)
        try check(
            ExtAudioFileCreateWithURL(
                outputURL as CFURL,
                fileType,
                &fileFormat,
                nil,
                AudioFileFlags.eraseFile.rawValue,
                &writer
            ),
            "创建 WAV 输出"
        )
        guard let writer else {
            throw RoamerError.message("ExtAudioFile 没有返回 writer")
        }

        var mutableClientFormat = clientFormat
        try check(
            ExtAudioFileSetProperty(
                writer,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &mutableClientFormat
            ),
            "设置 WAV writer client format"
        )
        try check(
            ExtAudioFileWriteAsync(writer, 0, nil),
            "预热 WAV async writer"
        )
    }

    private func readTapFormat(_ objectID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(
            AudioObjectGetPropertyData(
                objectID,
                &address,
                0,
                nil,
                &size,
                &stream
            ),
            "读取 CoreAudio Process Tap 格式"
        )
        guard size == MemoryLayout<AudioStreamBasicDescription>.size else {
            throw RoamerError.message("CoreAudio Process Tap 格式长度无效：\(size)")
        }
        return stream
    }

    private func stopAndSnapshot() -> (CallbackSnapshot, String?) {
        let cleanupError = cleanup()
        let snapshot = callbackQueue.sync {
            CallbackSnapshot(
                frameCount: callbackFrameCount,
                firstSampleHostTime: callbackFirstSampleHostTime,
                firstSampleTimestampInvalid: callbackFirstSampleTimestampInvalid,
                writeError: callbackWriteError
            )
        }
        return (snapshot, cleanupError)
    }

    private func completion(from snapshot: CallbackSnapshot) throws -> Completion {
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw RoamerError.message("CoreAudio capture 尚未建立有效 sample rate")
        }
        return Completion(
            frameCount: snapshot.frameCount,
            durationSeconds: Double(snapshot.frameCount) / sampleRate
        )
    }

    private func validateFinalization(
        snapshot: CallbackSnapshot,
        cleanupError: String?
    ) throws {
        var failures: [String] = []
        if snapshot.writeError != noErr {
            failures.append("写入 WAV：OSStatus \(snapshot.writeError)")
        }
        if let cleanupError {
            failures.append("清理：\(cleanupError)")
        }
        guard failures.isEmpty else {
            throw RoamerError.message(
                "Simulator 音频采集结束失败：\(failures.joined(separator: "；"))"
            )
        }
    }

    @discardableResult
    private func cleanup() -> String? {
        var failures = removeSourceOutputListeners()

        if deviceStarted {
            let status = AudioDeviceStop(aggregateID, ioProcID)
            if status == noErr {
                deviceStarted = false
            } else {
                failures.append("AudioDeviceStop=\(status)")
            }
        }

        if let ioProcID {
            let status = AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            if status == noErr {
                self.ioProcID = nil
                deviceStarted = false
            } else {
                failures.append("AudioDeviceDestroyIOProcID=\(status)")
            }
        }

        if deviceStarted {
            // Do not dispose a writer which a native callback may still use.
            // Preserve ownership on failure so another cleanup cannot mistake
            // the still-active producer for a stopped device.
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr {
                failures.append("AudioHardwareDestroyAggregateDevice=\(status)")
                return failures.joined(separator: ", ")
            }
            aggregateID = kAudioObjectUnknown
            ioProcID = nil
            deviceStarted = false
        }
        callbackQueue.sync {}

        if let writer {
            let status = ExtAudioFileDispose(writer)
            if status != noErr {
                failures.append("ExtAudioFileDispose=\(status)")
            }
            self.writer = nil
        }

        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr {
                failures.append("AudioHardwareDestroyAggregateDevice=\(status)")
            } else {
                aggregateID = kAudioObjectUnknown
                ioProcID = nil
            }
        }

        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if status != noErr {
                failures.append("AudioHardwareDestroyProcessTap=\(status)")
            } else {
                tapID = kAudioObjectUnknown
            }
        }

        return failures.isEmpty ? nil : failures.joined(separator: ", ")
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw RoamerError.message("\(operation)失败：OSStatus \(status)")
        }
    }
}
