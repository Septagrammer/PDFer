import SwiftUI
import PDFerCore
import UIKit

struct ReaderView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var settingsStore: SettingsStore
    let doc: DocumentRef

    var body: some View {
        ReaderContent(model: ReaderModel(doc: doc, repo: library.repo, ocr: library.ocr, settingsStore: settingsStore,
                                         onProgressSaved: { [library] in await library.refresh() }))
    }
}

/// Holds the model in @StateObject so it survives parent re-renders (the model is only
/// built once per screen via the autoclosure).
private struct ReaderContent: View {
    @StateObject private var model: ReaderModel
    @EnvironmentObject var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var showSettings = false
    @State private var showOriginal = false
    @State private var showSearch = false
    @State private var query = ""
    @State private var seeking = false
    @State private var seekPos: Double = 0

    init(model: @autoclosure @escaping () -> ReaderModel) {
        _model = StateObject(wrappedValue: model())
    }

    private var settings: ReaderSettings { settingsStore.settings }
    private var palette: ReaderPalette { settings.theme.palette }

    var body: some View {
        VStack(spacing: 0) {
            if showSearch { searchBar } else { topBar }
            ZStack {
                if showSearch, model.searchState != .idle {
                    searchResults
                } else {
                    pageBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomBar
        }
        .background(palette.backgroundColor.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(settings.theme == .dark ? .dark : .light)
        .alert("Couldn’t save progress", isPresented: Binding(
            get: { model.progressError != nil }, set: { if !$0 { model.dismissProgressError() } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.progressError ?? "") }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(settings: settings, languages: model.languages) { settingsStore.update($0) }
                .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: $showOriginal) {
            OriginalOverlay(model: model) { showOriginal = false }
        }
    }

    /// Exposed as the page indicator's accessibility value so UI tests can verify settings.
    private var settingsSummary: String {
        let s = settings
        return "theme=\(s.theme.rawValue) font=\(s.fontSize) line=\(String(format: "%.1f", s.lineHeightMult)) serif=\(s.serif) justify=\(s.justify) quality=\(s.quality.rawValue) enhance=\(s.enhance)"
    }

    // MARK: bars

    private var topBar: some View {
        HStack(spacing: 4) {
            barButton("chevron.backward", "Back") { dismiss() }
            Text(model.doc.title).font(.headline).foregroundStyle(palette.textColor).lineLimit(1)
            Spacer()
            barButton("magnifyingglass", "Search") { showSearch = true }
            barButton("photo", "View original") { showOriginal = true; model.loadOriginal() }
            barButton("textformat.size", "Text settings") { showSettings = true }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }

    private var searchBar: some View {
        HStack(spacing: 4) {
            barButton("chevron.backward", "Close search") {
                showSearch = false; query = ""; model.clearSearch()
            }
            TextField("Search in document", text: $query)
                .submitLabel(.search)
                .accessibilityIdentifier("searchField")
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.search(query) }
            barButton("magnifyingglass", "Run search") { model.search(query) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }

    private func barButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 44, height: 44)
        }
        .foregroundStyle(palette.textColor)
        .accessibilityLabel(label)
    }

    private var bottomBar: some View {
        HStack {
            barButton("chevron.left", "Previous") { model.prev() }.disabled(model.page <= 0)
            if model.pageCount > 1 {
                // Track the thumb locally while dragging; commit (save + OCR) on release only.
                Slider(value: Binding(get: { seeking ? seekPos : Double(model.page) },
                                      set: { seekPos = $0 }),
                       in: 0...Double(model.pageCount - 1), step: 1) { editing in
                    if editing { seekPos = Double(model.page) }
                    seeking = editing
                    if !editing { model.goTo(Int(seekPos)) }
                }
                .accessibilityIdentifier("pageSlider")
            } else {
                Spacer()
            }
            Text("\(model.page + 1)/\(model.pageCount)")
                .font(.footnote.monospacedDigit()).foregroundStyle(palette.faintColor)
                .accessibilityIdentifier("pageIndicator")
                .accessibilityValue(settingsSummary)
            barButton("chevron.right", "Next") { model.next() }.disabled(model.page >= model.pageCount - 1)
        }
        .padding(.horizontal, 8)
    }

    // MARK: page body

    @ViewBuilder private var pageBody: some View {
        switch model.content {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().tint(palette.textColor)
                Text("Recognizing text…").foregroundStyle(palette.faintColor)
            }
        case .error(let message):
            VStack(spacing: 12) {
                note(message)
                Button("Retry") { model.retry() }.buttonStyle(.bordered)
            }
        case .empty(let message):
            note(message)
        case .ready(let elements):
            ScrollView {
                VStack(alignment: .leading, spacing: CGFloat(settings.fontSize) * 0.6) {
                    ForEach(Array(elements.enumerated()), id: \.offset) { _, el in
                        element(el)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .id(model.page)   // reset scroll position on page change
        }
    }

    @ViewBuilder private func element(_ el: PageElement) -> some View {
        switch el {
        case .heading(let t):
            RichLabel(text: ReaderText.attributed(t, kind: .heading, settings: settings, palette: palette, highlight: model.highlight), identifier: id(t))
                .padding(.top, 10).padding(.bottom, 2)
        case .paragraph(let t):
            RichLabel(text: ReaderText.attributed(t, kind: .body, settings: settings, palette: palette, highlight: model.highlight), identifier: id(t))
        case .formula(let t):
            RichLabel(text: ReaderText.attributed(t, kind: .formula, settings: settings, palette: palette, highlight: model.highlight), identifier: "formula.text")
                .padding(.vertical, 2)
        case .formulaImage(let url, _, _, let alt, let srcLine):
            FormulaImageView(url: url, alt: alt, srcLine: srcLine, settings: settings,
                             highlighted: matchesHighlight(alt)).padding(.vertical, 2)
        case .figure(let url, _, _):
            FigureImage(url: url).padding(.vertical, 4)
        }
    }

    private func matchesHighlight(_ t: String) -> Bool {
        if let q = model.highlight, !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return t.range(of: q, options: searchOptions) != nil
        }
        return false
    }

    /// "paragraph.highlighted" when an active search highlight matches this text.
    private func id(_ t: String) -> String {
        if let q = model.highlight, !q.isEmpty, t.range(of: q, options: searchOptions) != nil {
            return "paragraph.highlighted"
        }
        return "paragraph"
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(palette.faintColor).multilineTextAlignment(.center).padding(32)
    }

    // MARK: search results

    @ViewBuilder private var searchResults: some View {
        switch model.searchState {
        case .idle:
            EmptyView()
        case .indexing(let done, let total):
            VStack(spacing: 12) {
                ProgressView(value: Double(done + 1), total: Double(max(total, 1)))
                Text("Reading pages… \(done + 1)/\(total)").foregroundStyle(palette.faintColor)
            }
            .padding(32)
        case .results(let q, let hits):
            if hits.isEmpty {
                note("No matches for “\(q)”.")
            } else {
                List(hits) { hit in
                    Button {
                        model.openHit(hit, query: q); showSearch = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Page \(hit.page + 1)").font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.textColor)
                            Text(ReaderText.snippet(hit.snippet, query: q, palette: palette))
                        }
                    }
                    .listRowBackground(palette.backgroundColor)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

private struct FigureImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity)
                    .accessibilityLabel("Figure")
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: url) {
            // Decode off the main thread.
            image = await Task.detached { UIImage(contentsOfFile: url.path) }.value
        }
    }
}

// MARK: - settings

private struct SettingsSheet: View {
    let settings: ReaderSettings
    let languages: [String]
    let onChange: (ReaderSettings) -> Void
    @Environment(\.dismiss) private var dismiss

    // Slider movement only updates local display state; settings are written on release.
    @State private var fontSize: Double
    @State private var lineHeight: Double

    init(settings: ReaderSettings, languages: [String], onChange: @escaping (ReaderSettings) -> Void) {
        self.settings = settings
        self.languages = languages
        self.onChange = onChange
        _fontSize = State(initialValue: Double(settings.fontSize))
        _lineHeight = State(initialValue: settings.lineHeightMult)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Text") {
                    VStack(alignment: .leading) {
                        Text("Text size: \(Int(fontSize))pt")
                        Slider(value: $fontSize, in: 13...34, step: 1) { editing in
                            if !editing, Int(fontSize) != settings.fontSize {
                                var s = settings; s.fontSize = Int(fontSize); onChange(s)
                            }
                        }
                        .accessibilityIdentifier("fontSizeSlider")
                    }
                    VStack(alignment: .leading) {
                        Text("Line spacing: \(String(format: "%.1f", lineHeight))×")
                        Slider(value: $lineHeight, in: 1.1...2.2, step: 0.1) { editing in
                            if !editing, abs(lineHeight - settings.lineHeightMult) > 0.001 {
                                var s = settings; s.lineHeightMult = lineHeight; onChange(s)
                            }
                        }
                        .accessibilityIdentifier("lineSpacingSlider")
                    }
                    Picker("Theme", selection: Binding(get: { settings.theme },
                                                       set: { var s = settings; s.theme = $0; onChange(s) })) {
                        ForEach(ReaderTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Serif font", isOn: Binding(get: { settings.serif },
                                                       set: { var s = settings; s.serif = $0; onChange(s) }))
                    Toggle("Justify text", isOn: Binding(get: { settings.justify },
                                                         set: { var s = settings; s.justify = $0; onChange(s) }))
                }
                Section {
                    Picker("Recognition accuracy", selection: Binding(get: { settings.quality },
                                                                      set: { var s = settings; s.quality = $0; onChange(s) })) {
                        Text("Fast").tag(OcrQuality.fast)
                        Text("Best").tag(OcrQuality.best)
                    }
                    .pickerStyle(.segmented)
                    Text(settings.quality == .best
                         ? "Best: applies language correction. Slightly slower, cleaner text on poor scans."
                         : "Fast: skips language correction. Nothing is downloaded on iOS.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle(isOn: Binding(get: { settings.enhance },
                                         set: { var s = settings; s.enhance = $0; onChange(s) })) {
                        VStack(alignment: .leading) {
                            Text("Enhance scan")
                            Text("Straighten tilted scans before OCR").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Recognition") }
                Section {
                    Text(languages.first.map { "Detected language: \(OCRLanguages.displayName($0))" }
                         ?? "Detected language: not detected yet")
                        .accessibilityIdentifier("detectedLanguage")
                    if languages.count > 1 {
                        Text("Also detected: \(languages.dropFirst().map(OCRLanguages.displayName).joined(separator: ", "))")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("secondaryLanguage")
                    }
                } header: { Text("Language") } footer: {
                    Text("The language is detected automatically from the recognized text.")
                }
            }
            .navigationTitle("Text settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - original page overlay

private struct OriginalOverlay: View {
    @ObservedObject var model: ReaderModel
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.9).ignoresSafeArea()
            if let image = model.original {
                ZoomableImage(image: image).ignoresSafeArea()
            } else if model.originalFailed {
                VStack(spacing: 12) {
                    Text("Could not render the original page.").foregroundStyle(.white)
                    Button("Retry") { model.loadOriginal() }.buttonStyle(.bordered).tint(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button(action: onClose) {
                Image(systemName: "xmark").font(.title3).foregroundStyle(.white).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            .padding(8)
        }
    }
}

/// Pinch-to-zoom (1x-6x) and pan via UIScrollView.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 6
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.delegate = context.coordinator
        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.isAccessibilityElement = true
        iv.accessibilityLabel = "Original page"
        sv.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: sv.frameLayoutGuide.leadingAnchor),
            iv.trailingAnchor.constraint(equalTo: sv.frameLayoutGuide.trailingAnchor),
            iv.topAnchor.constraint(equalTo: sv.frameLayoutGuide.topAnchor),
            iv.bottomAnchor.constraint(equalTo: sv.frameLayoutGuide.bottomAnchor),
        ])
        context.coordinator.imageView = iv
        let dbl = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        dbl.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dbl)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var imageView: UIImageView?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            sv.setZoomScale(sv.zoomScale > 1.01 ? 1 : 3, animated: true)
        }
    }
}
