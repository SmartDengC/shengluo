@preconcurrency import AVFoundation
import Foundation

/// The tap writes the same PCM to disk and to the recognition queue. Mutable state
/// is protected by the lock, including finalization and metering from the main actor.
final class StreamingMicrophone: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private let recognition: RealtimeRecognition
    private var writer: AVAudioFile?
    private var expectedSampleTime: AVAudioFramePosition?
    private var pending = Data()
    private var offset = 0
    private var level = -160.0

    init(url: URL, format: AVAudioFormat, recognition: RealtimeRecognition) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                      sampleRate: Double(RealtimeRecognition.sampleRate),
                                      channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: pcm),
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 8_192) else {
            throw VoiceError.recording
        }
        self.converter = converter
        self.output = output
        self.recognition = recognition
        writer = try AVAudioFile(forWriting: url, settings: pcm.settings, commonFormat: .pcmFormatInt16,
                                 interleaved: true)
    }

    var averagePower: Double { lock.withLock { level } }

    /// Returns false on a local capture/write failure. Previously written audio is still recoverable.
    func capture(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) -> Bool {
        lock.withLock {
            guard writer != nil else { return true }
            if time.isSampleTimeValid {
                if let expectedSampleTime, expectedSampleTime != time.sampleTime {
                    recognition.invalidate()
                }
                expectedSampleTime = time.sampleTime + AVAudioFramePosition(buffer.frameLength)
            }
            do {
                try convert(buffer)
                return true
            } catch {
                recognition.invalidate()
                writer = nil
                return false
            }
        }
    }

    func finish() {
        lock.withLock {
            guard writer != nil else { return }
            do {
                try convert(nil)
                if !pending.isEmpty { send(pending) }
            } catch {
                recognition.invalidate()
            }
            pending = Data()
            writer = nil
        }
    }

    private func convert(_ input: AVAudioPCMBuffer?) throws {
        var supplied = false
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                guard let input else {
                    status.pointee = .endOfStream
                    return nil
                }
                guard !supplied else {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return input
            }
            guard error == nil, status != .error else { throw VoiceError.recording }
            if output.frameLength > 0 {
                try writeOutput()
            }
            guard status == .haveData, output.frameLength > 0 else { return }
        }
    }

    private func writeOutput() throws {
        guard let writer, let samples = output.int16ChannelData?.pointee else { throw VoiceError.recording }
        let frames = Int(output.frameLength)
        try writer.write(from: output)
        let squared = UnsafeBufferPointer(start: samples, count: frames).reduce(0.0) { sum, sample in
            let normalized = Double(sample) / 32_768
            return sum + normalized * normalized
        }
        level = 10 * log10(max(1e-16, squared / Double(frames)))
        pending.append(Data(bytes: samples, count: frames * MemoryLayout<Int16>.size))
        let packetSize = RealtimeRecognition.sampleRate / 10 * MemoryLayout<Int16>.size
        while pending.count >= packetSize {
            send(pending.prefix(packetSize))
            pending.removeFirst(packetSize)
        }
    }

    private func send(_ pcm: Data) {
        recognition.append(.init(offset: offset, pcm: pcm))
        offset += pcm.count
    }
}
