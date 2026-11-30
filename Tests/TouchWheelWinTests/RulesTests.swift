import Testing
@testable import TouchWheelWin

// Windows adapter rules. Pure, so they also run on macOS.

@Test func `drops never report MOVE, so Explorer never deletes the source`() {
    #expect(safeDropEffect(allowed: dropCopy | dropMove | dropLink, overWedge: true) == dropCopy)
    #expect(safeDropEffect(allowed: dropMove | dropLink, overWedge: true) == dropLink)
    #expect(safeDropEffect(allowed: dropMove, overWedge: true) == 0)
    #expect(safeDropEffect(allowed: dropCopy, overWedge: false) == 0)   // hub or outside the ring
}

@Test func `terminal arguments survive a drive root`() {
    #expect(terminalArguments(#"C:\Users\me\Pics"#) == #"-d "C:\Users\me\Pics""#)
    #expect(terminalArguments(#"C:\"#) == #"-d "C:\.""#)
    #expect(cmdArguments(#"D:\"#) == #"/K cd /d "D:\.""#)
}

@Test func `delete list is double-NUL terminated`() {
    #expect(doubleNullList(["a", "bc"]) == [97, 0, 98, 99, 0, 0])
}
