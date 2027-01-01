import Foundation
import XCTest
@testable import Shengluo

@MainActor
final class BailianTests: XCTestCase {
    func testExternalPromptsIncludeToneLanguageAndStyle() throws {
        let library = try PromptLibrary()
        let style = TextStyle(tone: .formal, description: "保留代码名称", chinese: "繁體中文", english: "英式英语")
        let translation = library.render(.translate, style: style, target: .english)
        XCTAssertTrue(translation.contains("英式英语"))
        XCTAssertTrue(translation.contains("正式"))
        XCTAssertTrue(translation.contains("保留代码名称"))
        XCTAssertFalse(translation.contains("{{target}}"))
        XCTAssertTrue(library.render(.polish, style: style).contains("繁體中文"))
        XCTAssertTrue(library.render(.readSelection, style: style).contains("只读资料"))
        let lookup = library.render(.lookup, style: style, target: .chinese)
        XCTAssertTrue(lookup.contains("繁體中文"))
        XCTAssertTrue(lookup.contains("正式"))
        XCTAssertFalse(lookup.contains("{{target}}"))
        XCTAssertTrue(library.render(.translate, style: style, target: .english).contains("只输出译文"))
    }

    private static let completion = Data(#"{"choices":[{"message":{"content":"结果"}}]}"#.utf8)

    func testVocabularyRoutingAcrossAllRequestedModels() async throws {
        let optimized = Data(#"{"choices":[{"message":{"content":"{\"text\":\"结果\"}"}}]}"#.utf8)
        let stub = Stub(statuses: [200, 200, 200, 200, 200, 200],
                        bodies: [Self.completion, Self.completion, Self.completion, Self.completion,
                                 Self.completion, optimized])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let terms = ["深落 -> 声落", "奥卡 => Orca", "K8S"]
        let style = TextStyle()
        let spoken = "试试声落的听写"
        _ = try await client.transcribe(Data([1]), terms: terms)
        _ = try await client.dictationText(spoken, style: style, smart: true, terms: terms)
        _ = try await client.translate(spoken, to: .english, style: style, terms: terms)
        _ = try await client.rewrite(spoken, instruction: "润色", style: style, readOnly: false, terms: terms)
        // The stub response is plain text. Even when lookup parsing rejects it, inspect the outgoing prompt.
        _ = try? await client.lookup(spoken, to: .english, style: style, terms: terms)
        _ = try await client.optimize(spoken, target: .original, style: style, terms: terms)
        let requests = await stub.requests
        let prompts = try requests.map { request in
            let messages = try XCTUnwrap(payload(request)["messages"] as? [[String: Any]])
            return try XCTUnwrap(messages.first?["content"] as? String)
        }
        XCTAssertEqual(prompts.count, 6)
        XCTAssertEqual(prompts.first, "实体词表（人名、项目名和术语）：声落、Orca、K8S")
        for prompt in prompts.dropFirst() {
            XCTAssertTrue(prompt.contains("深落 → 声落"))
            XCTAssertTrue(prompt.contains("奥卡 → Orca"))
            XCTAssertTrue(prompt.contains("K8S"))
        }
    }

    func testNumericGuidanceAndShortChineseBypass() async throws {
        let library = try PromptLibrary()
        let style = TextStyle()
        let polish = library.render(.polish, style: style)
        let translate = library.render(.translate, style: style, target: .english)
        for prompt in [polish, translate] {
            for instruction in ["数量", "数字串", "阿拉伯数字", "前导零", "精度", "单位", "范围", "惯用"] {
                XCTAssertTrue(prompt.contains(instruction), instruction)
            }
        }
        XCTAssertTrue(polish.contains("三心二意"))
        XCTAssertTrue(polish.contains("007"))
        XCTAssertTrue(translate.contains("三番五次"))
        XCTAssertTrue(translate.contains("1.20–1.40 g"))
        XCTAssertTrue(Bailian.shouldPolish("测试一下吧", smart: true))
        XCTAssertTrue(Bailian.shouldPolish("hi", smart: true))
        XCTAssertTrue(Bailian.shouldPolish("零号007", smart: true))

        let stub = Stub(statuses: [200, 200])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let short = " 好的，谢谢！ "
        let unchanged = try await client.dictationText(short, style: style, smart: true)
        XCTAssertEqual(unchanged, short)
        let skipped = await stub.requests
        XCTAssertTrue(skipped.isEmpty)
        _ = try await client.dictationText(short, style: style, smart: true, manualRetry: true)
        _ = try await client.translate(short, to: .english, style: style)
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            let body = try payload(request)
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.last?["content"], short)
            XCTAssertNil(body["enable_thinking"])
        }
    }

    func testASRLanguageAndDictionaryAfterRateLimit() async throws {
        let stub = Stub(statuses: [429, 200])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", rateLimitDelay: .zero, log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let text = try await client.transcribe(Data([0, 1, 2]), terms: ["声落", "Shengluo"], languageHint: .japanese)
        XCTAssertEqual(text, "结果")
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpBody, requests[1].httpBody)
        let body = try payload(requests[0])
        let options = try XCTUnwrap(body["asr_options"] as? [String: Any])
        XCTAssertEqual(options["language"] as? String, "ja")
        XCTAssertNil(options["language_hint"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "system")
        XCTAssertTrue((messages.first?["content"] as? String)?.contains("声落") == true)
    }

    func testAutomaticDetectionOmitsLanguageAndStopsAfterOneRetry() async throws {
        let stub = Stub(statuses: [429, 429, 200])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", rateLimitDelay: .zero, log: { _ in }) {
            try await stub.respond(to: $0)
        }
        do {
            _ = try await client.transcribe(Data([1]), terms: [])
            XCTFail("429 should be reported after the retry")
        } catch VoiceError.service(429) {
            let requests = await stub.requests
            XCTAssertEqual(requests.count, 2)
            let options = try XCTUnwrap(payload(requests[0])["asr_options"] as? [String: Any])
            XCTAssertNil(options["language"])
        }
    }

    func testNonRateLimitFailureDoesNotRetry() async throws {
        let stub = Stub(statuses: [403, 200])
        let client = try Bailian(workspace: "workspace", apiKey: "test", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        do {
            try await client.checkConnection()
            XCTFail("403 should be reported immediately")
        } catch VoiceError.service(403) {
            let requests = await stub.requests
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testSpeechSynthesizeDownloadsWavAndSelectsVoice() async throws {
        let stub = Stub(statuses: [429, 200, 200], bodies: [
            Data(#"{"output":{"audio":{"url":"https://cdn.example/output.wav"},"finish_reason":"stop"}}"#.utf8),
            Data(#"{"output":{"audio":{"url":"https://cdn.example/output.wav"},"finish_reason":"stop"}}"#.utf8),
            Data([0x52, 0x49, 0x46, 0x46])
        ])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", rateLimitDelay: .zero, log: { _ in },
                                 transport: { try await stub.respond(to: $0) },
                                 download: { try await stub.respond(to: $0) })
        let audio = try await client.synthesize("Encountered this issue.", language: "en-GB")
        XCTAssertEqual(audio, Data([0x52, 0x49, 0x46, 0x46]))
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].url, requests[1].url)
        XCTAssertEqual(requests[0].url?.path, "/api/v1/services/audio/tts/SpeechSynthesizer")
        XCTAssertEqual(requests[0].httpBody, requests[1].httpBody)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try payload(requests[0])
        XCTAssertEqual(body["model"] as? String, Bailian.speechModel)
        let input = try XCTUnwrap(body["input"] as? [String: Any])
        XCTAssertEqual(input["text"] as? String, "Encountered this issue.")
        XCTAssertEqual(input["voice"] as? String, "Emily_v3.1")
        XCTAssertEqual(input["format"] as? String, "wav")
        XCTAssertNil(input["language_hints"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-DashScope-SSE"), "enable")
        XCTAssertEqual(requests[2].url, URL(string: "https://cdn.example/output.wav"))
        XCTAssertEqual(requests[2].httpMethod, "GET")
        XCTAssertNil(requests[2].value(forHTTPHeaderField: "Authorization"))
    }

    func testSpeechSynthesizeRewritesHTTPAudioURLAndUsesSSEChunks() async throws {
        let httpStub = Stub(statuses: [200, 200], bodies: [
            Data(#"{"output":{"audio":{"url":"http://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/a.wav"},"finish_reason":"stop"}}"#.utf8),
            Data([9, 8, 7])
        ])
        let httpClient = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in },
                                     transport: { try await httpStub.respond(to: $0) },
                                     download: { try await httpStub.respond(to: $0) })
        let rewritten = try await httpClient.synthesize("你好", language: "zh-CN")
        XCTAssertEqual(rewritten, Data([9, 8, 7]))
        let httpRequests = await httpStub.requests
        XCTAssertEqual(httpRequests[1].url,
                       URL(string: "https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/a.wav"))

        let sse = Data("""
        event:result
        data:{"output":{"type":"sentence-synthesis","audio":{"data":"UklGRg=="}}}

        event:result
        data:{"output":{"audio":{"url":"https://cdn.example/skip.wav"},"finish_reason":"stop"}}
        """.utf8)
        let sseStub = Stub(statuses: [200], bodies: [sse])
        let sseClient = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in },
                                    transport: { try await sseStub.respond(to: $0) },
                                    download: { try await sseStub.respond(to: $0) })
        let streamed = try await sseClient.synthesize("你好", language: "zh-CN")
        XCTAssertEqual(streamed, Data("RIFF".utf8))
        let sseRequests = await sseStub.requests
        XCTAssertEqual(sseRequests.count, 1)
        XCTAssertEqual(Bailian.secureDownloadURL(URL(string: "http://cdn.example/a.wav")!),
                       URL(string: "https://cdn.example/a.wav"))
    }

    func testSpeechSynthesizeAddsLanguageHintForJapanese() async throws {
        let stub = Stub(statuses: [200, 200], bodies: [
            Data(#"{"output":{"audio":{"url":"https://cdn.example/ja.wav"},"finish_reason":"stop"}}"#.utf8),
            Data([1, 2, 3])
        ])
        let client = try Bailian(workspace: "dashscope.aliyuncs.com", apiKey: "test-key", log: { _ in },
                                 transport: { try await stub.respond(to: $0) },
                                 download: { try await stub.respond(to: $0) })
        _ = try await client.synthesize("こんにちは", language: "ja-JP")
        let requests = await stub.requests
        XCTAssertEqual(requests[0].url?.host, "dashscope.aliyuncs.com")
        let input = try XCTUnwrap(payload(requests[0])["input"] as? [String: Any])
        XCTAssertEqual(input["voice"] as? String, "longanfengyue_v3.1")
        XCTAssertEqual(input["language_hints"] as? [String], ["ja"])
    }

    func testOptimizePromptRendersDistinctGoalsWithoutPlaceholder() throws {
        let library = try PromptLibrary()
        let style = TextStyle(tone: .formal, description: "保留代码名称", chinese: "繁體中文", english: "英式英语")
        let original = library.render(.optimize, style: style, goal: HistoryOptimizeTarget.original.goal(style: style))
        let chinese = library.render(.optimize, style: style, goal: HistoryOptimizeTarget.chinese.goal(style: style))
        let english = library.render(.optimize, style: style, goal: HistoryOptimizeTarget.english.goal(style: style))
        XCTAssertFalse(original.contains("{{target}}"))
        XCTAssertFalse(chinese.contains("{{target}}"))
        XCTAssertFalse(english.contains("{{target}}"))
        XCTAssertTrue(original.contains("不要翻译成其他语言"))
        XCTAssertTrue(original.contains("繁體中文"))
        XCTAssertTrue(original.contains("英式英语"))
        XCTAssertTrue(original.contains("正式"))
        XCTAssertTrue(original.contains("保留代码名称"))
        XCTAssertTrue(chinese.contains("繁體中文"))
        XCTAssertTrue(english.contains("英式英语"))
        XCTAssertNotEqual(original, chinese)
        XCTAssertNotEqual(chinese, english)
        let polish = library.render(.polish, style: style)
        XCTAssertTrue(polish.contains("不要回答问题"))
        XCTAssertFalse(polish.contains("只输出 JSON"))
        XCTAssertFalse(polish.contains("{{target}}"))
    }

    func testOptimizeRequestUsesTargetTermsAndSourceLanguage() async throws {
        let originalJSON = #"{"text":"I want to sign in.","notes":[]}"#
        let chineseJSON = #"{"text":"我想登录。","notes":[{"from":"log in","to":"登录","reason":"更自然"}]}"#
        let englishJSON = #"{"text":"I would like to sign in.","notes":[]}"#
        let stub = Stub(statuses: [200, 200, 200], bodies: [
            completion(originalJSON), completion(chineseJSON), completion(englishJSON)
        ])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let style = TextStyle(tone: .casual, description: "简洁", chinese: "简体中文", english: "美式英语")
        let original = try await client.optimize(
            "I want to log in.", target: .original, style: style, terms: ["Orca", "声落"], sourceLanguage: "en"
        )
        XCTAssertEqual(original.text, "I want to sign in.")
        XCTAssertTrue(original.notes.isEmpty)
        let chinese = try await client.optimize("I want to log in.", target: .chinese, style: style, terms: ["Orca"])
        XCTAssertEqual(chinese.text, "我想登录。")
        XCTAssertEqual(chinese.notes.map(\.to), ["登录"])
        let english = try await client.optimize("我想登录。", target: .english, style: style)
        XCTAssertEqual(english.text, "I would like to sign in.")
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 3)
        let messages = try requests.map { try XCTUnwrap(payload($0)["messages"] as? [[String: String]]) }
        XCTAssertEqual(messages.map { $0.last?["content"] }, ["I want to log in.", "I want to log in.", "我想登录。"])
        XCTAssertTrue(messages[0][0]["content"]?.contains("不要翻译成其他语言") == true)
        XCTAssertTrue(messages[0][0]["content"]?.contains("Orca") == true)
        XCTAssertTrue(messages[0][0]["content"]?.contains("声落") == true)
        XCTAssertTrue(messages[0][0]["content"]?.contains("原文语种提示：en") == true)
        XCTAssertTrue(messages[1][0]["content"]?.contains("简体中文") == true)
        XCTAssertFalse(messages[1][0]["content"]?.contains("不要翻译成其他语言") == true)
        XCTAssertTrue(messages[2][0]["content"]?.contains("美式英语") == true)
        XCTAssertNotEqual(messages[0][0]["content"], messages[1][0]["content"])
        XCTAssertNotEqual(messages[1][0]["content"], messages[2][0]["content"])
    }

    func testOptimizeParsesFencedJSONFromModel() async throws {
        let fenced = """
        ```json
        {"text":"Sign in to Orca.","notes":[{"from":"OCHA","to":"Orca","reason":"产品名"}]}
        ```
        """
        let stub = Stub(statuses: [200], bodies: [completion(fenced)])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let result = try await client.optimize("OCHA", target: .original, style: TextStyle())
        XCTAssertEqual(result.text, "Sign in to Orca.")
        XCTAssertEqual(result.notes.map(\.to), ["Orca"])
    }

    func testLookupParsesDictionaryAndTranslationJSON() throws {
        let dictionary = try TextLookup.parse("""
        {"kind":"dictionary","query":"snowy","phoneticUK":"/ˈsnəʊi/","phoneticUS":"/ˈsnoʊi/","pinyin":"",
         "senses":[{"pos":"adj.","gloss":"多雪的","examples":["a snowy day"]}],
         "collocations":["snowy weather"]}
        """)
        guard case .dictionary(let entry) = dictionary else {
            return XCTFail("expected dictionary")
        }
        XCTAssertEqual(entry.query, "snowy")
        XCTAssertEqual(entry.phoneticUK, "/ˈsnəʊi/")
        XCTAssertEqual(entry.senses.map(\.gloss), ["多雪的"])
        XCTAssertTrue(entry.markdown.contains("多雪的"))

        let translation = try TextLookup.parse("""
        ```json
        {"kind":"translation","text":"今早雪下得很大。","notes":[{"from":"It snows a lot","to":"雪下得很大","reason":"更自然"}]}
        ```
        """)
        guard case .translation(let result) = translation else {
            return XCTFail("expected translation")
        }
        XCTAssertEqual(result.text, "今早雪下得很大。")
        XCTAssertEqual(result.notes.map(\.to), ["雪下得很大"])

        do {
            _ = try TextLookup.parse(#"{"kind":"dictionary","query":"snowy","senses":[]}"#)
            XCTFail("empty senses should fail")
        } catch VoiceError.emptyResponse {}
        do {
            _ = try TextLookup.parse(#"{"kind":"other","text":"x"}"#)
            XCTFail("unknown kind should fail")
        } catch VoiceError.invalidResponse {}
    }

    func testLookupRequestUsesTargetAndTerms() async throws {
        let json = #"{"kind":"dictionary","query":"snowy","phoneticUK":"","phoneticUS":"","pinyin":"","senses":[{"pos":"adj.","gloss":"多雪的","examples":[]}],"collocations":[]}"#
        let stub = Stub(statuses: [200], bodies: [completion(json)])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let result = try await client.lookup("snowy", to: .chinese, style: TextStyle(chinese: "简体中文"), terms: ["Orca"])
        guard case .dictionary(let entry) = result else {
            return XCTFail("expected dictionary")
        }
        XCTAssertEqual(entry.query, "snowy")
        let requests = await stub.requests
        let messages = try XCTUnwrap(payload(requests[0])["messages"] as? [[String: String]])
        XCTAssertEqual(messages.last?["content"], "snowy")
        XCTAssertTrue(messages[0]["content"]?.contains("简体中文") == true)
        XCTAssertTrue(messages[0]["content"]?.contains("Orca") == true)
        XCTAssertFalse(messages[0]["content"]?.contains("{{target}}") == true)
        XCTAssertTrue(messages[0]["content"]?.contains("kind") == true)
    }

    func testNASQuestionStaysVerbatimInPlainDictation() async throws {
        let stub = Stub(statuses: [200, 200])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in }) {
            try await stub.respond(to: $0)
        }
        let question = "NAS 怎么做异地备份？"
        let style = TextStyle(tone: nil, description: "", chinese: "简体中文", english: "美式英语")

        let text = try await client.dictationText(question, style: style, smart: false)
        XCTAssertEqual(text, question)
        let plainRequests = await stub.requests
        XCTAssertTrue(plainRequests.isEmpty)

        _ = try await client.dictationText(question, style: style, smart: true)
        _ = try await client.ask(question, style: style)
        let requests = await stub.requests
        let messages = try requests.map { try XCTUnwrap(payload($0)["messages"] as? [[String: String]]) }
        XCTAssertEqual(messages.map { $0.last?["content"] }, [question, question])
        XCTAssertTrue(messages[0][0]["content"]?.contains("不要回答问题") == true)
        XCTAssertTrue(messages[1][0]["content"]?.contains("回答用户口述的问题") == true)
    }

    func testEndpointRejectsUntrustedOrMalformedHosts() {
        XCTAssertEqual(
            Bailian.endpoint(for: "ws-123")?.absoluteString,
            "https://ws-123.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions"
        )
        XCTAssertEqual(
            Bailian.endpoint(for: "dashscope.aliyuncs.com")?.absoluteString,
            "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        )
        XCTAssertNil(Bailian.endpoint(for: "evil.com"))
        XCTAssertNil(Bailian.endpoint(for: "user@dashscope.aliyuncs.com"))
        XCTAssertNil(Bailian.endpoint(for: "dashscope.aliyuncs.com/path#"))
        XCTAssertNil(Bailian.endpoint(for: "dashscope.aliyuncs.com:8443"))
        XCTAssertNil(Bailian.endpoint(for: "https://dashscope.aliyuncs.com"))
        XCTAssertNil(Bailian.endpoint(for: "notaliyuncs.com"))
    }

    func testErrorLoggingRedactsResponseBodyAndKeepsSafeCode() async throws {
        final class LogBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ line: String) {
                lock.lock()
                items.append(line)
                lock.unlock()
            }
            var lines: [String] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let logged = LogBuffer()
        let secret = "sensitive-user-transcript-123"
        let body = Data(#"{"error":{"code":"InvalidApiKey","message":"\#(secret)"}}"#.utf8)
        let stub = Stub(statuses: [401], bodies: [body])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { logged.append($0) }) {
            try await stub.respond(to: $0)
        }
        do {
            try await client.checkConnection()
            XCTFail("expected 401")
        } catch VoiceError.service(401) {
            let lines = logged.lines
            let errorLines = lines.filter { $0.contains("api_error") }
            XCTAssertEqual(errorLines, ["api_error status=401 code=InvalidApiKey"])
            XCTAssertFalse(lines.joined(separator: "\n").contains(secret))
        }
    }

    func testSpeechSynthesizeRejectsNonHTTPSAudioScheme() async throws {
        let stub = Stub(statuses: [200], bodies: [
            Data(#"{"output":{"audio":{"url":"file:///etc/passwd"},"finish_reason":"stop"}}"#.utf8)
        ])
        let client = try Bailian(workspace: "workspace", apiKey: "test-key", log: { _ in },
                                 transport: { try await stub.respond(to: $0) },
                                 download: { _ in
                                     XCTFail("download must not run for file:// URL")
                                     throw VoiceError.audioDownload
                                 })
        do {
            _ = try await client.synthesize("你好", language: "zh-CN")
            XCTFail("expected audioDownload error")
        } catch VoiceError.audioDownload {
            let requests = await stub.requests
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testAudioRedirectAllowsHTTPSAcrossHostsAndStripsAuthorization() throws {
        for destination in ["https://dashscope.aliyuncs.com/audio.wav", "https://cdn.example/audio.wav?signature=test"] {
            let url = try XCTUnwrap(URL(string: destination))
            var request = URLRequest(url: url)
            request.setValue("Bearer test-key", forHTTPHeaderField: "authorization")
            let redirect = try XCTUnwrap(Bailian.audioRedirectRequest(request))
            XCTAssertEqual(redirect.url, url)
            XCTAssertNil(redirect.value(forHTTPHeaderField: "Authorization"))
        }

        for destination in ["http://dashscope.aliyuncs.com/audio.wav",
                            "https://user:pass@cdn.example/audio.wav", "file:///tmp/audio.wav"] {
            let url = try XCTUnwrap(URL(string: destination))
            XCTAssertNil(Bailian.audioRedirectRequest(URLRequest(url: url)), destination)
        }
    }

    func testAuthenticatedAPIRedirectsAreRefusedForSameAndDifferentHosts() throws {
        let url = try XCTUnwrap(Bailian.ttsEndpoint(for: "dashscope.aliyuncs.com"))
        var originalRequest = URLRequest(url: url)
        originalRequest.setValue("Bearer test-key", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.dataTask(with: originalRequest)
        defer { task.cancel() }

        for destination in [url, try XCTUnwrap(URL(string: "https://cdn.example/audio.wav"))] {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": destination.absoluteString]
            ))
            var request = originalRequest
            request.url = destination
            let decision = expectation(description: "API redirect decision for \(destination.host ?? "")")
            Bailian.NoRedirects().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                            newRequest: request) { redirected in
                XCTAssertNil(redirected)
                decision.fulfill()
            }
            wait(for: [decision], timeout: 1)
        }
    }

    func testAudioDownloadRejectsOversizedContentLengthWithoutWaitingForBody() async throws {
        try await assertAudioDownloadCancels(path: "oversized-length")
    }

    func testAudioDownloadCancelsAtOverflowWithoutContentLength() async throws {
        try await assertAudioDownloadCancels(path: "missing-length")
    }

    func testAudioDownloadCancelsAtOverflowWithUnderreportedContentLength() async throws {
        try await assertAudioDownloadCancels(path: "underreported-length")
    }

    func testAudioDownloadAcceptsExactlyTheByteLimit() async throws {
        let (request, configuration) = try audioDownloadStub(path: "exact-limit")
        let (data, _) = try await Bailian.downloadAudio(request, configuration: configuration)
        XCTAssertEqual(data.count, Bailian.maxAudioDownloadBytes)
    }

    private func assertAudioDownloadCancels(path: String) async throws {
        let (request, configuration) = try audioDownloadStub(path: path)
        let stopped = expectation(forNotification: AudioDownloadStub.stopped, object: nil) {
            $0.userInfo?["requestURL"] as? URL == request.url
        }
        do {
            _ = try await Bailian.downloadAudio(request, configuration: configuration)
            XCTFail("Oversized download succeeded")
        } catch VoiceError.audioDownload {
            // Rejection is expected. The protocol must also observe the transfer stop.
        } catch {
            XCTFail("Unexpected download error: \(error)")
        }
        await fulfillment(of: [stopped], timeout: 2)
    }

    private func audioDownloadStub(path: String) throws -> (URLRequest, URLSessionConfiguration) {
        let url = try XCTUnwrap(URL(string: "https://audio.test/\(path)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AudioDownloadStub.self]
        return (URLRequest(url: url, timeoutInterval: 3), configuration)
    }

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        let bytes = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private func completion(_ content: String) -> Data {
        let payload: [String: Any] = [
            "choices": [["message": ["content": content], "finish_reason": "stop"]]
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }
}

private actor Stub {
    private var statuses: [Int]
    private var bodies: [Data]
    private(set) var requests: [URLRequest] = []

    init(statuses: [Int], bodies: [Data] = []) {
        self.statuses = statuses
        self.bodies = bodies
    }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let code = statuses.removeFirst()
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
        let data = bodies.isEmpty
            ? Data(#"{"choices":[{"message":{"content":"结果"},"finish_reason":"stop"}]}"#.utf8)
            : bodies.removeFirst()
        return (data, response)
    }
}

private final class AudioDownloadStub: URLProtocol, @unchecked Sendable {
    static let stopped = Notification.Name("AudioDownloadStub.stopped")

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "audio.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let limit = Bailian.maxAudioDownloadBytes
        let scenario = url.lastPathComponent
        var headers = ["Content-Type": "audio/wav", "X-Content-Type-Options": "nosniff"]
        switch scenario {
        case "oversized-length": headers["Content-Length"] = String(limit + 1)
        case "underreported-length": headers["Content-Length"] = String(limit - 2)
        case "exact-limit": headers["Content-Length"] = String(limit)
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Keep rejected transfers open so only a cancellation can end them before the timeout.
        guard scenario != "oversized-length" else { return }
        let chunk = Data(repeating: 0, count: limit / 8)
        for _ in 0..<8 { client.urlProtocol(self, didLoad: chunk) }
        if scenario == "exact-limit" {
            client.urlProtocolDidFinishLoading(self)
        } else {
            client.urlProtocol(self, didLoad: Data([0]))
        }
    }

    override func stopLoading() {
        guard let url = request.url else { return }
        NotificationCenter.default.post(name: Self.stopped, object: nil, userInfo: ["requestURL": url])
    }
}
