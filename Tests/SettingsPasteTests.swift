import AppKit
import Carbon
import SwiftUI
import XCTest
@testable import Shengluo

@MainActor
final class SettingsPasteTests: XCTestCase {
    func testCommandVPastesIntoWorkspaceID() async throws {
        try verifyPaste(secure: false, placeholder: "llm-test-workspace")
    }

    func testCommandVPastesIntoAPIKey() async throws {
        try verifyPaste(secure: true, placeholder: "sk-test-placeholder")
    }

    func testCommandVCannotBeRegisteredAsGlobalVoiceShortcut() async {
        let hotKeys = HotKeys()
        defer { hotKeys.stop() }
        let shortcut = Shortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey), keyLabel: "V")

        XCTAssertThrowsError(try hotKeys.register(.voice(.dictate), shortcut: shortcut)) { error in
            XCTAssertEqual(error.localizedDescription, "⌘V 保留给粘贴，请选择其他快捷键。")
        }
    }

    private func verifyPaste(secure: Bool, placeholder: String) throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = ShengluoApp()
        delegate.installMenu()
        defer { app.mainMenu = previousMenu }

        let controller = VoiceController()
        let hosting = NSHostingController(rootView: SettingsView(controller: controller, settings: controller.settings))
        let window = NSWindow(contentViewController: hosting)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        hosting.view.layoutSubtreeIfNeeded()

        let candidates = textFields(in: hosting.view).filter { field in
            // Workspace ID is the only editable, unmasked field without a prompt.
            secure ? field is NSSecureTextField
                : field.isEditable && !(field is NSSecureTextField) && field.placeholderString == nil
        }
        XCTAssertEqual(candidates.count, 1)
        let field = try XCTUnwrap(candidates.first)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertIdentical(window.firstResponder, editor)
        editor.selectAll(nil)

        let paste = try XCTUnwrap(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.keyEquivalent == "v" && $0.keyEquivalentModifierMask == .command
        }, "The application menu must provide ⌘V.")
        XCTAssertNil(paste.target)
        let action = try XCTUnwrap(paste.action)
        XCTAssertEqual(action, #selector(NSText.paste(_:)))

        let pasteboard = NSPasteboard.general
        let previousItems = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(placeholder, forType: .string))
        let changeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == changeCount {
                pasteboard.clearContents()
                if !previousItems.isEmpty { pasteboard.writeObjects(previousItems) }
            }
        }

        // XCTest may be in the background. Route the menu action from the window's
        // first responder without relying on this process receiving keyboard events.
        XCTAssertEqual(window.firstResponder?.tryToPerform(action, with: paste), true)
        XCTAssertEqual(editor.string, placeholder)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField { return [field] }
        return view.subviews.flatMap { textFields(in: $0) }
    }
}
