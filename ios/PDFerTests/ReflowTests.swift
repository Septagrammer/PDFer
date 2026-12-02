import XCTest
@testable import PDFer
@testable import PDFerCore

final class ReflowTests: XCTestCase {
    func testBlankInputReturnsEmpty() {
        XCTAssertEqual(Reflow.paragraphs(""), [])
        XCTAssertEqual(Reflow.paragraphs("   "), [])
        XCTAssertEqual(Reflow.paragraphs("\n\n  \n\t\n"), [])
    }
    func testWrappedParagraphCollapses() {
        XCTAssertEqual(Reflow.paragraphs("The quick brown fox\njumps over the\nlazy dog"),
                       ["The quick brown fox jumps over the lazy dog"])
    }
    func testBlankLineSeparatesParagraphs() {
        XCTAssertEqual(Reflow.paragraphs("First paragraph line one\nstill first paragraph\n\nSecond paragraph here"),
                       ["First paragraph line one still first paragraph", "Second paragraph here"])
    }
    func testHyphenationRepaired() {
        XCTAssertEqual(Reflow.paragraphs("infor-\nmation"), ["information"])
        XCTAssertEqual(Reflow.paragraphs("self-aware sys-\ntem"), ["self-aware system"])
    }
    func testHyphenAfterNonLetterNotMerged() {
        XCTAssertEqual(Reflow.paragraphs("a -\nb"), ["a - b"])
        XCTAssertEqual(Reflow.paragraphs("page 12-\n34"), ["page 12- 34"])
        XCTAssertEqual(Reflow.paragraphs("a\n-\nb"), ["a - b"])
    }
    func testCRLF() {
        XCTAssertEqual(Reflow.paragraphs("line one\r\nline two\r\n\r\nsecond para"), ["line one line two", "second para"])
        XCTAssertEqual(Reflow.paragraphs("infor-\r\nmation"), ["information"])
    }
    func testTrimsAndIgnoresBlankEdges() {
        XCTAssertEqual(Reflow.paragraphs("   hello   \n   world   "), ["hello world"])
        XCTAssertEqual(Reflow.paragraphs("\n\n  \nactual content\n  \n\n"), ["actual content"])
    }
    func testMultipleBlankLinesAndWhitespaceOnlySeparators() {
        XCTAssertEqual(Reflow.paragraphs("para one\n\n\n\npara two"), ["para one", "para two"])
        XCTAssertEqual(Reflow.paragraphs("para one\n   \n\t\npara two"), ["para one", "para two"])
    }
    func testCollapse() {
        XCTAssertEqual(Reflow.collapse("alpha\nbeta\ngamma"), "alpha beta gamma")
        XCTAssertEqual(Reflow.collapse("infor-\nmation"), "information")
        XCTAssertEqual(Reflow.collapse("   \n  \n"), "")
        XCTAssertEqual(Reflow.collapse("a\n\nb"), "a b")
        XCTAssertEqual(Reflow.collapse("one\r\ntwo"), "one two")
    }
}
