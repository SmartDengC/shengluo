import AVFoundation
import Foundation

@MainActor
final class Recording: NSObject, AVAudioRecorderDelegate {
    static let maxDuration = 180.0
    private static let prefix = "com.shengluo.recording-"
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var engine: AVAudioEngine?
    private var microphone: StreamingMicrophone?
    private var inputObserver: NSObjectProtocol?
    private(set) var recognition: RealtimeRecognition?
    var durationLimit: Int { microphone == nil ? Int(Self.maxDuration) : RealtimeRecognition.captureLimit }
    var onEnd: ((Bool) -> Void)?

    static func removeAbandonedAudio() {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
        let cutoff = Date.now.addingTimeInterval(-Double(RealtimeRecognition.captureLimit) - 60)
        let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files ?? [] where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "wav" {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff {
                try? manager.removeItem(at: file)
            }
        }
    }

    func start(recognition: RealtimeRecognition? = nil) throws {
        self.recognition = recognition
        let name = Self.prefix + UUID().uuidString + ".wav"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            discard()
            throw VoiceError.recording
        }
        file = url

        do {
            if let recognition {
                try startEngine(url: url, recognition: recognition)
                return
            }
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

    func finish<T>(saving: (Data) throws -> T) throws -> T {
        guard let file else { throw VoiceError.emptyAudio }
        stop()
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count > 44 else {
            removeFile()
            throw VoiceError.emptyAudio
        }
        do {
            let saved = try saving(bytes)
            removeFile()
            return saved
        } catch {
            // Leave the WAV at its private temporary path if durable persistence failed.
            self.file = nil
            throw error
        }
    }

    func discard() {
        recognition?.cancel()
        recognition = nil
        stop()
        removeFile()
    }

    func takeRecognition() -> RealtimeRecognition? {
        defer { recognition = nil }
        return recognition
    }

    func averagePower() -> Double? {
        if let microphone { return microphone.averagePower }
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        return Double(recorder.averagePower(forChannel: 0))
    }

    private func startEngine(url: URL, recognition: RealtimeRecognition) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let microphone = try StreamingMicrophone(url: url, format: format, recognition: recognition)
        self.microphone = microphone
        self.engine = engine
        // The tap runs on the audio realtime queue. A closure formed in this MainActor
        // method inherits that isolation and traps (dispatch_assert_queue) on the first buffer.
        installCaptureTap(on: input, format: format, microphone: microphone) { @Sendable [weak self] in
            Task { @MainActor [weak self] in
                guard self?.microphone === microphone else { return }
                self?.onEnd?(false)
            }
        }
        inputObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.microphone === microphone else { return }
                recognition.invalidate()
                self?.onEnd?(false)
            }
        }
        try engine.start()
    }

    private func stop() {
        if let inputObserver { NotificationCenter.default.removeObserver(inputObserver) }
        inputObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        microphone?.finish()
        microphone = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
    }

    private func removeFile() {
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor in
            guard self.recorder?.url == url else { return }
            onEnd?(flag)
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        audioRecorderDidFinishRecording(recorder, successfully: false)
    }
}

/// Installed outside `Recording` so the tap closure is not MainActor-isolated.
private func installCaptureTap(
    on input: AVAudioInputNode,
    format: AVAudioFormat,
    microphone: StreamingMicrophone,
    onFailure: @escaping @Sendable () -> Void
) {
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
        guard !microphone.capture(buffer, at: time) else { return }
        onFailure()
    }
}
