import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var settings: SettingsStore
    @State private var showPicker = false
    @State private var pendingDelete: DocumentRef?

    var body: some View {
        NavigationStack(path: $library.path) {
            ZStack(alignment: .bottom) {
                if library.docs.isEmpty && !library.importing {
                    Text("No documents yet.\nTap “Open PDF” to add one.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                } else {
                    List {
                        ForEach(library.docs.sorted { $0.lastOpenedAt > $1.lastOpenedAt }) { d in
                            row(d)
                        }
                    }
                    .listStyle(.plain)
                    .safeAreaPadding(.bottom, 72)
                }
                if library.importing {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Importing…")
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .frame(maxHeight: .infinity)
                }
                Button {
                    showPicker = true
                } label: {
                    Label("Open PDF", systemImage: "plus")
                        .font(.headline)
                        .padding(.horizontal, 22).padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Capsule())
                .padding(.bottom, 16)
                .accessibilityIdentifier("openPDF")
            }
            .navigationTitle("PDFer")
            .navigationDestination(for: String.self) { id in
                if let doc = library.docs.first(where: { $0.id == id }) {
                    ReaderView(doc: doc)
                } else {
                    Text("This document is no longer available.").foregroundStyle(.secondary)
                }
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.pdf]) { result in
            switch result {
            case .success(let url): library.importPDF(url)
            case .failure(let error): library.importError = error.localizedDescription
            }
        }
        .alert("Couldn’t open PDF", isPresented: Binding(
            get: { library.importError != nil }, set: { if !$0 { library.importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.importError ?? "") }
        .alert("Delete PDF?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { doc in
            Button("Cancel", role: .cancel) { pendingDelete = nil }
            Button("Delete", role: .destructive) { library.delete(doc); pendingDelete = nil }
        } message: { doc in
            Text("“\(doc.title)” and its recognized-text cache will be removed from this device.")
        }
        .alert("Couldn’t delete PDF", isPresented: Binding(
            get: { library.deleteError != nil }, set: { if !$0 { library.deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.deleteError ?? "") }
    }

    private func row(_ d: DocumentRef) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "book").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.title).font(.headline).lineLimit(1)
                Text("\(d.pageCount) pages · last read p.\(d.lastPage + 1)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button { pendingDelete = d } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete")
        }
        .contentShape(Rectangle())
        .onTapGesture { library.path = [d.id] }
    }
}
