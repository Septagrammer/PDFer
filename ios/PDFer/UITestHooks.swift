#if DEBUG
import Foundation

/// Test-only launch hooks, compiled into Debug builds only.
///  -uiTestReset             wipe library, caches, inbox and saved settings before startup
///  -uiTestImport <path>     import <path> through LibraryModel.importPDF (same as "Open in")
///  -uiTestInbox <path>      copy <path> into Documents/Inbox and import that copy; then write
///                           "removed" or "present" to <status file> (-uiTestStatus <path>)
enum UITestHooks {
    static func values(_ name: String) -> [String] {
        let a = CommandLine.arguments
        return a.indices.compactMap { i in a[i] == name && i + 1 < a.count ? a[i + 1] : nil }
    }

    static func resetIfRequested(support: URL, caches: URL) {
        guard CommandLine.arguments.contains("-uiTestReset") else { return }
        let fm = FileManager.default
        for u in [support.appendingPathComponent("docs"), support.appendingPathComponent("library.json"),
                  caches.appendingPathComponent("ocr"), caches.appendingPathComponent("import"),
                  fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")] {
            try? fm.removeItem(at: u)
        }
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
    }

    @MainActor
    static func run(library: LibraryModel) async {
        for path in values("-uiTestImport") {
            await library.importPDF(URL(fileURLWithPath: path)).value
        }
        for path in values("-uiTestInbox") {
            let fm = FileManager.default
            let inbox = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox", isDirectory: true)
            try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            let copy = inbox.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            try? fm.removeItem(at: copy)
            try? fm.copyItem(atPath: path, toPath: copy.path)
            await library.importPDF(copy).value
            if let status = values("-uiTestStatus").first {
                try? (fm.fileExists(atPath: copy.path) ? "present" : "removed").write(toFile: status, atomically: true, encoding: .utf8)
            }
        }
    }
}
#endif
