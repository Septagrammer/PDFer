import XCTest
@testable import PDFer

final class StoredPageTests: XCTestCase {
    func testRoundTripsTextAndImageElements() throws {
        let page = StoredPage(elements: [
            StoredElement(text: "hello world"),
            StoredElement(image: "0_fast_e1_img0.png", w: 640, h: 480),
            StoredElement(text: "Title", heading: true),
            StoredElement(text: "E = mc^2", formula: true),
        ])
        let decoded = try JSONDecoder().decode(StoredPage.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(decoded, page)
        XCTAssertNil(decoded.elements[0].image)
        XCTAssertEqual(decoded.elements[1].w, 640)
        XCTAssertNil(decoded.elements[1].text)
    }
    func testToleratesUnknownAndMissingKeys() throws {
        let json = #"{"elements":[{"text":"x","futureField":123}]}"#
        let decoded = try JSONDecoder().decode(StoredPage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.elements.single?.text, "x")
        XCTAssertFalse(decoded.elements[0].heading)
    }
    func testToElements() {
        let dir = URL(fileURLWithPath: "/tmp/x")
        let els = StoredPage(elements: [
            StoredElement(text: "H", heading: true), StoredElement(text: "F", formula: true),
            StoredElement(text: "P"), StoredElement(image: "a.png", w: 3, h: 4), StoredElement(),
        ]).toElements(dir: dir)
        XCTAssertEqual(els, [.heading("H"), .formula("F"), .paragraph("P"),
                             .figure(url: dir.appendingPathComponent("a.png"), width: 3, height: 4)])
    }
}

extension Array {
    var single: Element? { count == 1 ? first : nil }
}
