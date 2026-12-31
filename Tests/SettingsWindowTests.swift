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

    func testShouldDismissPanelMatchesOutsideClicksOnly() {
        let panelFrame = NSRect(x: 100, y: 100, width: 520, height: 180)
        let panel = NSPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let otherWindow = NSWindow(contentRect: NSRect(x: 700, y: 100, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let menuWindow = NSWindow(contentRect: NSRect(x: 700, y: 100, width: 120, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        menuWindow.level = .popUpMenu
        let statusWindow = NSWindow(contentRect: NSRect(x: 900, y: 900, width: 24, height: 24), styleMask: [.borderless], backing: .buffered, defer: false)

        // Clicks inside panel frame or on the panel itself keep the result visible.
        XCTAssertFalse(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 200, y: 160), panelFrame: panelFrame, panel: panel, eventWindow: panel))
        XCTAssertFalse(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 200, y: 160), panelFrame: panelFrame, panel: panel, eventWindow: nil))
        XCTAssertFalse(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 720, y: 150), panelFrame: panelFrame, panel: panel, eventWindow: panel))

        // Context menus and status bar icon clicks should not prematurely dismiss.
        XCTAssertFalse(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 720, y: 150), panelFrame: panelFrame, panel: panel, eventWindow: menuWindow))
        XCTAssertFalse(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 910, y: 910), panelFrame: panelFrame, panel: panel, eventWindow: statusWindow, ignoredWindow: statusWindow))

        // Outside clicks in another app (nil window) or another app window dismiss.
        XCTAssertTrue(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 720, y: 150), panelFrame: panelFrame, panel: panel, eventWindow: nil))
        XCTAssertTrue(ShengluoApp.shouldDismissPanel(at: NSPoint(x: 720, y: 150), panelFrame: panelFrame, panel: panel, eventWindow: otherWindow))
    }

    func testCenteredOriginPlacesWindowAtExactGeometricCenter() {
        let visibleFrame = NSRect(x: 0, y: 70, width: 1728, height: 1007)
        let origin = ShengluoApp.centeredOrigin(windowSize: NSSize(width: 780, height: 580), in: visibleFrame)
        XCTAssertEqual(origin.x, 474)
        XCTAssertEqual(origin.y, 284)
    }
}
