import AVFAudio
import CoreAudio
import Darwin
import Foundation

func report(_ event: String) {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let nanos = UInt64(Double(mach_absolute_time()) * Double(timebase.numer) / Double(timebase.denom))
    let line = "\(event) \(getpid()) \(nanos)\n"
    FileHandle.standardOutput.write(Data(line.utf8))
}

func run() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 4, let frequency = Int(arguments[2]),
          let timeout = Double(arguments[3]), timeout.isFinite, timeout > 0,
          (20...20_000).contains(frequency) else {
        throw CocoaError(.fileReadInvalidFileName)
    }
    let control = arguments[1]
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let sampleRate = 48_000
    guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate)),
          let channels = buffer.floatChannelData else {
        throw CocoaError(.featureUnsupported)
    }
    buffer.frameLength = buffer.frameCapacity
    let step = 2 * Double.pi * Double(frequency) / Double(sampleRate)
    for frame in 0..<sampleRate {
        let sample = 0.08 * Float(sin(step * Double(frame)))
        channels[0][frame] = sample
        channels[1][frame] = sample
    }
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    try engine.start()
    engine.stop()
    defer {
        player.stop()
        engine.stop()
        report("stopped")
    }
    report("ready")

    var startedAt: TimeInterval?
    var rendered = false
    while !FileManager.default.fileExists(atPath: control + ".stop") {
        let now = ProcessInfo.processInfo.systemUptime
        guard now < deadline else { throw CocoaError(.userCancelled) }
        if let startedAt, !rendered {
            if let renderTime = player.lastRenderTime,
               let playerTime = player.playerTime(forNodeTime: renderTime),
               playerTime.isSampleTimeValid, playerTime.sampleTime > 0 {
                rendered = true
                report("playing")
            } else if now - startedAt > 3 {
                throw CocoaError(.featureUnsupported)
            }
        } else if startedAt == nil, FileManager.default.fileExists(atPath: control + ".play") {
            player.scheduleBuffer(buffer, at: nil, options: .loops,
                                  completionCallbackType: .dataConsumed, completionHandler: nil)
            try engine.start()
            #if os(visionOS)
            try player.playAudio()
            #else
            player.play()
            #endif
            startedAt = now
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
}

do {
    try run()
} catch {
    let message = "recording audio source: \(error) (usage: source CONTROL_PREFIX INTEGER_HZ TIMEOUT_SEC)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(EXIT_FAILURE)
}
