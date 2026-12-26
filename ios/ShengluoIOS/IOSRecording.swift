@preconcurrency import AVFoundation
import Foundation

@MainActor
final class IOSRecording: NSObject, AVAudioRecorderDelegate {
    static let maxDuration = 180.0
    private static let prefix = "com.shengluo.ios.recording-"
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var interruptionObserver: NSObjectProtocol?
    var onEnd: ((Bool) -> Void)?

    static func removeAbandonedAudio() {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
        let cutoff = Date.now.addingTimeInterval(-maxDuration - 60)
        let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files ?? [] where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "wav" {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff {
                try? manager.removeItem(at: file)
            }
        }
    }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    static var permissionGranted: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth, .duckOthers]
            )
            try session.setActive(true)
        } catch {
            throw VoiceError.recording
        }

        let name = Self.prefix + UUID().uuidString + ".wav"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            deactivateSession()
            throw VoiceError.recording
        }
        file = url

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .began else { return }
            Task { @MainActor [weak self] in
                self?.onEnd?(false)
            }
        }

        do {
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            self.recorder = recorder
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record(forDuration: Self.maxDuration) else {
                throw VoiceError.recording
            }
        } catch {
            discard()
            throw error
        }
    }

    func finish() throws -> Data {
        guard let file else {
            deactivateSession()
            throw VoiceError.emptyAudio
        }
        stop()
        defer { removeFile() }
        let bytes = try Data(contentsOf: file)
        guard bytes.count > 44 else { throw VoiceError.emptyAudio }
        return bytes
    }

    func discard() {
        stop()
        removeFile()
    }

    func normalizedPower() -> Double {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let db = Double(recorder.averagePower(forChannel: 0))
        let clamped = min(max((db + 46.0) / 38.0, 0.0), 1.0)
        return pow(clamped, 1.15)
    }

    private func stop() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        deactivateSession()
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func removeFile() {
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor in
            guard let current = self.recorder, ObjectIdentifier(current) == id else { return }
            onEnd?(flag)
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        audioRecorderDidFinishRecording(recorder, successfully: false)
    }
}

@MainActor
final class IOSBackgroundRecording {
    private var engine: AVAudioEngine?
    private var sink: AudioSink?
    private var ownsAudioSession = false
    private var interruptionObserver: NSObjectProtocol?
    var onInterruption: (() -> Void)?

    var isRunning: Bool { engine?.isRunning == true }

    func arm() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetooth])
        try session.setActive(true)
        ownsAudioSession = true
        do {
            try startEngine()
        } catch {
            stop()
            throw error
        }

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ==
                AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in self?.onInterruption?() }
        }
    }

    func rebuildEngine() throws {
        guard ownsAudioSession else { throw VoiceError.recording }
        // A route/format change can stop and uninitialize the engine. Rebuild
        // on the existing session without requesting microphone activation.
        releaseEngine()
        try startEngine()
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard let sink = AudioSink(inputFormat: format) else { throw VoiceError.recording }
        self.engine = engine
        self.sink = sink
        // AVAudioEngine invokes this callback off the main actor.
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, time in
            sink.append(buffer, at: time)
        }
        do {
            try engine.start()
            guard engine.isRunning else { throw VoiceError.recording }
        } catch {
            releaseEngine()
            throw error
        }
    }

    func begin() throws {
        guard let sink, isRunning else { throw VoiceError.recording }
        sink.begin()
    }

    func finish(at hostTime: UInt64) throws -> Data {
        guard let audio = sink?.finish(at: hostTime), !audio.isEmpty else { throw VoiceError.emptyAudio }
        return audio
    }

    func discard() {
        sink?.discard()
    }

    func stop() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        releaseEngine()
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func releaseEngine() {
        guard let engine else { return }
        sink?.discard()
        if sink != nil { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        self.engine = nil
        sink = nil
    }

    // The audio thread retains a buffer only while a keyboard request is recording.
    private final class AudioSink: @unchecked Sendable {
        private static let sampleRate = 16_000
        private static let maximumBytes = 16_000 * 2 * 180
        private let lock = NSLock()
        private let converter: AVAudioConverter
        private let scale: Double
        private var pcm: Data?
        private var conversionFailed = false
        private var lastSampleEnd: TimeInterval?

        init?(inputFormat: AVAudioFormat) {
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
                  let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                             sampleRate: Double(Self.sampleRate), channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: inputFormat, to: format) else { return nil }
            self.converter = converter
            scale = format.sampleRate / inputFormat.sampleRate
        }

        func begin() {
            lock.withLock {
                converter.reset()
                conversionFailed = false
                lastSampleEnd = nil
                pcm = Data()
            }
        }

        func append(_ input: AVAudioPCMBuffer, at time: AVAudioTime) {
            lock.withLock {
                guard let count = pcm?.count, count < Self.maximumBytes, !conversionFailed else { return }
                let frames = AVAudioFrameCount(ceil(Double(input.frameLength) * scale) + 16)
                guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: frames) else {
                    conversionFailed = true
                    return
                }
                var provided = false
                let status = converter.convert(to: output, error: nil) { _, status in
                    if provided {
                        status.pointee = .noDataNow
                        return nil
                    }
                    provided = true
                    status.pointee = .haveData
                    return input
                }
                guard status != .error, let samples = output.int16ChannelData?[0] else {
                    conversionFailed = true
                    return
                }
                let byteCount = min(Int(output.frameLength) * 2, Self.maximumBytes - count)
                guard byteCount > 0 else { return }
                pcm?.append(UnsafeRawPointer(samples).assumingMemoryBound(to: UInt8.self), count: byteCount)
                let start = AVAudioTime.seconds(forHostTime: time.isHostTimeValid ? time.hostTime : mach_absolute_time())
                lastSampleEnd = start + Double(byteCount / 2) / Double(Self.sampleRate)
            }
        }

        func discard() {
            lock.withLock { pcm = nil }
        }

        func finish(at hostTime: UInt64) -> Data? {
            let audio = lock.withLock { () -> Data? in
                defer { pcm = nil }
                guard !conversionFailed, let pcm, let lastSampleEnd else { return nil }
                let cutoff = AVAudioTime.seconds(forHostTime: hostTime)
                let totalFrames = pcm.count / 2
                let tailFrames = min(Double(totalFrames), ceil(max(0, lastSampleEnd - cutoff) * Double(Self.sampleRate)))
                return pcm.prefix((totalFrames - Int(tailFrames)) * 2)
            }
            guard let audio, !audio.isEmpty else { return nil }
            var wav = Data()
            func append<T: FixedWidthInteger>(_ value: T) {
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
            }
            wav.append(contentsOf: "RIFF".utf8)
            append(UInt32(36 + audio.count))
            wav.append(contentsOf: "WAVEfmt ".utf8)
            append(UInt32(16))
            append(UInt16(1)) // PCM
            append(UInt16(1)) // Mono
            append(UInt32(Self.sampleRate))
            append(UInt32(Self.sampleRate * 2))
            append(UInt16(2))
            append(UInt16(16))
            wav.append(contentsOf: "data".utf8)
            append(UInt32(audio.count))
            wav.append(audio)
            return wav
        }
    }
}
