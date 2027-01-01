import AVFoundation
import Foundation

@MainActor
final class Recording: NSObject, AVAudioRecorderDelegate {
    static let maxDuration = 180.0
    private static let prefix = "com.shengluo.recording-"
    private var recorder: AVAudioRecorder?
    private var file: URL?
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

    func start() throws {
        let name = Self.prefix + UUID().uuidString + ".wav"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw VoiceError.recording
        }
        file = url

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

    func finish<T>(saving: (Data) throws -> T) throws -> T {
        guard let file else { throw VoiceError.emptyAudio }
        stop()
        defer { removeFile() }
        let bytes = try Data(contentsOf: file)
        guard bytes.count > 44 else { throw VoiceError.emptyAudio }
        return try saving(bytes)
    }

    func discard() {
        stop()
        removeFile()
    }

    func averagePower() -> Double? {
        guard let recorder, recorder.isRecording else { return nil }
        recorder.updateMeters()
        return Double(recorder.averagePower(forChannel: 0))
    }

    private func stop() {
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
