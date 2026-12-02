# PDFer

Android + iOS app for comfortably reading PDFs - including badly scanned ones. OCRs each
page on-device (Tesseract on Android, Apple Vision on iOS, see `## iOS app`), detects
columns, and reflows the recognized text into a clean, adjustable reading view
(font/size/spacing/theme). A "view original" button shows the raw scanned page.
Personal project. Both platforms must keep feature parity; OCR language set and
post-OCR text rules are specified once in `## OCR languages` below.

## Stack
- Kotlin + Jetpack Compose, MVVM, no DI framework. Two modules: `:app` (storage, settings,
  cache formats, search, UI) and `:pdfcore` (page analysis library, see `## Shared core`).
- minSdk 26, compileSdk/targetSdk 35.
- OCR: `cz.adaptech.tesseract4android:tesseract4android:4.9.0` (via **JitPack**, not
  Maven Central - the `maven { url "https://jitpack.io" }` repo in settings.gradle.kts
  is required).
- PDF rendering: Android `PdfRenderer` (needs a seekable fd → docs are copied into
  app storage on import).
- Languages: 22, auto-detected (see `## OCR languages`).
  - FAST (default): tessdata_fast for eng/rus/ukr/ces bundled in
    `pdfcore/src/main/assets/tessdata/`; other languages and `script/*` detection models are
    downloaded on demand into `filesDir/tessdata/`.
  - BEST: tessdata_best downloaded per language on demand into `filesDir/best/tessdata/`.
    Needs INTERNET permission. All downloads: one serialized path, temp file + fsync +
    atomic rename, fail-closed, Retry UI; offline = non-blocking banner, degraded read is
    never cached.
  - Language ID for Latin scripts: Google ML Kit Language ID (on-device, ~+7.5 MB APK),
    pure-Kotlin fallback classifier.

## Shared core (2026-12-02)

Page analysis lives in two libraries inside this repo. PDFer uses them, and Lectus (the TTS
reader) includes this repo as a git submodule and builds the same sources. A change to their
public API or behavior changes Lectus PDF import too.

- Android: Gradle module `pdfcore/` (`com.android.library`, package `com.pavlo.pdfer.core`):
  `PagePipeline` (+ `AnalyzedPage`/`AnalyzedPara`), `TessManager`, `PdfPageSource`, `ImagePrep`,
  `ColumnSplitter`, `TableFinder`, `FigureFinder`, `FormulaComplexity`, `MathText`, `Reflow`,
  `OcrDebris`, `ScriptText`, `CzechText`, `LanguageDetector`, `LanguageId`, `Languages`,
  `TextPara`, `OcrQuality`, the bundled `tessdata` assets and the `INTERNET` permission.
  `pdfcore/build.gradle.kts` must stay self-contained (plugins by id without versions, literal
  dependency coordinates, no version catalog): Lectus includes the directory into its own
  build (AGP 8.7.0, Kotlin 2.0.21, Gradle 8.10.2).
  A consumer app must add the JitPack repository and `androidResources { noCompress +=
  "traineddata" }`; R8 keep rules for tesseract4android ship in `pdfcore/consumer-rules.pro`.
- iOS: local Swift package `ios/PDFerCore` (no dependencies): `PdfPageSource`, `PixelImage`,
  `ImagePrep`, `ColumnSplitter`, `FigureFinder`, `OCREngine` (+ `ParagraphBuilder`),
  `OCRLanguages` (+ `LanguageDetector`), `Reflow`, `MathText`, `FormulaComplexity`,
  `CzechRepair`, `CoreModels` (`PxRect`, `TextPara`, `OcrQuality`) and `PageAnalyzer`
  (`HeadingDetector`, `ResolvedPara`, `PageAnalysis`). `PageAnalyzer.analyze` does render
  through figure detection with no repository or file I/O.
- The apps keep `LibraryRepository`, settings, `DocumentRef`, `PageElement`,
  `StoredPage`/`StoredElement`, search and UI. In the notes below, `data/X` for a type listed
  above now means `pdfcore/.../core/X` (Android) or `PDFerCore/Sources/PDFerCore/X` (iOS).
- Tests that need `internal` members of moved Android code live in `pdfcore/src/test` and
  `pdfcore/src/androidTest`. iOS tests stay in `PDFerTests` and use
  `@testable import PDFerCore` through the host app; do not link the package into
  `PDFerTests` (it would duplicate the module).

## Toolchain gotcha
AGP 8.7 does NOT work with the machine default JDK (25/26). **Build with JDK 21**
(Homebrew `openjdk@21`; the old temurin-21 path is gone since the 2026-11 macOS update):
```
export JAVA_HOME=/opt/homebrew/opt/openjdk@21
./gradlew :app:assembleDebug
```
Android SDK lives at `/opt/homebrew/share/android-commandlinetools` (Homebrew); path
is in `local.properties`. Emulator AVD: `pdfer35` (android-35 google_apis arm64).
macOS rejects Java clonefile of resources/assets from this iCloud checkout: build from a
byte-for-byte copy, e.g. `rsync -a --exclude build --exclude .gradle --exclude ios --exclude .git ./ $TMPDIR/pdfer-android/`,
then run Gradle there and delete the copy.

## Run on emulator
```
/opt/homebrew/share/android-commandlinetools/emulator/emulator -avd pdfer35 -no-snapshot &
adb wait-for-device
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.pavlo.pdfer/.MainActivity
```
Open a PDF from another app (or push one and fire a VIEW intent with
`--grant-read-uri-permission`).

## Architecture
- `data/TessManager` - FAST + BEST engines (one TessBaseAPI each, lazy), mutex-
  serialized, PSM_AUTO (auto column/layout detection → reading-order text). Copies
  fast traineddata out of assets; downloads best on demand. BEST falls back to FAST if
  not yet downloaded, so recognition never hard-fails.
- `data/ImagePrep` - pure-Kotlin scan enhancement (no OpenCV): grayscale, deskew
  (projection-profile angle search ±4°, `estimateSkewDegrees`/`rotate`), Otsu
  `binarize`. Big accuracy win on tilted/noisy scans.
- `data/FigureFinder` - detects figure/photo regions on the (deskewed) page so they
  can be shown as images instead of OCR'd. Pixel-based (Tesseract4Android exposes no
  block typing): "figure content" = pixels OUTSIDE recognized text boxes that are dark
  ink OR mid-gray continuous tone; grouped on a coarse cell grid; only large, densely-
  filled blocks survive. Returns bounding rects.
- `data/Layout` - `TextPara` (box+text), `PageElement` (Paragraph | Formula | Figure),
  and the serializable `StoredPage`/`StoredElement` cache form.
- `data/MathText` - `isFormulaLike(text)` classifies a recognized line as a formula by
  math-symbol/digit density and low prose-word count (rendered monospaced, kept as text,
  NOT imageified). `toSegments(text)` splits `^`/`_` into super/subscript runs so powers
  render as real raised exponents (a² not a^2); the reader's `mathStyled()` turns those
  into `BaselineShift` spans, applied to formulas always and to prose when no search
  highlight is active. In formula context (`primeAsSuper=true`) a prime/apostrophe
  directly before a digit is treated as a misread caret (scans often OCR "^" as "'"),
  so "b'2" → b² — but standalone primes (f') and prose ("'90s") stay literal. Languages: the multi-lang LSTM model handles Ukrainian
  mixed with English words in one pass. NOTE: the legacy `equ` math model was tried and
  REMOVED — it mangled clean input (e.g. "1 + 2 = 3" → "↿⊹∑∶∂"); formulas use the main
  engine, so simple ones are accurate but exotic symbols (∫∑√, sub/superscripts) degrade.

### Figure pipeline (reflow keeps pictures)
The page is rendered in COLOR, deskewed in color (`ImagePrep.rotate` by the estimated
angle) so figure crops keep their original colors but are straightened; a binarized
copy is made ONLY for OCR. `TessManager.recognizeParas` returns paragraphs with boxes
in reading order; `FigureFinder` finds image regions; each figure is cropped from the
aligned color page (saved as PNG) and interleaved among paragraphs by vertical
position. The reader renders `PageElement.Paragraph` as text and `PageElement.Figure`
as an inline `Image`. A pure-image page (no text) shows as just the picture.
### Columns (reading order)
`data/ColumnSplitter.analyze` builds a vertical ink profile over the page BODY (skips
the top ~18% so a full-width title doesn't fill the gutters), max-filter-smooths it to
bridge within-column gaps, and cuts columns at wide low-ink gutters (relative threshold
~12% of the median column ink → adapts sparse/dense). It also returns a `headerBottomPx`
band (the spanning title), OCR'd full-width above the columns. `ReaderViewModel.ocrLayout`
OCRs the header then each column band left-to-right and concatenates — guaranteeing order,
since Tesseract's PSM_AUTO reads straight across columns when their lines align. Handles
2–6 columns on clean input (instrumented). **Limitation:** on heavily degraded sparse
multi-column scans (noise + skew) the split can still be imperfect and fall back to
PSM_AUTO ordering; 2-column works well, 4–6 best-effort.

### Headings
`TessManager.recognizeParas` measures each paragraph's line height from its text-line
boxes. `ReaderViewModel` flags a paragraph as a heading vs the **body median** (computed
from multi-line paragraphs only, so single-line titles don't skew it): heading if it's
clearly taller (≥1.3×) OR a short standalone line (< 60% of body width) that is at least
slightly taller (≥1.05×). Rendered larger + bold (`PageElement.Heading`). OCR line-height
is noisy, so very small heading/body size ratios may be missed — document titles are
reliably caught.

- `data/PdfPageSource` - renders a page to a bitmap at ~300dpi (capped 3000px).
- `data/Reflow` - collapses hard line wraps within each paragraph, repairs end-of-line
  hyphenation.
- `data/LibraryRepository` - imports (validated temporary copy + SHA-256 id), recents
  (`library.json`), last-page, and the per-page caches **keyed by variant**
  (`<quality>_<e0|e1>`). All library mutations are serialized; the index is atomically
  committed before UI state is published, and logical deletion commits its index change
  before best-effort file cleanup:
  the page layout `cacheDir/ocr/<id>/<page>_<variant>.json` (paragraphs + figure refs)
  and figure crops `<page>_<variant>_img<n>.png`. A layout cache entry is treated as a
  miss if any referenced crop file is gone. (The older plain-text `…_<variant>.txt`
  helpers remain for tests.)
- `data/SettingsStore` - reader settings via DataStore: font size, line spacing,
  `serif`, `theme` (default **LIGHT/white**), `quality` (FAST/BEST), `enhance`, and
  `justify` (default **off** — ragged-right; toggle in the settings sheet).
  `ReaderSettings.ocrVariant` builds the cache key (justify/theme don't affect it).
  The reader renders multiplication `*` as a tight middle dot via
  `MathText.withMultiplicationDots` ("a * b" → "a·b", no surrounding spaces).
- `ui/ReaderViewModel` - observes settings (re-OCRs current page when quality/enhance
  changes), cache-first per-page OCR, **background prefetch of adjacent pages**, best-
  model download state, and **full-text search** (OCRs all pages on first query with
  progress, returns page+snippet hits, drives match highlighting).
- `ui/ReaderScreen` - reflow display with match highlighting, search bar + results,
  settings sheet (scrollable), zoomable original overlay. Render calls are serialized
  through a Mutex in the VM (PdfRenderer allows only one open page at a time).

## OCR languages (both platforms, 2026-11-27)

Set: the Lectus TTS language list minus what Apple Vision cannot read (bg hr et el hu lv lt
sk sl, deferred) = 22: `ar cs da de en es fi fr hi id it ja ko nl pl pt ro ru sv tr uk vi`.
Shared ground truth + codes: `testdata/ocr-languages.json` (bundled into iOS tests via
project.yml, into Android androidTest assets via a sourceSets entry; never duplicate it).
No language picker: detection is automatic, read-only "Detected language: X" in settings.
- Detection: once per document on page 1, stored as `DocumentRef.languages` (optional,
  old `library.json` loads). Later pages use those languages (+ en secondary); a page is
  re-detected when its script/language disagrees or confidence is low.
  - iOS: Vision `automaticallyDetectsLanguage` pass, then per-paragraph
    `NLLanguageRecognizer` constrained to the 22 (`Data/OCRLanguages.swift`). Vision
    languages are filtered at runtime (fi/hi exist only on newer iOS).
  - Android: tesseract4android has no OSD, so detection is by recognition with
    `script/*` models (Latin, Cyrillic, Arabic, Devanagari, Japanese, Hangul) + ML Kit
    Language ID for Latin (`data/LanguageDetector.kt`, `LanguageId.kt`, `Languages.kt`).
    English-only docs keep the eng+rus+ukr+ces engine (eng-only measured worse).
- Cache variant includes the language set, so old 4-language caches miss.
  Both platforms also append a pipeline version (p2 for searchable formula crops).
- Shared post-OCR rules (keep identical; change both platforms together):
  - Czech (`CzechText`), only when `cs` detected and the text has a Czech letter
    (ěščřžůťďň): d/t/l + apostrophe-like (' ’ ` ´ ʼ) + letters → ď/ť/ľ (English suffixes
    s t d m ll re ve excluded); Ñ→Ň ñ→ň Ş→Š ş→š Ț→Ť ț→ť İ→Í. No dictionary guessing.
  - Fullwidth ASCII (U+FF01–FF5E) folds to ASCII in lines without CJK/Hangul.
  - Formula-like lines need ≥1.6× body line height to become headings (prose: 1.3×).
  - `isFormulaLike` is false with ≥2 Han/kana/Hangul/Arabic/Devanagari letters.
  - Reflow: CJK joins without spaces (Hangul keeps word spaces); hyphen repair only
    between Latin/Cyrillic letters. RTL (Arabic) paragraphs render RTL incl. justify;
    multi-column RTL pages read columns right-to-left.
  - Search folds case/diacritics/width (+ Arabic marks/alef on Android), CJK substring
    match, snippets/highlights snap to grapheme clusters.
  - ColumnSplitter: a header row spans the gutter only with ≥3 dark pixels there
    (Android: max(3, gutterWidth/25)).
  - Android only (Tesseract-specific): Cyrillic↔Latin look-alike repair
    (`ScriptText.repairLookalikes`), rule-line/box debris removal (`OcrDebris`),
    tiny low-confidence fragment drop + weak-line re-read for non-Latin scripts,
    decimal points survive despeckle.
- Measured (synthetic pages from the shared sentences, clean + scan-degraded):
  all 22 detected correctly on both platforms. CER ≤ 0.03 for most languages; weakest:
  iOS fi scan 0.065, cs scan 0.051; Android hi clean 0.029 (FAST), ar clean 0.028,
  ja clean 0.024. On the separate 12-page Czech corpus, the iOS 27.2 system spelling
  dictionary raised diacritic recall from 0.814 to 0.886 on iPhone 17. Correction
  requires a single valid candidate. Without the dictionary the original word is kept.
  Czech upscaling is disabled by default. Android BEST uses multiple recognition
  scales for Devanagari and Arabic. On the Hindi clean fixture BEST CER fell from
  0.058 to 0, while FAST retained its single-scale result of 0.029.
- Complex formula elements store a crop, recognized text and source line height.
  Search uses the text and the reader scales and themes the crop at display time.
  On iOS a low-confidence inline expression can remain text when the embedded
  PDF line or a second recognition of the crop confirms it and no fraction bar
  or neighbouring ink indicates a larger expression. On the formula fixture,
  four complex expressions produced four crops on both clean and degraded pages.
  Of the simple expressions found, 100% stayed text on the clean page and 60%
  on the degraded page. Czech dictionary repair skips numeric rows of names.

## Verified on emulator (2026-06-28)
Enhance gives a large accuracy jump on a deliberately tilted+noisy two-column test
scan. Best is cleaner still. Column reading order, RU/UA/EN OCR, search+highlight,
prefetch, variant cache, live theme all working.

## Tests
JDK 21 for all gradle commands (see toolchain gotcha above).
Run 2026-12-02 after the core extraction, AVD `pdfer35`: 121 JVM (28 `:app` + 93 `:pdfcore`)
and 102 instrumented (95 `:app` + 7 `:pdfcore`), all green. Commands:
`./gradlew :app:testDebugUnitTest :pdfcore:testDebugUnitTest` and
`./gradlew :app:connectedDebugAndroidTest :pdfcore:connectedDebugAndroidTest`.
Independent full run 2026-11-27 on AVD `pdfer35`: 109 JVM + 87 instrumented, all green
(incl. `QualityBenchmarkTest`, `CzechDiacriticsBenchmarkTest`, `LanguageBenchmarkTest` for
all 22 languages, `MultiLangPagesTest`, `ModelProvisioningTest`, `HindiScriptTest`,
`ReaderLanguageUiTest`; benchmarks log `BENCH`/`LANG` lines to logcat).
- Unit (JVM, fast): `./gradlew :app:testDebugUnitTest` — originally 51 tests. Pure logic:
  `Reflow.paragraphs`/`collapse`, `ReaderSettings.ocrVariant`, `buildSnippet`
  (`data/SearchText.kt`), `StoredPage` serialization, `MathText.isFormulaLike` +
  `toSegments` (super/subscript splitting).
- Instrumented (needs a running emulator/device): `./gradlew :app:connectedDebugAndroidTest`
  — 40 tests, incl. `ColumnAndHeadingTest` (2/3/4/6-column split + left→right order,
  single column not split, larger title detected as heading), `PdfPageSource`, `ImagePrep`
  (deskew angle sign, binarization),
  `FigureFinder` (detects a continuous-tone block, ignores sparse text), `TessManager`
  (real FAST OCR, BEST→FAST fallback, Ukrainian+English mixed, simple formula as text),
  `LibraryRepository` (import, text + layout cache, variant isolation, missing-crop
  invalidation, delete), `SettingsStore` round-trip, and a `LibraryScreen` Compose smoke
  test. Run a single class with
  `-Pandroid.testInstrumentationRunnerArguments.class=<FQN>` (`--tests` is NOT supported
  for connected tests). The FAB text sits under a ClearAndSetSemantics node → match it
  on the unmerged tree in Compose tests.

## Review/fix pass (2026-06-28)
A 4-agent review + test-writing pass hardened the VM/UI: superseded page-flips no
longer paint stale text (guard `isActive`/`index`, don't swallow `CancellationException`);
OCR/search/prefetch run on `Dispatchers.Default` (cache reads were on the main thread);
the "view original" bitmap is recycled; import failures (picker + VIEW intent) no longer
crash or hang; `onNewIntent` handles a second "open PDF"; Error pages can be retried;
search highlight clears on manual paging; the page slider commits on release only;
deskew score is normalized; best-model download cleans up `.part` files.

## Logic audit (2026-08-21)
Library writes now have one mutex-protected commit boundary, simultaneous imports dedupe
by content id, and persisted progress is clamped to valid page bounds. Deletion requires
confirmation. Stale original-page renders and stale OCR errors cannot replace a newer
page. An external `ACTION_VIEW` import now reports a failure instead of silently staying
on the previous screen. The required device checks are still: delete cancel/confirm,
revoked VIEW URI, and changing page while original rendering is in progress.

## Logic audit (2026-10-03)
Progress persistence runs on `Dispatchers.IO` and only the latest page request remains
eligible to save. Settings sliders keep transient values in Compose state and write
DataStore only on release. OCR model provisioning is serialized and fail-closed: a model
is published only after its temporary file is synced and atomically renamed, and a failed
Best download exposes an explicit retry. The
repository resolves deletion cleanup from its canonical stored record. Compilation and device verification were pending at that review; see the delivery checks below.

## Next ideas (not done)
- Adaptive (Sauvola) binarization for unevenly-lit scans; despeckle.
- Persist a search index so re-search across sessions is instant.
- Reading progress sync / bookmarks; share/export recognized text.

## Pending-change review and delivery checks (2026-11-10)

The pending fixes are retained. VIEW imports now keep a stable request identity until
completion, so the effect does not cancel itself before navigating; cancellation is
not shown as an import error. Original-page rendering retains bitmap ownership inside
the worker and recycles it even if cancellation discards the dispatch result.
Progress-write failures show a separate reader dialog without crashing or replacing
OCR content. Instrumented regressions cover successful/invalid VIEW imports and
failed index commit without publishing unpersisted state.

Validation: `:app:assembleDebug :app:testDebugUnitTest :app:assembleDebugAndroidTest`
passed with JDK 21; 51 JVM tests passed. The current source was copied byte-for-byte
into a temporary directory for this run because macOS rejects Java clonefile of
resources/assets from this iCloud checkout. The temporary copy was removed afterwards.
Both application and instrumented-test APKs built, but instrumented tests and UI flows
were not run: no connected Android device or configured AVD was available. Pending
manual checks include delete cancel/confirm, revoked VIEW URI, rapid page changes while
rendering the original, settings slider persistence, Best retry and storage failure UI.

Delivery: implementation commit `79ea4a5` was pushed to `origin/main`.
Installation was not performed: `adb devices` and `emulator -list-avds` returned
no devices or configured AVDs. Device verification and installation remain pending.

## iOS app (`ios/`, added 2026-11-25)

SwiftUI, iOS 17+, no third-party deps. Project is generated: `cd ios && xcodegen generate`
(`PDFer.xcodeproj` is gitignored; `ios/PDFer/Info.plist` is committed). Bundle id
`com.pavlo.pdfer`. Swift 5 language mode, minimal strict concurrency.
Build + test (any simulator, e.g. iPhone 17 on iOS 27.2 with Xcode 27.2; DerivedData in
system temp because the checkout is on iCloud; iCloud may create `PDFer 2.xcodeproj`
duplicates of the generated project, they are gitignored and safe to delete):
```
cd ios && xcodegen generate
xcodebuild -project PDFer.xcodeproj -scheme PDFer -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath "$TMPDIR/pdfer-dd" build test
```
`PDFerTests` has 123 XCTest cases (ports of the JVM tests plus library actor, imaging, heading rule,
multilingual pipeline, Vision OCR smoke, OCR text sanitizer, reader progress callback, Czech
diacritics benchmark, `QualityBenchmarkTests` on scan-degraded synthetic pages via `ScanSim`,
`LanguageOCRTests` for all 22 languages, `LanguageRulesTests`).
`PDFerUITests` has 14 XCUITest scenarios (incl. `LanguageUITests`: Arabic RTL, Japanese,
Hindi + "Detected language") that drive the real app (empty library, import + page
nav + slider, search with progress/highlight/clear-on-paging, settings + persistence across
relaunch, original-page overlay, last-page persistence, delete cancel/confirm, invalid file alert,
Inbox "Open in" cleanup, landscape + accessibility Dynamic Type). They are seeded by DEBUG-only
launch hooks in `PDFer/UITestHooks.swift` (`-uiTestReset`, `-uiTestImport <path>`,
`-uiTestInbox <path>`, `-uiTestStatus <path>`) that call the production `LibraryModel.importPDF`;
the fixture PDF is generated by the test into `/tmp/pdfer-uitest`. Set
`TEST_RUNNER_PDFER_SHOTS_DIR=<dir>` to also write screenshots there. The page indicator's
accessibility value carries a settings summary so tests can check settings.
Verified on the iOS 27.2 simulator (2026-11-27, independent full run: 123 + 14 green). Still unverified: real device, real
file-provider/security-scoped picker, share-sheet "Open in" delivery (only the Inbox path is
simulated), VoiceOver, memory/performance on large scans, scanned (non-digital) PDFs.

Since 2026-12-02 the analysis files live in the `ios/PDFerCore` package (see `## Shared core`);
`Data/PagePipeline` is now cache + document languages + crops + save around
`PageAnalyzer`. Full scheme run after the extraction: 173 unit + 17 UI tests green on the
iOS 27.2 simulator. Standalone package build:
`cd ios/PDFerCore && xcodebuild -scheme PDFerCore -destination 'generic/platform=iOS Simulator' build`.

Architecture map (`ios/PDFer/`, written before the extraction):
- `Data/Models` - `DocumentRef`, `PxRect`, `TextPara`, `PageElement`, `StoredPage`/`StoredElement`
  (Codable; `image` is a file name relative to the page cache dir, not an absolute path),
  `ReaderSettings` (+`ocrVariant`), `ReaderTheme`, `OcrQuality`.
- `Data/Reflow`, `MathText`, `SearchText` - straight ports (`buildSnippet` uses Character offsets).
- `Data/PixelImage` - RGBA `[UInt32]` buffer; CoreGraphics only for resample/rotate/PNG.
  `ImagePrep` (gray, deskew +-4 deg, Otsu), `ColumnSplitter`, `FigureFinder` operate on it.
- `Data/OCREngine` - actor around Vision; returns lines with top-left pixel boxes.
  `ParagraphBuilder` groups lines into paragraphs (row merge, gap, indent, height change).
- `Data/PdfPageSource` - actor, PDFKit `thumbnail` at ~300dpi capped 3000px.
- `Data/PagePipeline` - `HeadingDetector` + cache-first page layout (render, deskew color,
  binarize for OCR, header band + columns, figures cropped from the color page).
- `Data/LibraryRepository` - actor: validated temp copy + SHA-256 id, dedupe, atomic
  `library.json` committed before publishing, clamped last page, delete from canonical record;
  layout cache in Caches/ocr/<id>/<page>_<variant>.json + `_img<n>.png`, miss if a crop is gone.
  The index writer is injectable for failure tests.
- `Data/SettingsStore` - UserDefaults; sliders commit on release.
- `UI/` - `LibraryView`/`LibraryModel` (fileImporter, onOpenURL, delete confirmation),
  `ReaderView` (bars, settings sheet, zoomable original, search) and `ReaderModel` (request
  identity guards, prefetch, search, progress-error alert), `ReaderText` (UITextView/TextKit
  rich text: justify widens word gaps only + hyphenation, RTL, super/subscripts, highlight).
  UILabel was dropped because its justification spread letters apart.
- OCR input: Vision gets the deskewed GRAYSCALE page; the binarized copy is used only for
  column analysis (measured: binarized vs gray gave no consistent Vision win).

Limitations vs Android:
- No Tesseract and no model download. Vision `.fast` lacks most non-Western languages, so
  FAST and BEST both use `.accurate`; BEST = language correction on, FAST = off.
- Vision gives line boxes only: paragraph grouping and heading detection are heuristics and
  differ from Tesseract's block analysis. Vision has no Greek model (α β π Σ read as Latin).
- Documents are copied, not opened in place (`LSSupportsOpeningDocumentsInPlace=NO`).
- Not device-tested; verified on the simulator only (see above for what is unverified).
- Settings sheet is full-height only (`presentationDetents([.large])`).
