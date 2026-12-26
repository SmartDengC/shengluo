import WebKit

@MainActor
final class KeyboardMicrophone: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let recordingLimit = 60

    private static let origin = URL(string: "https://shengluo-keyboard.invalid/")!
    private static let interruptionMessage = "microphoneInterrupted"
    private var webView: WKWebView?
    private var pageReady = false
    private var heartbeat: Task<Void, Never>?
    var onInterruption: (() -> Void)?

    func start(in container: UIView) async throws {
        guard webView == nil, container.window != nil,
              let resource = Bundle.main.url(forResource: "KeyboardMicrophone", withExtension: "html") else {
            throw VoiceError.recording
        }
        let html = try String(contentsOf: resource, encoding: .utf8)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(InterruptionHandler { [weak self] sender in
            guard let self, self.webView === sender else { return }
            self.onInterruption?()
        }, name: Self.interruptionMessage)

        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        page.alpha = 0.01
        page.isUserInteractionEnabled = false
        page.accessibilityElementsHidden = true
        page.navigationDelegate = self
        page.uiDelegate = self
        webView = page
        container.addSubview(page)
        page.loadHTMLString(html, baseURL: Self.origin)

        do {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(4)
            while !pageReady, webView === page, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard pageReady, webView === page else { throw VoiceError.recording }
            let result = try await page.callAsyncJavaScript("return await startCapture(limit)",
                arguments: ["limit": Self.recordingLimit], in: nil, contentWorld: .page) as? String
            try Task.checkCancellation()
            guard webView === page else { throw CancellationError() }
            guard result == "started" else {
                throw result == "permission" ? VoiceError.microphone : VoiceError.recording
            }

            heartbeat = Task { [weak self, weak page] in
                while !Task.isCancelled, let page, self?.webView === page {
                    do {
                        _ = try await page.callAsyncJavaScript("pulseCapture()", in: nil, contentWorld: .page)
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        if !Task.isCancelled { self?.onInterruption?() }
                        return
                    }
                }
            }
        } catch {
            if webView === page { discard() }
            throw error
        }
    }

    func finish() async throws -> Data {
        guard let page = webView else { throw VoiceError.emptyAudio }
        heartbeat?.cancel()
        defer { if webView === page { discard() } }
        guard let encoded = try await page.callAsyncJavaScript("return finishCapture()", in: nil, contentWorld: .page) as? String,
              let audio = Data(base64Encoded: encoded), audio.count > 44 else { throw VoiceError.emptyAudio }
        return audio
    }

    func discard() {
        heartbeat?.cancel()
        heartbeat = nil
        guard let page = webView else { return }
        webView = nil
        pageReady = false
        page.configuration.userContentController.removeScriptMessageHandler(forName: Self.interruptionMessage)
        page.navigationDelegate = nil
        page.uiDelegate = nil
        page.setMicrophoneCaptureState(.none, completionHandler: nil)
        page.stopLoading()
        page.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if self.webView === webView { pageReady = true }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if self.webView === webView { onInterruption?() }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let allowed = self.webView === webView && frame.isMainFrame && type == .microphone
            && origin.`protocol` == "https" && origin.host == Self.origin.host
        Diagnostics.record("kb_direct_media_permission allowed=\(allowed)")
        decisionHandler(allowed ? .grant : .deny)
    }

    @MainActor
    private final class InterruptionHandler: NSObject, WKScriptMessageHandler {
        let callback: (WKWebView?) -> Void

        init(callback: @escaping (WKWebView?) -> Void) {
            self.callback = callback
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.frameInfo.isMainFrame { callback(message.webView) }
        }
    }
}
