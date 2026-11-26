import SwiftUI

@main
struct PDFerApp: App {
    @StateObject private var library: LibraryModel
    @StateObject private var settings = SettingsStore()

    init() {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let caches = (try? fm.url(for: .cachesDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        #if DEBUG
        UITestHooks.resetIfRequested(support: support, caches: caches)
        #endif
        _library = StateObject(wrappedValue: LibraryModel(repo: LibraryRepository(supportDir: support, cacheDir: caches)))
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .environmentObject(settings)
                #if DEBUG
                .task { await UITestHooks.run(library: library) }
                #endif
                // "Open in" / share-sheet delivery of a PDF from another app.
                .onOpenURL { url in library.importPDF(url) }
        }
    }
}
