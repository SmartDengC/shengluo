import Foundation
import UIKit

@MainActor
extension IOSVoiceController {
    func prepareKeyboardHandoff() {
        keyboardSessionError = nil
        isPresentingKeyboardBounce = true
    }

    func dismissKeyboardBounce() {
        isPresentingKeyboardBounce = false
    }

    func handleLaunchURL(_ url: URL) {
        guard let launch = KeyboardHandoff.parseLaunchURL(url) else { return }
        selectedAction = launch.action
        if let lang = launch.language {
            if !settings.targetLanguages.contains(lang) {
                settings.setTargets(settings.targetLanguages + [lang])
            }
            settings.selectTarget(lang)
        }
        launchedFromKeyboard = launch.fromKeyboard
        if !isRecording && !isBusy {
            Task { await toggleRecording() }
        }
    }

    func startKeyboardSession(id: UUID) async {
        guard let launch = settings.store.inPlaceLaunch(), launch.id == id, launch.isFresh(),
              launch.action == .dictate || launch.action == .translate,
              !settings.store.inPlaceShutdownRequested(since: launch.createdAt),
              settings.store.inPlaceResponse()?.requestID != id,
              keyboardCapture?.id != id else {
            if keyboardCapture == nil && !isStartingKeyboardSession {
                isPresentingKeyboardBounce = false
            }
            return
        }

        if keyboardCapture != nil, keyboardRecordingStarted == nil {
            clearActiveKeyboardRequest()
        }
        guard keyboardCapture == nil, !isStartingKeyboardSession, !isPreparingRecording, !isRecording, !isBusy else {
            publishKeyboardResponse(.failed, for: launch, message: "声落正在处理，请稍后再试。")
            isPresentingKeyboardBounce = false
            return
        }
        isStartingKeyboardSession = true
        keyboardSessionError = nil
        isPresentingKeyboardBounce = true
        defer { isStartingKeyboardSession = false }
        stopTranslationPlayback()

        do {
            _ = try makeClient()
            if !IOSRecording.permissionGranted {
                guard await IOSRecording.requestPermission() else { throw VoiceError.microphone }
            }
            guard UIApplication.shared.applicationState != .background else {
                failKeyboardLaunch(launch, message: "请让声落打开后再切回输入框。")
                return
            }
            guard settings.store.inPlaceLaunch()?.id == id, launch.isFresh(),
                  !settings.store.inPlaceShutdownRequested(since: launch.createdAt) else {
                failKeyboardLaunch(launch, message: "听写请求已过期，请返回键盘重试。")
                return
            }
            try backgroundRecording.arm()
            let keepAliveDuration = settings.store.voiceKeepAliveDuration()
            let sessionID = keyboardSessionID ?? UUID()
            keyboardSessionID = sessionID
            keyboardSessionArmedAt = launch.createdAt
            isKeepAliveArmed = true
            keyboardCapture = launch
            keyboardReadyPublished = false
            keyboardRecordingStarted = nil
            keyboardSessionExpiresAt = .now.addingTimeInterval(InPlaceVoice.returnTimeout)
            let keepAliveInterval = max(InPlaceVoice.returnTimeout + 5, keepAliveDuration.interval)
            keepAliveExpiresAt = .now.addingTimeInterval(keepAliveInterval)
            publishSessionStatus(armed: true, force: true)
            Diagnostics.record("app_kb_armed id=\(id.uuidString.prefix(8)) keepAlive=\(keepAliveDuration.rawValue) state=\(UIApplication.shared.applicationState.rawValue)")
            ensureKeyboardSessionMonitor()
            await returnToSourceApp(for: launch)
        } catch {
            shutdownKeyboardSession()
            Diagnostics.record("app_kb_arm_failed id=\(id.uuidString.prefix(8))")
            failKeyboardLaunch(launch, message: error.localizedDescription)
        }
    }

    private func returnToSourceApp(for launch: InPlaceVoice.Launch) async {
        guard let url = launch.returnApp?.url else { return }

        // The microphone can start while the app's foreground transition is still underway.
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(600)
        while UIApplication.shared.applicationState == .inactive, clock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                return
            }
        }

        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              !keyboardReadyPublished, keyboardCapture?.id == launch.id,
              settings.store.inPlaceLaunch()?.id == launch.id,
              !settings.store.inPlaceShutdownRequested(since: launch.createdAt),
              let expiresAt = keyboardSessionExpiresAt, Date.now < expiresAt,
              backgroundRecording.isRunning else { return }

        let opened = await UIApplication.shared.open(url)
        Diagnostics.record("app_kb_auto_return id=\(launch.id.uuidString.prefix(8)) opened=\(opened)")
    }

    func handleAppDidEnterBackground() {
        guard isKeepAliveArmed else { return }
        let shouldShutdown = settings.store.inPlaceShutdownRequested(since: keyboardSessionArmedAt)
        guard ensureKeyboardEngine(allowRecovery: !shouldShutdown) else { return }
        publishSessionStatus(armed: true, force: true)
        if let launch = keyboardCapture, !keyboardReadyPublished,
           let deadline = keyboardSessionExpiresAt, Date.now < deadline {
            publishKeyboardResponse(.ready, for: launch)
            keyboardReadyPublished = true
            Diagnostics.record("app_kb_ready id=\(launch.id.uuidString.prefix(8)) via=didEnterBackground")
        }
    }

    func ensureKeyboardSessionMonitor() {
        guard keyboardSessionTask == nil else { return }
        keyboardSessionTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.updateKeyboardSession() else { return }
                let delayMs: UInt64 = self.keyboardCapture != nil ? 60 : 500
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    func pollKeyboardSessionNow() {
        guard isKeepAliveArmed || keyboardCapture != nil else { return }
        _ = updateKeyboardSession()
    }

    private func failKeyboardLaunch(_ launch: InPlaceVoice.Launch, message: String) {
        keyboardSessionError = message
        publishKeyboardResponse(.failed, for: launch, message: message)
    }

    func endKeyboardSession(message: String? = nil) {
        shutdownKeyboardSession(message: message)
    }

    func shutdownKeyboardSession(message: String? = nil) {
        let activeLaunch = keyboardCapture
        keyboardSessionTask?.cancel()
        keyboardSessionTask = nil
        keyboardCapture = nil
        keyboardSessionID = nil
        keyboardRecordingStarted = nil
        keyboardReadyPublished = false
        keyboardSessionExpiresAt = nil
        keepAliveExpiresAt = nil
        isKeepAliveArmed = false
        isPresentingKeyboardBounce = false
        backgroundRecording.stop()
        settings.store.clearInPlaceSession()
        if let message {
            keyboardSessionError = message
        }
        if let activeLaunch {
            publishKeyboardResponse(.failed, for: activeLaunch, message: message ?? "听写已取消。")
        }
    }

    private func clearActiveKeyboardRequest() {
        keyboardCapture = nil
        keyboardRecordingStarted = nil
        keyboardReadyPublished = false
        keyboardSessionExpiresAt = nil
    }

    private func extendKeepAlive(duration: VoiceKeepAliveDuration) {
        guard duration != .off, backgroundRecording.isRunning else {
            shutdownKeyboardSession()
            return
        }
        keepAliveExpiresAt = .now.addingTimeInterval(duration.interval)
        isKeepAliveArmed = true
        publishSessionStatus(armed: true, force: true)
        ensureKeyboardSessionMonitor()
    }

    private func publishSessionStatus(armed: Bool, force: Bool = false) {
        guard let sessionID = keyboardSessionID, let expiresAt = keepAliveExpiresAt else { return }
        let now = Date.now
        guard force || now.timeIntervalSince(lastSessionHeartbeat) >= 2.0 else { return }
        lastSessionHeartbeat = now
        let status = InPlaceVoice.SessionStatus(sessionID: sessionID, armed: armed, expiresAt: expiresAt,
                                                updatedAt: now, armedAt: keyboardSessionArmedAt)
        try? settings.store.setInPlaceSession(status)
    }

    private func ensureKeyboardEngine(allowRecovery: Bool) -> Bool {
        guard IOSRecording.permissionGranted else {
            shutdownKeyboardSession(message: "麦克风权限已关闭，请重新授权。")
            return false
        }
        guard backgroundRecording.needsRecovery else { return true }

        let interruptedLaunch = keyboardRecordingStarted == nil ? nil : keyboardCapture
        let message = "麦克风线路已变化，请重新开始听写。"
        guard allowRecovery,
              interruptedLaunch == nil || settings.store.voiceKeepAliveDuration() != .off else {
            shutdownKeyboardSession(message: message)
            return false
        }

        do {
            try backgroundRecording.rebuildEngine()
            Diagnostics.record("app_kb_engine_rebuilt")
            if let interruptedLaunch {
                clearActiveKeyboardRequest()
                publishKeyboardResponse(.failed, for: interruptedLaunch, message: message)
            }
            return true
        } catch {
            Diagnostics.record("app_kb_engine_rebuild_failed code=\((error as NSError).code)")
            shutdownKeyboardSession(message: "麦克风已停止，请重新开始听写。")
            return false
        }
    }

    private func updateKeyboardSession() -> Bool {
        guard isKeepAliveArmed || keyboardCapture != nil else { return false }
        let now = Date.now
        if keyboardCapture == nil, keyboardProcessing == nil,
           let keepAliveExpiresAt, now >= keepAliveExpiresAt {
            Diagnostics.record("app_kb_keepalive_expired")
            shutdownKeyboardSession()
            return false
        }

        let shouldShutdown = settings.store.inPlaceShutdownRequested(since: keyboardSessionArmedAt)
        guard ensureKeyboardEngine(allowRecovery: !shouldShutdown) else { return false }
        // A Stop sent before switching keyboards must still hand off the finished audio.
        if let command = settings.store.inPlaceCommand(),
           command.id != lastKeyboardCommandID,
           command.isFresh(at: now),
           !shouldShutdown || command.kind == .stop {
            if command.kind == .shutdown, command.createdAt >= keyboardSessionArmedAt {
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_shutdown")
                shutdownKeyboardSession()
                return false
            }
            if let launch = keyboardCapture, command.requestID == launch.id {
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_cmd id=\(launch.id.uuidString.prefix(8)) kind=\(command.kind.rawValue)")
                handleKeyboardCommand(command, launch: launch, at: now)
            } else if keyboardCapture == nil, keyboardProcessing == nil, command.kind == .start,
                      let launch = settings.store.inPlaceLaunch(),
                      launch.id == command.requestID, launch.isFresh(at: now),
                      launch.action == .dictate || launch.action == .translate,
                      settings.store.inPlaceResponse()?.requestID != launch.id {
                // Warm-start: zero-switch dictation directly on the already-armed background engine!
                lastKeyboardCommandID = command.id
                Diagnostics.record("app_kb_warm_start id=\(launch.id.uuidString.prefix(8)) action=\(launch.action.rawValue)")
                startWarmKeyboardRecording(launch, at: now)
            }
        }

        if shouldShutdown {
            Diagnostics.record("app_kb_shutdown")
            shutdownKeyboardSession()
            return false
        }

        guard isKeepAliveArmed || keyboardCapture != nil else { return false }

        if let launch = keyboardCapture {
            if !keyboardReadyPublished, UIApplication.shared.applicationState == .background,
               let deadline = keyboardSessionExpiresAt, now < deadline {
                publishKeyboardResponse(.ready, for: launch)
                keyboardReadyPublished = true
                Diagnostics.record("app_kb_ready id=\(launch.id.uuidString.prefix(8)) via=poll")
            }
            if let started = keyboardRecordingStarted {
                if now.timeIntervalSince(started) >= IOSRecording.maxDuration {
                    finishKeyboardRecording(launch)
                }
            } else if let deadline = keyboardSessionExpiresAt, deadline <= now {
                Diagnostics.record("app_kb_timeout id=\(launch.id.uuidString.prefix(8)) ready=\(keyboardReadyPublished)")
                if settings.voiceKeepAliveDuration != .off {
                    publishKeyboardResponse(.failed, for: launch, message: "未及时回到原输入框。")
                    clearActiveKeyboardRequest()
                    extendKeepAlive(duration: settings.voiceKeepAliveDuration)
                } else {
                    shutdownKeyboardSession(message: "未及时回到原输入框，麦克风已关闭。")
                }
            }
        }

        if isKeepAliveArmed {
            publishSessionStatus(armed: true)
        }
        return isKeepAliveArmed || keyboardCapture != nil
    }

    private func startWarmKeyboardRecording(_ launch: InPlaceVoice.Launch, at now: Date) {
        do {
            try backgroundRecording.begin()
            keyboardCapture = launch
            keyboardReadyPublished = true
            keyboardRecordingStarted = now
            keyboardSessionExpiresAt = now.addingTimeInterval(IOSRecording.maxDuration)
            if settings.voiceKeepAliveDuration != .off {
                keepAliveExpiresAt = now.addingTimeInterval(max(IOSRecording.maxDuration, settings.voiceKeepAliveDuration.interval))
                publishSessionStatus(armed: true, force: true)
            }
            publishKeyboardResponse(.recording, for: launch)
        } catch {
            Diagnostics.record("app_kb_warm_start_failed id=\(launch.id.uuidString.prefix(8))")
            publishKeyboardResponse(.failed, for: launch, message: error.localizedDescription)
            shutdownKeyboardSession()
        }
    }

    private func handleKeyboardCommand(_ command: InPlaceVoice.Command, launch: InPlaceVoice.Launch, at now: Date) {
        switch command.kind {
        case .start:
            guard keyboardReadyPublished, keyboardRecordingStarted == nil,
                  let deadline = keyboardSessionExpiresAt, now < deadline else { return }
            do {
                try backgroundRecording.begin()
                keyboardRecordingStarted = now
                keyboardSessionExpiresAt = now.addingTimeInterval(IOSRecording.maxDuration)
                if settings.voiceKeepAliveDuration != .off {
                    keepAliveExpiresAt = now.addingTimeInterval(max(IOSRecording.maxDuration, settings.voiceKeepAliveDuration.interval))
                    publishSessionStatus(armed: true, force: true)
                }
                publishKeyboardResponse(.recording, for: launch)
            } catch {
                shutdownKeyboardSession(message: error.localizedDescription)
            }
        case .stop:
            guard keyboardRecordingStarted != nil else { return }
            finishKeyboardRecording(launch, at: command.hostTime)
        case .cancel:
            if keyboardRecordingStarted != nil {
                let timing = VoiceTiming(action: launch.action, session: String(launch.id.uuidString.prefix(8)))
                defer { timing.log(textAt: nil) }
                do {
                    let audio = try backgroundRecording.finish(at: command.hostTime)
                    _ = try settings.recordings.begin(audio, request: keyboardRequest(launch))
                    settings.reloadRecordings()
                } catch {
                    Diagnostics.record("ios_history pending_recording_unavailable")
                }
            }
            backgroundRecording.discardPending()
            publishKeyboardResponse(.failed, for: launch, message: "听写已取消。")
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession()
            }
        case .shutdown:
            shutdownKeyboardSession()
        }
    }

    private func finishKeyboardRecording(_ launch: InPlaceVoice.Launch, at hostTime: UInt64 = mach_absolute_time()) {
        let timing = VoiceTiming(action: launch.action, session: String(launch.id.uuidString.prefix(8)))
        let task = UIApplication.shared.beginBackgroundTask(withName: "Finish keyboard dictation") { [weak self] in
            Task { @MainActor in
                guard let self, self.keyboardProcessing?.request.id == launch.id else { return }
                self.cancelRecording(message: "后台转写超时，请在声落中重试。")
            }
        }
        keyboardProcessing = (launch, task)
        do {
            settings.reloadFromStore()
            let request = keyboardRequest(launch)
            let audio = try backgroundRecording.finish(at: hostTime)
            let entry = try settings.recordings.begin(audio, request: request)
            settings.reloadRecordings()
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession()
            }
            publishKeyboardResponse(.processing, for: launch)
            runPipeline(entry, timing: timing, keyboardLaunch: launch)
        } catch {
            timing.log(textAt: nil)
            endKeyboardProcessing(id: launch.id)
            publishKeyboardResponse(.failed, for: launch, message: error.localizedDescription)
            clearActiveKeyboardRequest()
            if settings.voiceKeepAliveDuration != .off, backgroundRecording.isRunning {
                extendKeepAlive(duration: settings.voiceKeepAliveDuration)
            } else {
                shutdownKeyboardSession(message: error.localizedDescription)
            }
        }
    }

    private func keyboardRequest(_ launch: InPlaceVoice.Launch) -> VoiceRequest {
        VoiceRequest(action: launch.action, smart: false, language: launch.language,
                     languageHint: settings.sourceLanguage, style: settings.textStyle(), selection: nil, readOnly: false)
    }

    func endKeyboardProcessing(id: UUID) {
        guard let processing = keyboardProcessing, processing.request.id == id else { return }
        keyboardProcessing = nil
        if processing.task != .invalid {
            UIApplication.shared.endBackgroundTask(processing.task)
        }
    }

    func publishKeyboardResponse(_ state: InPlaceVoice.Response.State, for launch: InPlaceVoice.Launch,
                                 message: String? = nil) {
        let response = InPlaceVoice.Response(requestID: launch.id, state: state, message: message, updatedAt: .now)
        do {
            try settings.store.setInPlaceResponse(response)
        } catch {
            Diagnostics.record("in_place_voice_response_failed state=\(state.rawValue)")
        }
    }
}
