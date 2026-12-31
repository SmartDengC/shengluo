@preconcurrency import AVFoundation
import Foundation

extension IOSVoiceController {
    @MainActor
    func toggleTranslationPlayback() {
        if isReadingTranslation {
            stopTranslationPlayback()
            return
        }
        guard case .result(let result) = phase, let language = result.speechLanguage else { return }
        translationPlaybackError = nil
        guard canToggleRecording, keyboardRecordingStarted == nil else {
            translationPlaybackError = "请先结束录音，再朗读译文。"
            return
        }
        let baseLanguage = language.split(separator: "-").first
        guard let voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice.speechVoices().first(where: {
            $0.language.split(separator: "-").first == baseLanguage
        }) else {
            translationPlaybackError = "系统没有可用的目标语言语音。"
            return
        }

        let utterance = AVSpeechUtterance(string: result.text)
        utterance.voice = voice
        translationUtterance = utterance
        isReadingTranslation = true
        translationSynthesizer.speak(utterance)
    }

    @MainActor
    func stopTranslationPlayback() {
        guard translationUtterance != nil else { return }
        translationUtterance = nil
        isReadingTranslation = false
        translationSynthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishTranslationPlayback(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishTranslationPlayback(ObjectIdentifier(utterance))
    }

    private nonisolated func finishTranslationPlayback(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let utterance = self.translationUtterance, ObjectIdentifier(utterance) == id else { return }
            self.translationUtterance = nil
            self.isReadingTranslation = false
        }
    }
}
