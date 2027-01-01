import XCTest
@testable import Shengluo

final class DictionaryAndSelectionTests: XCTestCase {
    func testCSVWithBOMHeaderQuotesAndCRLF() throws {
        let text = "\u{feff}term,notes\r\n\"声落,Shengluo\",project\r\n\"Qwen \"\"Flash\"\"\",model\r\nOther,test\r\n"
        XCTAssertEqual(try DictionaryCSV.firstColumn(text), ["声落,Shengluo", "Qwen \"Flash\"", "Other"])
        XCTAssertThrowsError(try DictionaryCSV.firstColumn("\"unterminated"))
        XCTAssertThrowsError(try DictionaryCSV.firstColumn("\"term\"suffix"))
    }

    func testDictionaryDeduplicationAndApproval() {
        var dictionary = DictionaryTerms(manual: ["声落"])
        XCTAssertFalse(dictionary.addAutomatic(" 声落 "))
        XCTAssertTrue(dictionary.addAutomatic("Shengluo"))
        XCTAssertFalse(dictionary.addAutomatic("shengluo"))
        XCTAssertTrue(dictionary.upsertManual("Shengluo"))
        XCTAssertEqual(dictionary.automatic, [])
        XCTAssertEqual(dictionary.importManual(["shENGLUO", " Qwen ", "Qwen", ""]), 1)
        XCTAssertEqual(dictionary.all, ["声落", "Shengluo", "Qwen"])
    }

    func testMappingsNormalizeSeparatorsAndLearningAddsPlainTerms() throws {
        var dictionary = DictionaryTerms(manual: ["旧词条"])
        XCTAssertTrue(dictionary.upsertManual(" 深落 -> 声落 "))
        XCTAssertTrue(dictionary.upsertManual("奥卡 => Orca"))
        XCTAssertTrue(dictionary.upsertManual("可问 → Qwen"))
        XCTAssertFalse(dictionary.upsertManual("奥卡 → orca"))
        XCTAssertFalse(dictionary.upsertManual("只有左侧 ->"))
        XCTAssertFalse(dictionary.upsertManual("→ 只有右侧"))
        XCTAssertFalse(dictionary.upsertManual("a -> b → c"))
        XCTAssertFalse(dictionary.addAutomatic("学到 -> 文本"))
        XCTAssertFalse(dictionary.addAutomatic("orca"))
        XCTAssertTrue(dictionary.addAutomatic("学习术语"))
        XCTAssertEqual(dictionary.automatic, ["学习术语"])
        let stored = try JSONDecoder().decode(DictionaryTerms.self, from: JSONEncoder().encode(dictionary))
        XCTAssertEqual(stored.all, ["旧词条", "深落 → 声落", "奥卡 → Orca", "可问 → Qwen", "学习术语"])
        XCTAssertEqual(DictionaryTerms.recognitionTerms(stored.all), ["旧词条", "声落", "Orca", "Qwen", "学习术语"])
        XCTAssertEqual(DictionaryTerms.recognitionTerms(["已有词", "Project"]), ["已有词", "Project"])
        XCTAssertEqual(DictionaryTerms.prompt("基础", terms: ["已有词"]), "基础\n实体词表（人名、项目名和术语）：已有词")
    }

    func testCorrectionOnlyLearnsEditsInsideTheInsertedDraft() {
        let draft = InsertedText(prefix: "说明：", inserted: "请联系 Shnengluo 团队。", suffix: "草稿")
        XCTAssertEqual(draft.correction(in: "说明：请联系 Shengluo 团队。草稿"), "Shengluo")
        XCTAssertNil(draft.correction(in: "备注：请联系 Shengluo 团队。草稿"))
        XCTAssertNil(draft.correction(in: "说明：请联系 Shnengluo 团队。另加一句草稿"))
        XCTAssertNil(draft.correction(in: draft.value))
        let insertion = InsertedText(prefix: "", inserted: "Ask Aple about it", suffix: "")
        XCTAssertEqual(insertion.correction(in: "Ask Apple about it"), "Apple")
    }

    @MainActor
    func testAXSelectionUTF16AndReadOnlyReplacementBoundary() async {
        let text = "声😀落"
        XCTAssertEqual(InputTarget.selectedText(in: text, range: NSRange(location: 1, length: 2)), "😀")
        XCTAssertNil(InputTarget.selectedText(in: text, range: NSRange(location: 2, length: 1)))
        XCTAssertNil(InputTarget.selectedText(in: text, range: NSRange(location: NSNotFound, length: 1)))
        XCTAssertNil(InputTarget.edit(text, range: nil, with: "摘要"))
        XCTAssertEqual(InputTarget.edit(text, range: NSRange(location: 1, length: 2), with: "音")?.value, "声音落")
    }

    @MainActor
    func testWebEditorInsertionToleratesAccessibilityWhitespace() {
        let transcript = "哈喽，我是小明。"
        XCTAssertTrue(InputTarget.insertionMatches(transcript + "\u{00A0}\n", expected: transcript, webTextArea: true))
        XCTAssertTrue(InputTarget.insertionMatches("第一行\r\n第二行\n", expected: "第一行\n第二行", webTextArea: true))
        XCTAssertFalse(InputTarget.insertionMatches("哈喽，\n", expected: transcript, webTextArea: true))
        XCTAssertFalse(InputTarget.insertionMatches(transcript + "另有内容", expected: transcript, webTextArea: true))
        XCTAssertFalse(InputTarget.insertionMatches(transcript + "\n", expected: transcript, webTextArea: false))
    }

    @MainActor
    func testInsertionReadbackRangeUsesUTF16AndRequiresTheExpectedCaret() {
        let inserted = "声😀落"
        XCTAssertEqual(InputTarget.insertionReadbackRange(start: 3, caret: NSRange(location: 7, length: 0), text: inserted),
                       NSRange(location: 3, length: 4))
        XCTAssertNil(InputTarget.insertionReadbackRange(start: 3, caret: NSRange(location: 6, length: 0), text: inserted))
        XCTAssertNil(InputTarget.insertionReadbackRange(start: 3, caret: NSRange(location: 7, length: 1), text: inserted))
    }

    @MainActor
    func testWeChatKeyboardGuardAllowsTheRegisteredStopShortcut() {
        XCTAssertNil(InputTarget.windowPasteKeyboardFailure(keyDowns: 1, stoppedByShortcut: false))
        XCTAssertNil(InputTarget.windowPasteKeyboardFailure(keyDowns: 2, stoppedByShortcut: true))
        XCTAssertNotNil(InputTarget.windowPasteKeyboardFailure(keyDowns: 2, stoppedByShortcut: false))
        XCTAssertNotNil(InputTarget.windowPasteKeyboardFailure(keyDowns: 3, stoppedByShortcut: true))
    }

    @MainActor
    func testMenuOnlyResultIsAvailableWithoutOpeningThePanel() {
        let result = VoiceController.Result(title: "可复制结果", detail: "", text: "微信回填测试")
        let menuOnly = VoiceController.Presentation.menuResult(result)
        XCTAssertEqual(menuOnly.currentResult?.text, result.text)
        guard case .idle = menuOnly.automaticPanelState else {
            return XCTFail("A menu-only result must not open the panel.")
        }
        guard case .result = VoiceController.Presentation.result(result).automaticPanelState else {
            return XCTFail("A result that needs user attention must still open the panel.")
        }
    }

    func testSearchIntentUsesFixedHostsAndEscapesQuery() {
        XCTAssertNil(VoiceSearch.url(for: "我们来搜索一下"))
        let url = VoiceSearch.url(for: "搜索 YouTube: a&b?c")
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.host, "www.youtube.com")
        XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "search_query", value: "a&b?c")])
    }
}
