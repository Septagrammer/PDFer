import XCTest
@testable import PDFer
@testable import PDFerCore

final class MathTextTests: XCTestCase {
    func testDetectsEquations() {
        XCTAssertTrue(MathText.isFormulaLike("E = mc^2"))
        XCTAssertTrue(MathText.isFormulaLike("a^2 + b^2 = c^2"))
        XCTAssertTrue(MathText.isFormulaLike("x = (-b ± √(b^2 - 4ac)) / 2a"))
        XCTAssertTrue(MathText.isFormulaLike("∫ f(x) dx = F(b) - F(a)"))
        XCTAssertTrue(MathText.isFormulaLike("Σ(i=1..n) i = n(n+1)/2"))
    }

    func testRejectsProse() {
        XCTAssertFalse(MathText.isFormulaLike("This is a normal sentence about science."))
        XCTAssertFalse(MathText.isFormulaLike("See equation (3) below for details and context."))
        XCTAssertFalse(MathText.isFormulaLike("Привіт world, це звичайне речення."))
        XCTAssertFalse(MathText.isFormulaLike("Hello, world!"))
    }

    func testRejectsEmptyAndTooShort() {
        XCTAssertFalse(MathText.isFormulaLike(""))
        XCTAssertFalse(MathText.isFormulaLike("  "))
        XCTAssertFalse(MathText.isFormulaLike("ok"))
    }

    func testPlainTextWithoutSymbolsIsNotFormula() {
        XCTAssertFalse(MathText.isFormulaLike("alpha beta gamma delta"))
    }

    private func seg(_ t: String, _ s: Script) -> MathSegment { MathSegment(t, s) }

    func testSimplePowerBecomesSuperscript() {
        XCTAssertEqual(MathText.toSegments("a^2"), [seg("a", .normal), seg("2", .sup)])
    }

    func testMultiplePowers() {
        XCTAssertEqual(MathText.toSegments("a^2 + b^2 = c^2"), [
            seg("a", .normal), seg("2", .sup), seg(" + b", .normal), seg("2", .sup),
            seg(" = c", .normal), seg("2", .sup),
        ])
    }

    func testMultiDigitExponentAndBraces() {
        XCTAssertEqual(MathText.toSegments("10^23"), [seg("10", .normal), seg("23", .sup)])
        XCTAssertEqual(MathText.toSegments("x^{n+1}"), [seg("x", .normal), seg("n+1", .sup)])
    }

    func testParenthesizedExponentKeepsParens() {
        XCTAssertEqual(MathText.toSegments("e^(i pi)"), [seg("e", .normal), seg("(i pi)", .sup)])
    }

    func testSubscriptAndLetterExponent() {
        XCTAssertEqual(MathText.toSegments("m_1"), [seg("m", .normal), seg("1", .sub)])
        XCTAssertEqual(MathText.toSegments("x^n"), [seg("x", .normal), seg("n", .sup)])
    }

    func testLoneCaretWithSpaceStaysLiteral() {
        XCTAssertEqual(MathText.toSegments("3 ^ 4"), [seg("3 ^ 4", .normal)])
    }

    func testPlainTextHasOneNormalSegment() {
        XCTAssertEqual(MathText.toSegments("hello world"), [seg("hello world", .normal)])
    }

    func testPrimeBeforeDigitIsPowerInFormulaMode() {
        XCTAssertEqual(MathText.toSegments("b'2", primeAsSuper: true), [seg("b", .normal), seg("2", .sup)])
        XCTAssertEqual(MathText.toSegments("b’2", primeAsSuper: true), [seg("b", .normal), seg("2", .sup)])
    }

    func testPrimeStaysLiteralInProseMode() {
        XCTAssertEqual(MathText.toSegments("the '90s"), [seg("the '90s", .normal)])
        XCTAssertEqual(MathText.toSegments("b'2"), [seg("b'2", .normal)])
    }

    func testStandalonePrimeNotConvertedEvenInFormulaMode() {
        XCTAssertEqual(MathText.toSegments("f'", primeAsSuper: true), [seg("f'", .normal)])
    }

    func testMultiplicationBecomesTightMiddleDot() {
        XCTAssertEqual(MathText.withMultiplicationDots("a * b"), "a·b")
        XCTAssertEqual(MathText.withMultiplicationDots("a*b"), "a·b")
        XCTAssertEqual(MathText.withMultiplicationDots("m  *  c"), "m·c")
        XCTAssertEqual(MathText.withMultiplicationDots("G* (ml * 112)"), "G·(ml·112)")
        XCTAssertEqual(MathText.withMultiplicationDots("E=m * c^2"), "E=m·c^2")
    }

    func testTextWithoutAsteriskUnchanged() {
        XCTAssertEqual(MathText.withMultiplicationDots("hello world"), "hello world")
    }
}
