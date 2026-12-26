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
    case service(Int), missingPrompts

    var errorDescription: String? {
        switch self {
        case .missingPrompts: "应用的提示词资源缺失，请重新构建。"
        case .setup: "请在设置中填写北京地域的业务空间 ID 和 API Key。"
        case .microphone: "请在设置中授予麦克风权限。"
        case .recording: "录音中断或输入设备不可用。"
        case .emptyAudio: "未录到可用音频，请重新开始。"
        case .oversizedAudio: "音频超出百炼请求大小限制，请缩短录音。"
        case .emptyResponse: "未得到可用文字。"
        case .invalidResponse: "百炼返回了无法读取的结果。"
        case .service(401), .service(403): "百炼拒绝访问，请检查 API Key、业务空间及模型权限。"
        case .service(429): "百炼请求达到频率或额度限制，请稍后重试。"
        case .service(let status): "百炼请求失败（HTTP \(status)）。"
        }
    }
}

struct Bailian: Sendable {
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private let endpoint: URL
    private let apiKey: String
    private let prompts: PromptLibrary
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let rateLimitDelay: Duration
    private let log: @Sendable (String) -> Void

    static func endpoint(for workspace: String) -> URL? {
        if workspace.contains(".") {
            return URL(string: "https://\(workspace)/compatible-mode/v1/chat/completions")
        }
        guard workspace.wholeMatch(of: /[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/) != nil else {
            return nil
        }
        return URL(string: "https://\(workspace).cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
    }

    init(workspace: String, apiKey: String, rateLimitDelay: Duration = .seconds(2),
         log: @escaping @Sendable (String) -> Void = Diagnostics.record,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
             try await Self.session.data(for: $0)
         }) throws {
        guard let endpoint = Self.endpoint(for: workspace), !apiKey.isEmpty else { throw VoiceError.setup }
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.rateLimitDelay = rateLimitDelay
        self.transport = transport
        self.log = log
        self.prompts = try PromptLibrary()
    }

    func transcribe(_ audio: Data, terms: [String], languageHint: TranslationLanguage? = nil) async throws -> String {
        let encoded = audio.base64EncodedString()
        guard encoded.utf8.count < 9_900_000 else { throw VoiceError.oversizedAudio }
        var messages: [[String: Any]] = []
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
            "model": "qwen3-asr-flash", "messages": messages, "asr_options": options
        ])
    }

    func dictationText(_ transcript: String, style: TextStyle, smart: Bool) async throws -> String {
        guard smart else { return transcript }
        return try await generate(prompts.render(.polish, style: style), transcript)
    }

    func translate(_ transcript: String, to language: TranslationLanguage, style: TextStyle) async throws -> String {
        try await generate(prompts.render(.translate, style: style, target: language), transcript)
    }

    func rewrite(_ selection: String, instruction: String, style: TextStyle, readOnly: Bool) async throws -> String {
        let input = try JSONEncoder().encode(["selection": selection, "instruction": instruction])
        let template: PromptLibrary.Template = readOnly ? .readSelection : .rewrite
        return try await generate(prompts.render(template, style: style), String(decoding: input, as: UTF8.self))
    }

    func ask(_ question: String, style: TextStyle) async throws -> String {
        try await generate(prompts.render(.ask, style: style), question)
    }

    func checkConnection() async throws {
        _ = try await generate("回复 OK。", "检查连接", maxTokens: 32)
    }

    private func generate(_ prompt: String, _ input: String, maxTokens: Int = 8192) async throws -> String {
        try await complete([
            "model": "qwen-flash",
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": input]],
            "max_tokens": maxTokens
        ])
    }

    private func complete(_ payload: [String: Any]) async throws -> String {
        var payload = payload
        payload["stream"] = false
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let model = payload["model"] as? String ?? "unknown"
        let first = try await send(request, model: model)
        let data: Data
        if first.status == 429 {
            try await Task.sleep(for: rateLimitDelay)
            let second = try await send(request, model: model)
            guard (200..<300).contains(second.status) else {
                log("api_error status=\(second.status) body=\(String(decoding: second.data, as: UTF8.self))")
                throw VoiceError.service(second.status)
            }
            data = second.data
        } else {
            guard (200..<300).contains(first.status) else {
                log("api_error status=\(first.status) body=\(String(decoding: first.data, as: UTF8.self))")
                throw VoiceError.service(first.status)
            }
            data = first.data
        }
        guard let decoded = try? JSONDecoder().decode(Completion.self, from: data),
              let choice = decoded.choices.first,
              choice.finishReason != "length" else { throw VoiceError.invalidResponse }
        guard let content = choice.message.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VoiceError.emptyResponse
        }
        return content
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

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
