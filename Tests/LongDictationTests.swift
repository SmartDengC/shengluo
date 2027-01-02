import Foundation
import XCTest
@testable import Shengluo

@MainActor
final class LongDictationTests: XCTestCase {
    func testParagraphThenSentenceAndOnlyPreviousOriginalTail() throws {
        let first = String(repeating: "甲", count: 740)
        let second = String(repeating: "乙", count: 849) + "。"
        let third = String(repeating: "丙", count: 540)
        let pieces = try LongDictation.segments(first + "\n\n" + second + third)
        XCTAssertEqual(pieces.map(\.original), [first, second, third])
        XCTAssertEqual(pieces.map(\.leadingBreak), [.none, .lines(2), .none])
        XCTAssertEqual(pieces.map(\.previousTail), ["", String(first.suffix(160)), String(second.suffix(160))])
    }

    func testParagraphWinsOverCloserSentenceAndEnglishTokensRemainWhole() throws {
        let paragraph = String(repeating: "甲", count: 650)
        let english = Array(repeating: "documentation", count: 140).joined(separator: " ")
        let input = paragraph + "\n\n" + String(repeating: "乙", count: 196) + "。 " + english
        let pieces = try LongDictation.segments(input)
        XCTAssertEqual(pieces.first?.original, paragraph)
        XCTAssertTrue(pieces.dropFirst().allSatisfy { $0.original.hasSuffix("documentation") })
        XCTAssertTrue(pieces.allSatisfy { $0.original.count <= 1_100 })
        XCTAssertEqual(LongDictation.join(pieces.map(\.original), breaks: pieces.map(\.leadingBreak)), input)
    }

    func testJoinKeepsParagraphAndListBreaksAndSpacedEnglish() {
        let text = LongDictation.join(
            ["项目说明", "1. 第一项", "2. 第二项", "3. 第三项", "Hello", "world.", "中文", "继续"],
            breaks: [.none, .lines(2), .lines(1), .none, .lines(2), .none, .lines(1), .none]
        )
        XCTAssertEqual(text, "项目说明\n\n1. 第一项\n2. 第二项\n3. 第三项\n\nHello world.\n中文继续")
    }

    func testConcurrentPolishMergesInOriginalOrderAndSendsOnlyPriorTail() async throws {
        let originals = (1...5).map { String(repeating: "第\($0)段 ", count: 170).trimmingCharacters(in: .whitespaces) }
        let transcript = originals.joined(separator: "\n\n")
        let expected = try LongDictation.segments(transcript)
        XCTAssertEqual(expected.map(\.original), originals)
        let tracker = SegmentRequests(expected: expected)
        let client = try Bailian(workspace: "test", apiKey: "placeholder", log: { _ in }) { request in
            let user = try Self.segmentInput(request)
            let position = await tracker.begin(user)
            // The first batch deliberately returns out of order.
            try await Task.sleep(for: .milliseconds((5 - position) * 15))
            await tracker.end()
            return try Self.response(request, text: "段\(position)", reason: "stop")
        }
        let result = try await client.polishLongDictation(transcript, style: TextStyle(), terms: [])
        XCTAssertEqual(result, (0..<5).map { "段\($0)" }.joined(separator: "\n\n"))
        let maximum = await tracker.maximum
        XCTAssertEqual(maximum, 3)
    }

    func testShortDraftIsTrimmedAndUsesOneRequest() async throws {
        let requests = SegmentRequests(expected: [])
        let client = try Bailian(workspace: "test", apiKey: "placeholder", log: { _ in }) { request in
            let messages = try Self.messages(request)
            XCTAssertEqual(messages.count, 2)
            XCTAssertEqual(messages.last?["content"], "hello world")
            await requests.countShort()
            return try Self.response(request, text: "Hello world.", reason: "stop")
        }
        let result = try await VoiceProcessing.process(" \nhello world \n", request: request, client: client,
                                                       terms: [], manualRetry: false, timing: nil)
        XCTAssertEqual(result.text, "Hello world.")
        let short = await requests.short
        XCTAssertEqual(short, 1)
    }

    func testNetworkFailureTruncationAndLimitsFailWholeDraft() async throws {
        let sections = ["甲", "乙", "丙"].map { String(repeating: $0, count: 790) }
        let transcript = sections.joined(separator: "\n\n")
        for reason in ["network", "length", "content_filter", "missing", "oversized"] {
            let client = try Bailian(workspace: "test", apiKey: "placeholder", log: { _ in }) { request in
                let segment = try Self.segmentInput(request)
                if segment["original"] == sections[1] {
                    switch reason {
                    case "network": throw URLError(.notConnectedToInternet)
                    case "oversized": return try Self.response(request, text: String(repeating: "乙", count: 11_000), reason: "stop")
                    case "missing": return try Self.response(request, text: "incomplete", reason: nil)
                    default: return try Self.response(request, text: "partial", reason: reason)
                    }
                }
                return try Self.response(request, text: "ok", reason: "stop")
            }
            do {
                _ = try await VoiceProcessing.process(transcript, request: request, client: client,
                                                      terms: [], manualRetry: false, timing: nil)
                XCTFail("Expected the whole draft to fail after \(reason)")
            } catch {}
        }
        XCTAssertThrowsError(try LongDictation.segments(String(repeating: "a", count: 2_000)))
    }

    private var request: VoiceRequest {
        VoiceRequest(action: .dictate, smart: true, language: .english, languageHint: nil, style: TextStyle(),
                     selection: nil, readOnly: false)
    }

    nonisolated private static func messages(_ request: URLRequest) throws -> [[String: String]] {
        let data = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(json["messages"] as? [[String: String]])
    }

    nonisolated private static func segmentInput(_ request: URLRequest) throws -> [String: String] {
        let messages = try messages(request)
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertTrue(messages.first?["content"]?.contains("只整理 original 字段") == true)
        let text = try XCTUnwrap(messages.last?["content"])
        return try JSONDecoder().decode([String: String].self, from: Data(text.utf8))
    }

    nonisolated private static func response(_ request: URLRequest, text: String, reason: String?) throws
        -> (Data, URLResponse) {
        var choice: [String: Any] = ["message": ["content": text]]
        choice["finish_reason"] = reason
        let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                   httpVersion: nil, headerFields: nil))
        return (data, response)
    }
}

private actor SegmentRequests {
    let expected: [LongDictation.Segment]
    var active = 0
    var maximum = 0
    var short = 0

    init(expected: [LongDictation.Segment]) {
        self.expected = expected
    }

    func begin(_ input: [String: String]) -> Int {
        active += 1
        maximum = max(active, maximum)
        guard let index = expected.firstIndex(where: { $0.original == input["original"] }) else {
            XCTFail("Unexpected original segment")
            return 0
        }
        let tail = expected[index].previousTail
        XCTAssertEqual(input["previous_original_tail"], tail.isEmpty ? nil : tail)
        XCTAssertEqual(input.count, tail.isEmpty ? 1 : 2)
        return index
    }

    func end() { active -= 1 }
    func countShort() { short += 1 }
}
