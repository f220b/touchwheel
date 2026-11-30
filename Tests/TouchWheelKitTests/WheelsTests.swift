import AppKit
import Testing
@testable import TouchWheelKit

// Wheel contents and geometry are tested in TouchWheelCoreTests; this checks the macOS icons.
@Test func `every SF Symbol exists`() {
    let symbols = Tool.allCases.map(\.symbol) + Action.allCases.map(\.symbol)
    for s in symbols {
        #expect(NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil, "missing symbol \(s)")
    }
}
