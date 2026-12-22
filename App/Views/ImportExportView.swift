// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit
import KeePassCore

/// Another password manager's entries, from the file the user picked or handed over by the app itself.
struct ImportedPasswords: Identifiable {
    let id = UUID()
    let result: PasswordImport.Result
    /// Whether they came from a file that anyone can read, which should be deleted.
    let isPlainFile: Bool

    /// "Imported from Bitwarden (2026-12-22)"
    var groupName: String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd"
        return String(localized: "Imported from \(result.sourceName)") + " (\(date.string(from: Date())))"
    }

    /// What to know besides the entries; may be empty.
    var notice: String {
        var lines: [String] = []
        if result.passkeyCount > 0 {
            lines.append(String(localized: "Passkeys not imported: \(result.passkeyCount). SaveKey can’t use them, so don’t delete them from \(result.sourceName)."))
        }
        if isPlainFile { lines.append(String(localized: "The export file isn’t encrypted: delete it when you’re done.")) }
        return lines.joined(separator: "\n\n")
    }

    var summary: String {
        let count = result.items.count
        let entries = String(localized: "\(count) entries from \(result.sourceName). They go into a new group, “\(groupName)”.")
        return notice.isEmpty ? entries : entries + "\n\n" + notice
    }

    /// Adds the entries to the open database in a new group, saves it, and returns what to tell the user.
    @MainActor
    func add(to session: DatabaseSession) -> String {
        let name = groupName
        let count = result.items.count
        PasswordImport.add(result, to: session.database, inNewGroup: name)
        session.commit()
        return String(localized: "\(count) entries imported into “\(name)”.")
    }
}

/// Reads the export file the user picked, off the main thread: it may be large, or still in iCloud. Asks for
/// the password when the file has one. Show its questions with `passwordFileAlerts`.
@MainActor
final class PasswordFileReader: ObservableObject {
    @Published var found: ImportedPasswords?
    @Published var message: String?
    @Published private(set) var isReading = false
    @Published var asksPassword = false
    @Published var password = ""
    @Published private(set) var passwordPrompt = ""
    private var protectedFile: Data?

    func read(_ url: URL) {
        isReading = true
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                    if let size = FileAccess.state(url)?.size, size > PasswordImport.maximumSize {
                        throw PasswordImport.ImportError.unknownFormat
                    }
                    return try FileAccess.readPicked(url)
                }.value
                await read(data, password: nil)
            } catch {
                message = error.localizedDescription
            }
            isReading = false
        }
    }

    /// Reads the protected file again with the password that was typed.
    func unlock() {
        guard let data = protectedFile else { return }
        let typed = password
        password = ""
        isReading = true
        Task {
            // At least long enough for the alert to close: the next one can't open before.
            let pause = Task { () -> Void in try? await Task.sleep(nanoseconds: 600_000_000) }
            await read(data, password: typed, after: pause)
            isReading = false
        }
    }

    func cancel() {
        protectedFile = nil
        password = ""
    }

    private func read(_ data: Data, password: String?, after pause: Task<Void, Never>? = nil) async {
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try PasswordImport.read(data, password: password) }
        }.value
        await pause?.value
        do {
            found = ImportedPasswords(result: try outcome.get(), isPlainFile: password == nil)
            protectedFile = nil
        } catch let error as PasswordImport.ImportError where error == .passwordNeeded || error == .wrongPassword {
            protectedFile = data
            passwordPrompt = error.localizedDescription
            asksPassword = true
        } catch {
            protectedFile = nil
            message = error.localizedDescription
        }
    }
}

extension View {
    /// The questions and errors of `reader`.
    func passwordFileAlerts(_ reader: PasswordFileReader) -> some View {
        modifier(PasswordFileAlerts(reader: reader))
    }
}

private struct PasswordFileAlerts: ViewModifier {
    @ObservedObject var reader: PasswordFileReader

    func body(content: Content) -> some View {
        content
            .alert("Import", isPresented: $reader.asksPassword) {
                SecureField("Password", text: $reader.password)
                Button("Import") { reader.unlock() }
                Button("Cancel", role: .cancel) { reader.cancel() }
            } message: {
                Text(verbatim: reader.passwordPrompt)
            }
            .alert("Import", isPresented: Binding(get: { reader.message != nil }, set: { if !$0 { reader.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: reader.message ?? "")
            }
    }
}

/// Database settings › Import and export: reads another password manager's export into a new group, and
/// leads to the export for others.
struct ImportExportSection: View {
    @EnvironmentObject private var session: DatabaseSession
    @StateObject private var reader = PasswordFileReader()
    @State private var showPicker = false
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                showPicker = true
            } label: {
                HStack {
                    Text("Import from another password manager…")
                    if reader.isReading {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(session.isReadOnly || reader.isReading)
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.item]) { picked in
                switch picked {
                case .success(let url): reader.read(url)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .alert("Import", isPresented: Binding(get: { reader.found != nil }, set: { if !$0 { reader.found = nil } }),
                   presenting: reader.found) { found in
                Button("Import") { add(found) }
                Button("Cancel", role: .cancel) {}
            } message: { found in
                Text(verbatim: found.summary)
            }

            NavigationLink("Export…") { ExportView() }
                .passwordFileAlerts(reader)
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

    private func add(_ found: ImportedPasswords) {
        let done = found.add(to: session)
        Task {
            // Let the first alert close before the next one opens.
            try? await Task.sleep(nanoseconds: 600_000_000)
            message = done
        }
    }
}

/// Exports the database for other password managers: as a file protected with a password, straight to another
/// app, or as unencrypted files after a warning.
struct ExportView: View {
    private struct ExportFile: Identifiable {
        let url: URL
        let count: Int
        let isEncrypted: Bool
        var id: URL { url }
    }

    @EnvironmentObject private var session: DatabaseSession
    @State private var password = ""
    @State private var confirm = ""
    @State private var isWorking = false
    @State private var file: ExportFile?
    /// SaveKey's own copy of the export, until the Files screen closes.
    @State private var temporaryCopy: URL?
    @State private var message: String?

    var body: some View {
        Form {
            Group {
                protectedSection
                if #available(iOS 26.0, *), CredentialExchange.isIncluded { otherAppSection }
                Section {
                    Text("An export isn’t encrypted: anyone who gets the file can read every password in it. Keep it only as long as you need it, then delete it.")
                        .foregroundStyle(.red)
                    Button("Bitwarden (JSON)") {
                        export("SaveKey export.json") { try PasswordExport.bitwardenJSON(session.database) }
                    }
                } header: {
                    Text("Without encryption")
                } footer: {
                    Text("Groups become folders; keeps notes, custom fields, one-time codes and cards. Attachments and history aren’t exported.")
                }
                Section {
                    Button("CSV") {
                        export("SaveKey export.csv") { PasswordExport.csv(session.database) }
                    }
                } footer: {
                    Text("For Apple Passwords, Chrome, Edge, Firefox and most others: logins only (title, web address, user name, password, notes, one-time code).")
                }
            }
            .themedRows()
            .disabled(isWorking)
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

    // MARK: Protected with a password

    private var protectedSection: some View {
        Section {
            SecureField("Password for the file", text: $password)
                .textContentType(.newPassword)
            SecureField("Confirm password", text: $confirm)
                .textContentType(.newPassword)
            if !password.isEmpty {
                StrengthBar(bits: PasswordStrength.estimateBits(password))
            }
            Button {
                exportProtected()
            } label: {
                HStack {
                    Text("Export with this password")
                    if isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(password.isEmpty || password != confirm)
        } header: {
            Text("Protected with a password")
        } footer: {
            if !confirm.isEmpty && confirm != password {
                Text("The passwords do not match.").foregroundStyle(.red)
            } else {
                Text("Bitwarden’s encrypted JSON, which Bitwarden and SaveKey can import. Without the password, nobody can open the file, not even you.")
            }
        }
    }

    private func exportProtected() {
        let typed = password
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let plain = try PasswordExport.bitwardenJSON(session.database)
                let sealed = try await Task.detached(priority: .userInitiated) {
                    try PasswordExport.protect(plain, password: typed)
                }.value
                try save(sealed, name: "SaveKey export (encrypted).json", isEncrypted: true)
                password = ""
                confirm = ""
            } catch {
                message = String(localized: "The file couldn’t be written.")
            }
        }
    }

    // MARK: To another app

    @available(iOS 26.0, *)
    private var otherAppSection: some View {
        Section {
            Button("Export to another app…") { sendToAnotherApp() }
        } header: {
            Text("Directly to another app")
        } footer: {
            Text("iOS hands the entries to the password manager you choose, without a file. Each app decides what it takes: check the entries there before you delete anything here.")
        }
    }

    @available(iOS 26.0, *)
    private func sendToAnotherApp() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let count = try await CredentialExchange.send(session.database)
                message = String(localized: "\(count) entries handed to the other app.")
            } catch {
                if CredentialExchange.isCancellation(error) { return }
                message = String(localized: "iOS couldn’t hand over the entries: \(error.localizedDescription)")
                    + "\n\n" + String(localized: "This needs a passcode on the iPhone and another password manager that accepts entries from apps.")
            }
        }
    }

    // MARK: Files

    private func export(_ name: String, _ make: () throws -> PasswordExport.Export) {
        do {
            try save(try make(), name: name, isEncrypted: false)
        } catch {
            message = String(localized: "The file couldn’t be written.")
        }
    }

    /// Writes the export to the folder that is wiped when the database locks, unreadable while the iPhone is
    /// locked, and shows the Files screen.
    private func save(_ export: PasswordExport.Export, name: String, isEncrypted: Bool) throws {
        let url = try TemporaryFiles.write(export.data, name: name)
        temporaryCopy = url
        file = ExportFile(url: url, count: export.count, isEncrypted: isEncrypted)
    }

    /// The file is in its place, or the user cancelled.
    private func finish(_ exported: ExportFile, saved: URL?) {
        file = nil
        guard let saved else { return }
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            let done = String(localized: "\(exported.count) entries exported to “\(saved.lastPathComponent)”.")
            message = exported.isEncrypted ? done
                : done + "\n\n" + String(localized: "The export file isn’t encrypted: delete it when you’re done.")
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
