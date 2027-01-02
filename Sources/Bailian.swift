import Foundation

enum VoiceAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case dictate, translate, rewrite, ask

    var id: Self { self }

    var title: String {
        switch self {
        case .dictate: "听写"
        case .translate: "翻译"
        case .rewrite: "选区改写"
        case .ask: "语音问答"
        }
    }
}

enum VoiceError: LocalizedError {
    case setup, microphone, recording, emptyAudio, oversizedAudio, emptyResponse, invalidResponse
    case audioDownload
    case service(Int), missingPrompts, segmentLimit

    var errorDescription: String? {
        switch self {
        case .segmentLimit: "原始转写的分段或整理结果超出处理限制。"
        case .missingPrompts: "应用的提示词资源缺失，请重新构建。"
        case .setup: "请在设置中填写北京地域的业务空间 ID 和 API Key。"
        case .microphone: "请在设置中授予麦克风权限。"
        case .recording: "录音中断或输入设备不可用。"
        case .emptyAudio: "未录到可用音频，请重新开始。"
        case .oversizedAudio: "音频超出百炼请求大小限制，请缩短录音。"
        case .emptyResponse: "未得到可用文字。"
        case .invalidResponse: "百炼返回了无法读取的结果。"
        case .audioDownload: "百炼语音已生成，但音频下载失败。"
        case .service(401), .service(403): "百炼拒绝访问，请检查 API Key、业务空间及模型权限。"
        case .service(429): "百炼请求达到频率或额度限制，请稍后重试。"
        case .service(let status): "百炼请求失败（HTTP \(status)）。"
        }
    }
}

struct Bailian: Sendable {
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    static let textModel = "qwen-flash"
    static let asrModel = "qwen3-asr-flash"
    static let speechModel = "qwen-audio-3.1-tts-flash"
    static let requestTimeout: TimeInterval = 90
    static let maxAudioBase64Bytes = 9_899_999
    static let maxAudioDownloadBytes = 32 * 1024 * 1024

    struct SpeechVoice: Equatable, Sendable {
        let id: String
        let languageHint: String?
    }

    private let endpoint: URL
    private let ttsEndpoint: URL
    private let apiKey: String
    private let prompts: PromptLibrary
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let download: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let rateLimitDelay: Duration
    private let log: @Sendable (String) -> Void

    private static func host(for workspace: String) -> String? {
        let trimmed = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(".") {
            let lowered = trimmed.lowercased()
            // Restrict custom Bailian hostnames to valid *.aliyuncs.com FQDNs without userinfo, ports, paths, or queries.
            guard lowered.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\.aliyuncs\.com/) != nil else {
                return nil
            }
            return lowered
        }
        guard trimmed.wholeMatch(of: /[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/) != nil else {
            return nil
        }
        return "\(trimmed).cn-beijing.maas.aliyuncs.com"
    }

    static func endpoint(for workspace: String) -> URL? {
        host(for: workspace).flatMap { URL(string: "https://\($0)/compatible-mode/v1/chat/completions") }
    }

    static func ttsEndpoint(for workspace: String) -> URL? {
        host(for: workspace).flatMap { URL(string: "https://\($0)/api/v1/services/audio/tts/SpeechSynthesizer") }
    }

    static func speechVoice(for language: String) -> SpeechVoice {
        let parts = language.split(separator: "-")
        let code = parts.first.map(String.init)?.lowercased() ?? language.lowercased()
        let region = parts.dropFirst().first.map { String($0).uppercased() }
        switch code {
        case "en":
            return SpeechVoice(id: region == "GB" ? "Emily_v3.1" : "Abby_v3.1", languageHint: nil)
        case "zh":
            return SpeechVoice(id: "longanlingxin_v3.1", languageHint: nil)
        case "ja":
            return SpeechVoice(id: "longanfengyue_v3.1", languageHint: "ja")
        case "ko":
            return SpeechVoice(id: "longanhuan_v3.1", languageHint: "ko")
        case "fr":
            return SpeechVoice(id: "longanlingxin_v3.1", languageHint: "fr")
        case "de":
            return SpeechVoice(id: "xunanchuan_v3.1", languageHint: "de")
        case "es":
            return SpeechVoice(id: "longanlingxin_v3.1", languageHint: "es")
        default:
            return SpeechVoice(id: "longanlingxin_v3.1", languageHint: code.isEmpty ? nil : code)
        }
    }

    init(workspace: String, apiKey: String, rateLimitDelay: Duration = .seconds(2),
         log: @escaping @Sendable (String) -> Void = Diagnostics.record,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
             try await Self.session.data(for: $0)
         },
         download: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
             try await Self.downloadAudio($0)
         }) throws {
        guard let endpoint = Self.endpoint(for: workspace),
              let ttsEndpoint = Self.ttsEndpoint(for: workspace),
              !apiKey.isEmpty else { throw VoiceError.setup }
        self.endpoint = endpoint
        self.ttsEndpoint = ttsEndpoint
        self.apiKey = apiKey
        self.rateLimitDelay = rateLimitDelay
        self.transport = transport
        self.download = download
        self.log = log
        self.prompts = try PromptLibrary()
    }

    #if os(macOS)
    static func realtimeEndpoint(for workspace: String) -> URL? {
        realtimeEndpoint(host: host(for: workspace))
    }

    private static func realtimeEndpoint(host: String?) -> URL? {
        guard let host = host?.lowercased(),
              host.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.cn-beijing\.maas\.aliyuncs\.com/) != nil else {
            return nil
        }
        return URL(string: "wss://\(host)/api-ws/v1/inference")
    }

    func startRealtime(terms: [String], languageHint: TranslationLanguage?) -> RealtimeRecognition? {
        guard let url = Self.realtimeEndpoint(host: endpoint.host) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        let socket = Self.session.webSocketTask(with: request)
        socket.maximumMessageSize = 1_048_576
        socket.resume()
        return RealtimeRecognition(socket: socket, terms: terms, languageHint: languageHint)
    }
    #endif

    func transcribe(_ audio: Data, terms: [String], languageHint: TranslationLanguage? = nil,
                    requireFinal: Bool = false) async throws -> String {
        guard audio.count <= Self.maxAudioBase64Bytes / 4 * 3 else { throw VoiceError.oversizedAudio }
        let encoded = audio.base64EncodedString()
        var messages: [[String: Any]] = []
        let terms = DictionaryTerms.recognitionTerms(terms)
        if !terms.isEmpty {
            messages.append(["role": "system", "content": "实体词表（人名、项目名和术语）：" + terms.joined(separator: "、")])
        }
        messages.append([
            "role": "user",
            "content": [[
                "type": "input_audio",
                "input_audio": ["data": "data:audio/wav;base64," + encoded]
            ]]
        ])
        var options: [String: Any] = ["enable_itn": false]
        if let languageHint { options["language"] = languageHint.asrCode }
        return try await complete([
            "model": Self.asrModel, "messages": messages, "asr_options": options
        ], requireFinal: requireFinal)
    }

    static func shouldPolish(_ transcript: String, smart: Bool, manualRetry: Bool = false) -> Bool {
        guard smart else { return false }
        if manualRetry { return true }
        let words = transcript.filter { !$0.isWhitespace && !$0.isPunctuation }
        return words.count > 4 || words.range(of: #"^\p{Han}+$"#, options: .regularExpression) == nil
    }

    func dictationText(_ transcript: String, style: TextStyle, smart: Bool, terms: [String] = [],
                       manualRetry: Bool = false) async throws -> String {
        guard Self.shouldPolish(transcript, smart: smart, manualRetry: manualRetry) else { return transcript }
        return try await generate(DictionaryTerms.prompt(prompts.render(.polish, style: style), terms: terms), transcript)
    }

    #if os(macOS)
    func polishLongDictation(_ transcript: String, style: TextStyle, terms: [String]) async throws -> String {
        let prompt = DictionaryTerms.prompt(prompts.renderPolishSegment(style: style), terms: terms)
        return try await LongDictation.polish(transcript) { segment in
            var input = ["original": segment.original]
            if !segment.previousTail.isEmpty { input["previous_original_tail"] = segment.previousTail }
            let data = try JSONEncoder().encode(input)
            return try await generate(prompt, String(decoding: data, as: UTF8.self), requireFinal: true)
        }
    }
    #endif

    func translate(_ transcript: String, to language: TranslationLanguage, style: TextStyle,
                   terms: [String] = []) async throws -> String {
        let prompt = prompts.render(.translate, style: style, target: language)
        return try await generate(DictionaryTerms.prompt(prompt, terms: terms), transcript)
    }

    func rewrite(_ selection: String, instruction: String, style: TextStyle, readOnly: Bool,
                 terms: [String] = []) async throws -> String {
        let input = try JSONEncoder().encode(["selection": selection, "instruction": instruction])
        let template: PromptLibrary.Template = readOnly ? .readSelection : .rewrite
        return try await generate(DictionaryTerms.prompt(prompts.render(template, style: style), terms: terms),
                                  String(decoding: input, as: UTF8.self))
    }

    func ask(_ question: String, style: TextStyle) async throws -> String {
        try await generate(prompts.render(.ask, style: style), question)
    }

    func lookup(_ text: String, to language: TranslationLanguage, style: TextStyle,
                terms: [String] = []) async throws -> TextLookup {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw VoiceError.emptyResponse }
        let prompt = DictionaryTerms.prompt(prompts.render(.lookup, style: style, target: language), terms: terms)
        return try TextLookup.parse(try await generate(prompt, input))
    }

    func optimize(_ text: String, target: HistoryOptimizeTarget, style: TextStyle,
                  terms: [String] = [], sourceLanguage: String? = nil) async throws -> HistoryOptimization {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw VoiceError.emptyResponse }
        let base = prompts.render(.optimize, style: style, goal: target.goal(style: style))
        var prompt = DictionaryTerms.prompt(base, terms: terms)
        if let sourceLanguage, !sourceLanguage.isEmpty {
            prompt += "\n原文语种提示：\(sourceLanguage)"
        }
        return try HistoryOptimization.parse(try await generate(prompt, input))
    }

    func checkConnection() async throws {
        _ = try await generate("回复 OK。", "检查连接", maxTokens: 32)
    }

    func synthesize(_ text: String, language: String) async throws -> Data {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VoiceError.emptyResponse }
        let voice = Self.speechVoice(for: language)
        var input: [String: Any] = [
            "text": text,
            "voice": voice.id,
            "format": "wav",
            "sample_rate": 24_000
        ]
        if let hint = voice.languageHint {
            input["language_hints"] = [hint]
        }
        let data = try await post(["model": Self.speechModel, "input": input], url: ttsEndpoint,
                                  model: Self.speechModel, sse: true)
        let parsed = Self.speechAudio(from: data)
        if let bytes = parsed.bytes, !bytes.isEmpty { return bytes }
        guard let url = parsed.url else { throw VoiceError.invalidResponse }
        return try await fetchAudio(Self.secureDownloadURL(url))
    }

    static func secureDownloadURL(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = "https"
        return components.url ?? url
    }

    static func speechAudio(from data: Data) -> (bytes: Data?, url: URL?) {
        if let decoded = try? JSONDecoder().decode(Speech.self, from: data) {
            return (decoded.output.audio.decodedData, decoded.output.audio.parsedURL)
        }
        var chunks: [Data] = []
        var url: URL?
        for payload in ssePayloads(in: data) {
            guard let decoded = try? JSONDecoder().decode(Speech.self, from: payload) else { continue }
            if let part = decoded.output.audio.decodedData, !part.isEmpty { chunks.append(part) }
            if let parsed = decoded.output.audio.parsedURL { url = parsed }
        }
        let bytes = chunks.isEmpty ? nil : chunks.reduce(into: Data()) { $0.append($1) }
        return (bytes, url)
    }

    private func generate(_ prompt: String, _ input: String, maxTokens: Int = 8192,
                          requireFinal: Bool = false) async throws -> String {
        try await complete([
            "model": Self.textModel,
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": input]],
            "max_tokens": maxTokens
        ], requireFinal: requireFinal)
    }

    private func complete(_ payload: [String: Any], requireFinal: Bool = false) async throws -> String {
        var payload = payload
        payload["stream"] = false
        let model = payload["model"] as? String ?? "unknown"
        let data = try await post(payload, url: endpoint, model: model)
        guard let decoded = try? JSONDecoder().decode(Completion.self, from: data),
              let choice = decoded.choices.first,
              choice.finishReason != "length",
              !requireFinal || choice.finishReason == "stop" else { throw VoiceError.invalidResponse }
        guard let content = choice.message.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VoiceError.emptyResponse
        }
        return content
    }

    private func fetchAudio(_ url: URL) async throws -> Data {
        guard Self.isAudioURL(url) else { throw VoiceError.audioDownload }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "GET"
        let start = ContinuousClock.now
        do {
            let (audio, response) = try await download(request)
            guard let response = response as? HTTPURLResponse else { throw VoiceError.audioDownload }
            log("api model=\(Self.speechModel) download status=\(response.statusCode) scheme=\(url.scheme ?? "") host=\(url.host ?? "") duration=\(start.duration(to: .now))")
            guard (200..<300).contains(response.statusCode),
                  !audio.isEmpty,
                  audio.count <= Self.maxAudioDownloadBytes else { throw VoiceError.audioDownload }
            return audio
        } catch let error as VoiceError {
            throw error
        } catch {
            try Task.checkCancellation()
            let ns = error as NSError
            log("api model=\(Self.speechModel) download_failure scheme=\(url.scheme ?? "") host=\(url.host ?? "") domain=\(ns.domain) code=\(ns.code) duration=\(start.duration(to: .now))")
            throw VoiceError.audioDownload
        }
    }

    private func post(_ payload: [String: Any], url: URL, model: String, sse: Bool = false) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if sse { request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE") }
        let body = try JSONSerialization.data(withJSONObject: payload,
                                              options: model == Self.asrModel ? [.withoutEscapingSlashes] : [])
        if model == Self.asrModel, body.count > 10_000_000 { throw VoiceError.oversizedAudio }
        request.httpBody = body
        let first = try await send(request, model: model)
        if first.status == 429 {
            try await Task.sleep(for: rateLimitDelay)
            let second = try await send(request, model: model)
            return try verifiedBody(from: second)
        }
        return try verifiedBody(from: first)
    }

    private func verifiedBody(from response: (data: Data, status: Int)) throws -> Data {
        guard (200..<300).contains(response.status) else {
            let code = Self.sanitizedErrorCode(from: response.data)
            let suffix = code.map { " code=\($0)" } ?? ""
            log("api_error status=\(response.status)\(suffix)")
            throw VoiceError.service(response.status)
        }
        return response.data
    }

    static func sanitizedErrorCode(from data: Data) -> String? {
        struct Envelope: Decodable {
            struct Detail: Decodable { let code: String? }
            let code: String?
            let error: Detail?
        }
        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data),
              let raw = (decoded.error?.code ?? decoded.code)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let safe = raw.prefix(64).filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") }
        return safe.isEmpty ? nil : String(safe)
    }

    private func send(_ request: URLRequest, model: String) async throws -> (data: Data, status: Int) {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        do {
            let (data, response) = try await transport(request)
            guard let response = response as? HTTPURLResponse else { throw VoiceError.invalidResponse }
            log("api model=\(model) status=\(response.statusCode) duration=\(start.duration(to: .now))")
            return (data, response.statusCode)
        } catch {
            if !Task.isCancelled {
                log("api model=\(model) transport_failure duration=\(start.duration(to: .now))")
            }
            throw error
        }
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        let choices: [Choice]
    }

    private struct Speech: Decodable {
        struct Output: Decodable {
            struct Audio: Decodable {
                let url: String?
                let data: String?

                var decodedData: Data? {
                    guard let data, !data.isEmpty else { return nil }
                    return Data(base64Encoded: data)
                }

                var parsedURL: URL? {
                    guard let url, !url.isEmpty else { return nil }
                    return URL(string: url)
                }
            }
            let audio: Audio
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case audio
                case finishReason = "finish_reason"
            }
        }
        let output: Output
    }

    private static func ssePayloads(in data: Data) -> [Data] {
        String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .compactMap { block in
                let json = block.split(separator: "\n", omittingEmptySubsequences: false)
                    .compactMap { line -> String? in
                        guard line.hasPrefix("data:") else { return nil }
                        let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        return value.isEmpty ? nil : value
                    }
                    .joined()
                return json.isEmpty ? nil : Data(json.utf8)
            }
    }

    static func downloadAudio(
        _ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral
    ) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let (results, continuation) = AsyncThrowingStream<(Data, URLResponse), Error>.makeStream()
        let delegate = AudioDownload(continuation: continuation)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            task.resume()
            var iterator = results.makeAsyncIterator()
            let result = try await iterator.next()
            try Task.checkCancellation()
            guard let result else { throw VoiceError.audioDownload }
            return result
        } onCancel: {
            task.cancel()
        }
    }

    private static func isAudioURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil
    }

    static func audioRedirectRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, isAudioURL(url) else { return nil }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        return sanitized
    }

    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private final class AudioDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let continuation: AsyncThrowingStream<(Data, URLResponse), Error>.Continuation
        // URLSession delivers callbacks on its serial delegate queue.
        private var response: HTTPURLResponse?
        private var audio = Data()
        private var rejected = false

        init(continuation: AsyncThrowingStream<(Data, URLResponse), Error>.Continuation) {
            self.continuation = continuation
        }

        func urlSession(
            _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(Bailian.audioRedirectRequest(request))
        }

        func urlSession(
            _: URLSession, dataTask _: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let response = response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode),
                  !Self.exceedsAudioLimit(response) else {
                rejected = true
                completionHandler(.cancel)
                return
            }
            self.response = response
            completionHandler(.allow)
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !rejected else { return }
            guard data.count <= Bailian.maxAudioDownloadBytes - audio.count else {
                rejected = true
                dataTask.cancel()
                audio = Data()
                return
            }
            audio.append(data)
        }

        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
            if rejected {
                continuation.finish(throwing: VoiceError.audioDownload)
            } else if let error {
                continuation.finish(throwing: error)
            } else if let response {
                continuation.yield((audio, response))
                continuation.finish()
            } else {
                continuation.finish(throwing: VoiceError.audioDownload)
            }
        }

        private static func exceedsAudioLimit(_ response: HTTPURLResponse) -> Bool {
            let limit = Bailian.maxAudioDownloadBytes
            if response.expectedContentLength > Int64(limit) { return true }
            guard let length = response.value(forHTTPHeaderField: "Content-Length")?
                .trimmingCharacters(in: .whitespaces),
                !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
            guard let bytes = Int(length) else { return true }
            return bytes > limit
        }
    }
}
