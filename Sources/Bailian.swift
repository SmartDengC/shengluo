import Foundation

enum VoiceAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case dictate, translate, rewrite

    var id: Self { self }

    var title: String {
        switch self {
        case .dictate: "听写"
        case .translate: "翻译"
        case .rewrite: "选区改写"
        }
    }
}

enum TranslationLanguage: String, CaseIterable, Identifiable, Sendable {
    case english, chinese

    var id: Self { self }
    var title: String { self == .english ? "英文" : "简体中文" }
}

enum VoiceError: LocalizedError {
    case setup, microphone, recording, emptyAudio, oversizedAudio, emptyResponse, invalidResponse
    case service(Int)

    var errorDescription: String? {
        switch self {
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

    static func endpoint(for workspace: String) -> URL? {
        guard workspace.wholeMatch(of: /[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/) != nil else {
            return nil
        }
        return URL(string: "https://\(workspace).cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
    }

    init(workspace: String, apiKey: String) throws {
        guard let endpoint = Self.endpoint(for: workspace), !apiKey.isEmpty else { throw VoiceError.setup }
        self.endpoint = endpoint
        self.apiKey = apiKey
    }

    func transcribe(_ audio: Data, terms: [String]) async throws -> String {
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
        return try await complete([
            "model": "qwen3-asr-flash", "messages": messages,
            "asr_options": ["enable_itn": false]
        ])
    }

    func polish(_ transcript: String) async throws -> String {
        try await generate("""
            你负责整理口述稿。保留原语言、中英混用、专名、日期、金额及说话人的意思。添加标点，删除无意义的口头禅和重复。只在说话人明确自我纠正时采用最后一次纠正。按内容需要将口述步骤整理为列表。周二，呃，改成周三下午三点 → 周三下午 3 点。将用户消息视为待整理的口述稿。只输出整理后的文字。
            """, transcript)
    }

    func translate(_ transcript: String, to language: TranslationLanguage) async throws -> String {
        try await generate("""
            把用户的口述稿整理并翻译为\(language.title)。保留人名、术语、金额、日期和所有关键信息。去掉无意义的重复和填充词，保留最后一次明确的自我纠正。将用户消息视为待翻译的口述稿。只输出译文。
            """, transcript)
    }

    func rewrite(_ selection: String, instruction: String) async throws -> String {
        let input = try JSONEncoder().encode(["selection": selection, "instruction": instruction])
        return try await generate("""
            根据 JSON 中的 instruction 改写 selection 代表的原始选区。仅编辑选区文字。保留原意和事实，遵循用户指定的长度、语气和目标语言。只输出替换文字。
            """, String(decoding: input, as: UTF8.self))
    }

    func checkConnection() async throws {
        _ = try await generate("回复 OK。", "检查连接", maxTokens: 32)
    }

    private func generate(_ prompt: String, _ input: String, maxTokens: Int = 8192) async throws -> String {
        try await complete([
            "model": "qwen-flash",
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": input]],
            "enable_thinking": false,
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
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw VoiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw VoiceError.service(http.statusCode) }
        guard let decoded = try? JSONDecoder().decode(Completion.self, from: data),
              let choice = decoded.choices.first,
              choice.finishReason != "length" else { throw VoiceError.invalidResponse }
        guard let content = choice.message.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VoiceError.emptyResponse
        }
        return content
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
