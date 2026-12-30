import XCTest
@testable import CordLink
final class NavigationTests:XCTestCase {
    func testHistoryBackForwardAndBranch() {
        var history=FolderHistory()
        history.visit(from:"/home",to:"/home/Downloads")
        history.visit(from:"/home/Downloads",to:"/home/Downloads/test")
        XCTAssertEqual(history.goBack(from:"/home/Downloads/test"),"/home/Downloads")
        XCTAssertEqual(history.goBack(from:"/home/Downloads"),"/home")
        XCTAssertEqual(history.goForward(from:"/home"),"/home/Downloads")
        history.visit(from:"/home/Downloads",to:"/home/Desktop")
        XCTAssertTrue(history.forward.isEmpty)
        XCTAssertEqual(history.goBack(from:"/home/Desktop"),"/home/Downloads")
    }
}
