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

    func testStandardMenuShortcutsCannotBeRegisteredAsGlobalVoiceShortcuts() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = ShengluoApp()
        delegate.installMenu()
        defer { app.mainMenu = previousMenu }

        let hotKeys = HotKeys()
        defer { hotKeys.stop() }
        let bindings: [(Int, String, Int, Selector)] = [
            (kVK_ANSI_Q, "q", cmdKey, #selector(NSApplication.terminate(_:))),
            (kVK_ANSI_Comma, ",", cmdKey, NSSelectorFromString("openSettings")),
            (kVK_ANSI_W, "w", cmdKey, #selector(NSWindow.performClose(_:))),
            (kVK_ANSI_A, "a", cmdKey, #selector(NSResponder.selectAll(_:))),
            (kVK_ANSI_X, "x", cmdKey, #selector(NSText.cut(_:))),
            (kVK_ANSI_C, "c", cmdKey, #selector(NSText.copy(_:))),
            (kVK_ANSI_V, "v", cmdKey, #selector(NSText.paste(_:))),
            (kVK_ANSI_Z, "z", cmdKey, NSSelectorFromString("undo:")),
            (kVK_ANSI_Z, "z", cmdKey | shiftKey, NSSelectorFromString("redo:"))
        ]
        let items = try XCTUnwrap(app.mainMenu).items.compactMap(\.submenu).flatMap(\.items)
        for (code, key, modifiers, action) in bindings {
            let shortcut = Shortcut(keyCode: UInt32(code), modifiers: UInt32(modifiers), keyLabel: key.uppercased())
            let flags: NSEvent.ModifierFlags = modifiers == cmdKey ? .command : [.command, .shift]
            let item = try XCTUnwrap(items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags })
            XCTAssertEqual(item.action, action)
            XCTAssertThrowsError(try hotKeys.register(.voice(.dictate), shortcut: shortcut)) { error in
                XCTAssertTrue(error.localizedDescription.hasPrefix("\(shortcut.label) 保留给"))
            }
        }
        XCTAssertNil(Shortcut.defaults[.ask]?.reservedAction)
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

        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let selectAll = try XCTUnwrap(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.keyEquivalent == "a" && $0.keyEquivalentModifierMask == .command
        })
        XCTAssertNil(selectAll.target)
        let selectAllAction = try XCTUnwrap(selectAll.action)
        XCTAssertEqual(window.firstResponder?.tryToPerform(selectAllAction, with: selectAll), true)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: placeholder.utf16.count))
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField { return [field] }
        return view.subviews.flatMap { textFields(in: $0) }
    }
}

@MainActor
final class ClipboardSnapshotTests: XCTestCase {
    func testRestoresOriginalClipboardFormatsAfterTemporaryPaste() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let original = NSPasteboardItem()
        XCTAssertTrue(original.setString("original", forType: .string))
        XCTAssertTrue(original.setString("<b>original</b>", forType: .html))
        XCTAssertTrue(pasteboard.writeObjects([original]))
        let snapshot = try XCTUnwrap(ClipboardSnapshot(pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("transcript", forType: .string))
        snapshot.restore(to: pasteboard, ifUnchangedSince: pasteboard.changeCount)

        XCTAssertEqual(pasteboard.string(forType: .string), "original")
        XCTAssertEqual(pasteboard.string(forType: .html), "<b>original</b>")
    }

    func testPreservesClipboardChangeMadeDuringPaste() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let snapshot = try XCTUnwrap(ClipboardSnapshot(pasteboard))

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("transcript", forType: .string))
        let written = pasteboard.changeCount
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("copied later", forType: .string))
        snapshot.restore(to: pasteboard, ifUnchangedSince: written)

        XCTAssertEqual(pasteboard.string(forType: .string), "copied later")
    }

    func testIgnoresNonConformantQtUTIStringsWhenValidTextExists() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string, NSPasteboard.PasteboardType("com.trolltech.anymime.WeChat_RichEdit_Format")], owner: nil)
        XCTAssertTrue(pasteboard.setString("wechat text", forType: .string))

        let snapshot = try XCTUnwrap(ClipboardSnapshot(pasteboard))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("temporary", forType: .string))
        snapshot.restore(to: pasteboard, ifUnchangedSince: pasteboard.changeCount)

        XCTAssertEqual(pasteboard.string(forType: .string), "wechat text")
    }
}
