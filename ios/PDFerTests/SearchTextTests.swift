import XCTest
@testable import PDFer

final class SearchTextTests: XCTestCase {
    private let ell = "…"

    func testShortTextNoEllipsis() {
        let text = "hello world"
        let s = buildSnippet(text, at: 6, len: 5)
        XCTAssertEqual(s, "hello world")
    }
    func testMatchAtStart() {
        let text = String(repeating: "needle then a long tail ", count: 10)
        let s = buildSnippet(text, at: 0, len: 6)
        XCTAssertFalse(s.hasPrefix(ell))
        XCTAssertTrue(s.hasSuffix(ell))
        XCTAssertTrue(s.contains("needle"))
    }
    func testMatchInMiddle() {
        let text = String(repeating: "x", count: 100) + "NEEDLE" + String(repeating: "y", count: 100)
        let s = buildSnippet(text, at: 100, len: 6)
        XCTAssertTrue(s.hasPrefix(ell)); XCTAssertTrue(s.hasSuffix(ell)); XCTAssertTrue(s.contains("NEEDLE"))
    }
    func testMatchAtEnd() {
        let text = "a long lead-in section of words before the needle"
        let at = text.distance(from: text.startIndex, to: text.range(of: "needle")!.lowerBound)
        let s = buildSnippet(text, at: at, len: 6)
        XCTAssertTrue(s.hasPrefix(ell)); XCTAssertFalse(s.hasSuffix(ell)); XCTAssertTrue(s.hasSuffix("needle"))
    }
    func testWhitespaceCollapses() {
        XCTAssertEqual(buildSnippet("alpha   beta\t\tgamma\n\ndelta", at: 0, len: 5), "alpha beta gamma delta")
    }
    func testContextBoundedTo40() {
        let text = String(repeating: "L", count: 60) + "M" + String(repeating: "R", count: 60)
        let s = buildSnippet(text, at: 60, len: 1)
        XCTAssertEqual(s, ell + String(repeating: "L", count: 40) + "M" + String(repeating: "R", count: 40) + ell)
    }
    func testEdgeWhitespaceTrimmed() {
        let text = "   trimmed match here   "
        let at = text.distance(from: text.startIndex, to: text.range(of: "match")!.lowerBound)
        XCTAssertEqual(buildSnippet(text, at: at, len: 5), "trimmed match here")
    }
    func testFindMatchCaseInsensitive() {
        XCTAssertEqual(findMatch(in: "Hello World", query: "world"), 6)
        XCTAssertNil(findMatch(in: "Hello", query: "zzz"))
        XCTAssertEqual(findMatch(in: "Привіт СВІТ", query: "світ"), 7)
    }
}
