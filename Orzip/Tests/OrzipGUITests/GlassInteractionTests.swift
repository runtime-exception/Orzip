import AppKit
import XCTest
@testable import OrzipGUI

final class GlassInteractionTests: XCTestCase {
    @MainActor func testCrossingToOptionAndReenteringCancelsStaleDismissal() async throws {
        let menu = ExtractionOptionVisibility()
        menu.setHovered(true, in: .button)
        XCTAssertTrue(menu.isVisible)
        menu.setHovered(false, in: .button)
        try await Task.sleep(for: .milliseconds(120))
        menu.setHovered(true, in: .option)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(menu.isVisible, "crossing the gap must not dismiss the option")
        menu.setHovered(false, in: .option)
        menu.setHovered(true, in: .button)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(menu.isVisible, "a cancelled earlier timer must not hide a reopened option")
        menu.setHovered(false, in: .button)
        try await Task.sleep(for: .milliseconds(330))
        XCTAssertFalse(menu.isVisible)
    }

    @MainActor func testHideCancelsPendingDismissalAndTrackingDoesNotCaptureClicks() async throws {
        let menu = ExtractionOptionVisibility()
        menu.setHovered(true, in: .button)
        menu.setHovered(false, in: .button)
        menu.hide()
        menu.setHovered(true, in: .option)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(menu.isVisible)
        menu.hide()
        XCTAssertFalse(menu.isVisible)
        let view = OrzipPointerRegion.TrackingView(changed: { _ in })
        view.frame = NSRect(x: 0, y: 0, width: 120, height: 32)
        XCTAssertNil(view.hitTest(NSPoint(x: 30, y: 10)), "tracking must leave button clicks to SwiftUI")
        for symbol in ["folder", "square.and.arrow.down", "arrow.up.bin"] {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
        }
    }
}
