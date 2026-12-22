// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit
import KeePassCore

/// Another password manager's export, read from the file the user picked.
struct ImportedPasswords: Identifiable {
    let id = UUID()
    let result: PasswordImport.Result

    /// Reads the file off the main thread: it may be large, or still in iCloud.
    static func read(_ url: URL) async throws -> ImportedPasswords {
        let result = try await Task.detached(priority: .userInitiated) { () throws -> PasswordImport.Result in
            if let size = FileAccess.state(url)?.size, size > PasswordImport.maximumSize {
                throw PasswordImport.ImportError.unknownFormat
            }
            return try PasswordImport.read(try FileAccess.readPicked(url))
        }.value
        return ImportedPasswords(result: result)
    }

    /// "Imported from Bitwarden (2026-12-22)"
    var groupName: String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd"
        return String(localized: "Imported from \(result.source.displayName)") + " (\(date.string(from: Date())))"
    }

    /// What to know about the file besides its entries.
    var notice: String {
        var lines = [String(localized: "The export file isn’t encrypted: delete it when you’re done.")]
        if result.passkeyCount > 0 {
            lines.insert(String(localized: "Passkeys not imported: \(result.passkeyCount). SaveKey can’t use them, so don’t delete them from \(result.source.displayName)."), at: 0)
        }
        return lines.joined(separator: "\n\n")
    }
}

/// Database settings › Import and export: reads another password manager's export into a new group, and
/// leads to the export for others.
struct ImportExportSection: View {
    @EnvironmentObject private var session: DatabaseSession
    @State private var showPicker = false
    @State private var isReading = false
    @State private var imported: ImportedPasswords?
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                showPicker = true
            } label: {
                HStack {
                    Text("Import from another password manager…")
                    if isReading {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(session.isReadOnly || isReading)
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.item]) { picked in
                switch picked {
                case .success(let url): read(url)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .alert("Import", isPresented: Binding(get: { imported != nil }, set: { if !$0 { imported = nil } }),
                   presenting: imported) { found in
                Button("Import") { add(found) }
                Button("Cancel", role: .cancel) {}
            } message: { found in
                Text(verbatim: summary(of: found))
            }

            NavigationLink("Export…") { ExportView() }
                .alert("Import and export", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(verbatim: message ?? "")
                }
        } header: {
            Text("Import and export")
        } footer: {
            Text("Reads an export from Bitwarden (JSON or CSV), Apple Passwords, Chrome, Edge, Brave, Firefox, 1Password, LastPass or Proton Pass into a new group. Its folders become groups inside it.")
        }
    }

    private func summary(of found: ImportedPasswords) -> String {
        let count = found.result.items.count
        let source = found.result.source.displayName
        return String(localized: "\(count) entries from \(source). They go into a new group, “\(found.groupName)”.")
            + "\n\n" + found.notice
    }

    private func read(_ url: URL) {
        isReading = true
        Task {
            do {
                imported = try await ImportedPasswords.read(url)
            } catch {
                message = error.localizedDescription
            }
            isReading = false
        }
    }

    private func add(_ found: ImportedPasswords) {
        let name = found.groupName
        let count = found.result.items.count
        PasswordImport.add(found.result, to: session.database, inNewGroup: name)
        session.commit()
        Task {
            // Let the first alert close before the next one opens.
            try? await Task.sleep(nanoseconds: 600_000_000)
            message = String(localized: "\(count) entries imported into “\(name)”.")
        }
    }
}

/// Writes the database for other password managers, after a warning: those files are unencrypted.
struct ExportView: View {
    private enum Format {
        case bitwarden, csv

        var fileName: String {
            switch self {
            case .bitwarden: return "SaveKey export.json"
            case .csv: return "SaveKey export.csv"
            }
        }
    }

    private struct ExportFile: Identifiable {
        let url: URL
        let count: Int
        var id: URL { url }
    }

    @EnvironmentObject private var session: DatabaseSession
    @State private var file: ExportFile?
    /// SaveKey's own copy of the export, until the Files screen closes.
    @State private var temporaryCopy: URL?
    @State private var message: String?

    var body: some View {
        Form {
            Group {
                Section {
                    Text("An export isn’t encrypted: anyone who gets the file can read every password in it. Keep it only as long as you need it, then delete it.")
                        .foregroundStyle(.red)
                }
                Section {
                    Button("Bitwarden (JSON)") { export(.bitwarden) }
                } footer: {
                    Text("Groups become folders; keeps notes, custom fields, one-time codes and cards. Attachments and history aren’t exported.")
                }
                Section {
                    Button("CSV") { export(.csv) }
                } footer: {
                    Text("For Apple Passwords, Chrome, Edge, Firefox and most others: logins only (title, web address, user name, password, notes, one-time code).")
                }
            }
            .themedRows()
        }
        .themedBackground()
        .navigationTitle("Export")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $file, onDismiss: removeTemporaryCopy) { exported in
            ExportPicker(url: exported.url) { saved in finish(exported, saved: saved) }
                .ignoresSafeArea()
        }
        .alert("Export", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: message ?? "")
        }
    }

    private func export(_ format: Format) {
        do {
            let export: PasswordExport.Export
            switch format {
            case .bitwarden: export = try PasswordExport.bitwardenJSON(session.database)
            case .csv: export = PasswordExport.csv(session.database)
            }
            // In the folder that is wiped when the database locks, unreadable while the iPhone is locked.
            let url = try TemporaryFiles.write(export.data, name: format.fileName)
            temporaryCopy = url
            file = ExportFile(url: url, count: export.count)
        } catch {
            message = String(localized: "The file couldn’t be written.")
        }
    }

    /// The file is in its place, or the user cancelled.
    private func finish(_ exported: ExportFile, saved: URL?) {
        file = nil
        guard let saved else { return }
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            message = String(localized: "\(exported.count) entries exported to “\(saved.lastPathComponent)”.")
                + "\n\n" + String(localized: "The export file isn’t encrypted: delete it when you’re done.")
        }
    }

    private func removeTemporaryCopy() {
        guard let temporaryCopy else { return }
        try? FileManager.default.removeItem(at: temporaryCopy.deletingLastPathComponent())
        self.temporaryCopy = nil
    }
}

/// The Files screen that saves a copy of `url` where the user chooses. Not SwiftUI's own exporter: here
/// SaveKey protects the temporary file itself, and deletes it.
private struct ExportPicker: UIViewControllerRepresentable {
    let url: URL
    /// Called once, with the saved file, or nil when cancelled.
    let onFinish: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onFinish: (URL?) -> Void

        init(onFinish: @escaping (URL?) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(nil)
        }
    }
}
