// swift-tools-version: 5.9
import PackageDescription

/// PDF page analysis shared by PDFer and other apps: render a page, OCR it with Vision and
/// return ordered paragraphs (headings, formulas) plus figure rectangles. No storage or UI.
let package = Package(
    name: "PDFerCore",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "PDFerCore", targets: ["PDFerCore"]),
    ],
    targets: [
        .target(name: "PDFerCore", path: "Sources/PDFerCore"),
    ],
    swiftLanguageVersions: [.v5]
)
