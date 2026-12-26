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

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        let bytes = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }
}

private actor Stub {
    private var statuses: [Int]
    private(set) var requests: [URLRequest] = []

    init(statuses: [Int]) { self.statuses = statuses }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let code = statuses.removeFirst()
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
        let data = Data(#"{"choices":[{"message":{"content":"结果"},"finish_reason":"stop"}]}"#.utf8)
        return (data, response)
    }
}
