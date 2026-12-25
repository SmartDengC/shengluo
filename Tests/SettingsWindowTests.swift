import AppKit
import XCTest
@testable import Shengluo

@MainActor
final class SettingsWindowTests: XCTestCase {
    func testSettingsStaysVisibleWhenAppHidesAndCanBeClosed() async throws {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        defer { app.setActivationPolicy(previousPolicy) }
        app.setActivationPolicy(.accessory)
        let delegate = ShengluoApp()
        let menu = NSMenu()
        delegate.menuNeedsUpdate(menu)
        let item = try XCTUnwrap(menu.item(withTitle: "设置…"))
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(app.sendAction(action, to: item.target, from: item))
        let window = try XCTUnwrap(app.windows.first { $0.title == "声落设置" })
        defer {
            app.unhideWithoutActivation()
            window.close()
        }

        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .regular)
        app.hide(nil)
        XCTAssertTrue(window.isVisible, "Hiding the application must leave Settings visible.")

        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        closeButton.performClick(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .accessory)

        XCTAssertTrue(app.sendAction(action, to: item.target, from: item))
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .regular)
    }
}
