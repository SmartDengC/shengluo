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

    func testSearchIntentUsesFixedHostsAndEscapesQuery() {
        XCTAssertNil(VoiceSearch.url(for: "我们来搜索一下"))
        let url = VoiceSearch.url(for: "搜索 YouTube: a&b?c")
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.host, "www.youtube.com")
        XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "search_query", value: "a&b?c")])
    }
}
