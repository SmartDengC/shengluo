import Foundation

enum TranslationLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case english, chinese, japanese, korean, french, german, spanish

    var id: Self { self }

    var title: String {
        switch self {
        case .english: "英文"
        case .chinese: "中文"
        case .japanese: "日文"
        case .korean: "韩文"
        case .french: "法文"
        case .german: "德文"
        case .spanish: "西班牙文"
        }
    }

    var asrCode: String {
        switch self {
        case .english: "en"
        case .chinese: "zh"
        case .japanese: "ja"
        case .korean: "ko"
        case .french: "fr"
        case .german: "de"
        case .spanish: "es"
        }
    }
}

enum AppTone: Codable, Equatable, Sendable {
    case formal, casual, concise, detailed, custom(String)

    var instruction: String {
        switch self {
        case .formal: "措辞正式、礼貌，适合商务沟通。"
        case .casual: "用自然随和的措辞。"
        case .concise: "简洁直接，保留必要细节。"
        case .detailed: "表达完整清楚，保留已有细节。"
        case .custom(let text): text
        }
    }

    static let defaults: [String: Self] = [
        "com.apple.mail": .formal, "com.tencent.xinWeChat": .casual, "com.apple.Notes": .concise
    ]
}

struct TextStyle: Codable, Equatable, Sendable {
    var tone: AppTone? = nil
    var description = ""
    var chinese = "简体中文"
    var english = "美式英语"

    func target(_ language: TranslationLanguage) -> String {
        switch language {
        case .chinese: chinese
        case .english: english
        default: language.title
        }
    }
}

struct VoiceRequest: Codable, Sendable {
    let action: VoiceAction
    let smart: Bool
    var language: TranslationLanguage
    let languageHint: TranslationLanguage?
    let style: TextStyle
    let selection: String?
    let readOnly: Bool

    var translationSpeechLanguage: String? {
        guard action == .translate else { return nil }
        switch language {
        case .english: return style.english == "英式英语" ? "en-GB" : "en-US"
        case .chinese: return style.chinese == "繁體中文" ? "zh-TW" : "zh-CN"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .spanish: return "es-ES"
        }
    }
}

enum VoiceSearch {
    static func url(for transcript: String) -> URL? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let command = text.wholeMatch(of: /(?i)(搜索|搜一下|search\s+)(.+)/) else { return nil }
        var query = command.2.trimmingCharacters(in: .whitespacesAndNewlines)
        var site = "www.google.com"
        var path = "/search"
        var parameter = "q"
        if let video = query.wholeMatch(of: /(?i)youtube(?:\s+|[：:]\s*)(.+)/) {
            site = "www.youtube.com"
            path = "/results"
            parameter = "search_query"
            query = String(video.1)
        }
        guard !query.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = site
        components.path = path
        components.queryItems = [URLQueryItem(name: parameter, value: query)]
        return components.url
    }
}
