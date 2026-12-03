# PDFer

An Android and iPhone/iPad app for reading PDFs, including badly scanned ones.
Text is recognized directly on the device, column order is preserved, and the
page is shown as a convenient reflowed text with images, search and reading
settings. An "original" button shows the source page.

## Features

- Open a PDF from the system file picker or via "Open with".
- Recognition of 22 languages with automatic detection of the document language:
  Arabic, Czech, Danish, German, English, Spanish, Finnish, French, Hindi,
  Indonesian, Italian, Japanese, Korean, Dutch, Polish, Portuguese, Romanian,
  Russian, Swedish, Turkish, Ukrainian, Vietnamese. Arabic is shown
  right-to-left.
- Columns, tables, headings, simple formulas and images on the page.
- Full-text search, last-page saving, viewing the original.
- Light, sepia and dark themes, text size and spacing, serif font, justified
  alignment.

## Platforms

- **Android** (8.0+): recognition via Tesseract. The English, Russian, Ukrainian
  and Czech models are bundled; other languages and the Best mode are downloaded
  on demand. Offline, the app reads with what it has and offers to retry the
  download.
- **iOS** (17+): recognition via Apple Vision, nothing is downloaded. Fast and
  Best differ only in language correction. Finnish and Hindi are available on
  newer iOS versions.

## Data

An imported PDF is stored only in the app's private storage. The library is
committed atomically before a document appears in the UI; re-importing the same
bytes does not create a duplicate. The recognition cache is deleted together
with the document. Deletion requires confirmation.

## Shared core

Page analysis (rendering, recognition, columns, headings, formulas) is split into
two libraries inside the repository: the Gradle module `pdfcore/` and the Swift
package `ios/PDFerCore`. They are used by the app itself and by Lectus, which
includes this repository as a git submodule. Storage, settings, cache, search and
UI stay in the app.

## Build and tests

Android: requires the Android SDK and JDK 21. From the iCloud copy of the
repository, build via a temporary copy (see `CLAUDE.md`):

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@21
./gradlew :app:assembleDebug :app:testDebugUnitTest :pdfcore:testDebugUnitTest
./gradlew :app:connectedDebugAndroidTest :pdfcore:connectedDebugAndroidTest   # needs an emulator or device
```

iOS: requires Xcode and XcodeGen:

```sh
cd ios
xcodegen generate          # creates PDFer.xcodeproj (not stored in git)
xcodebuild -project PDFer.xcodeproj -scheme PDFer \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath "$TMPDIR/pdfer-dd" build test
```

The tests include quality measurements on synthetic "scans" (skew, noise, blur,
JPEG) with known text: recognition error rates per language, column order,
tables, formulas, headings and images.

## Limitations

- Tested on the Android emulator and iOS simulator; quality has not been measured
  on real devices or on real paper scans.
- Complex formulas may be shown as a fragment of the source page. Search over them
  uses the recognized text and may miss a distorted character.
- On iOS, PDFer uses the system Czech dictionary to restore diacritics when a
  single candidate fits. Some háčeks are still lost.
- Bulgarian, Croatian, Estonian, Greek, Hungarian, Latvian, Lithuanian, Slovak
  and Slovenian are not yet supported.

## License

[PolyForm Noncommercial 1.0.0](LICENSE). Use, modification and distribution are
permitted for noncommercial purposes only, under its terms.
