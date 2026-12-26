// SPDX-License-Identifier: AGPL-3.0-or-later
import AuthenticationServices
import SwiftUI
import UIKit
import KeePassCore

/// Apple's "Export to another app" (iOS 26 or later): iOS hands entries from one password manager to another,
/// after Face ID and without a file. The entries themselves are written and read by CredentialExchangeFormat.
///
/// Only SaveKey.xcodeproj takes part, in both directions. To receive, iOS only offers apps with a Password AutoFill
/// extension that says so (SupportsCredentialExchange in AutoFill/Info.plist); it then opens SaveKey with an
/// activity (NSUserActivityTypes in App/Info.plist) that carries a token for the entries. Sending from the free
/// project, which can't have the AutoFill entitlement, fails on an iPhone with "Couldn’t communicate with a helper
/// application".
@available(iOS 26.0, *)
@MainActor
enum CredentialExchange {
    /// Whether this copy of SaveKey takes part: the full project declares the activity, the free one doesn't, and
    /// it has to be signed with a paid developer account.
    static var isIncluded: Bool {
        AppConfig.isSignedForAutoFill && (Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String])?
            .contains("ASCredentialExchangeActivityType") == true
    }

    /// Shows iOS's list of apps, and hands the entries to the one the user picks. Returns how many.
    static func send(_ database: Database) async throws -> Int {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { throw CocoaError(.featureUnsupported) }
        // Before anything is shown, so that a problem with the entries shows up first.
        let (account, count) = try account(of: database)
        let manager = ASCredentialExportManager(presentationAnchor: window)
        let options = try await manager.requestExport(for: nil)
        try await manager.exportCredentials(ASExportedCredentialData(
            accounts: [account],
            formatVersion: options.formatVersion,
            exporterRelyingPartyIdentifier: Bundle.main.bundleIdentifier ?? "SaveKey",
            exporterDisplayName: "SaveKey",
            timestamp: Date()
        ))
        return count
    }

    private static func account(of database: Database) throws -> (ASImportableAccount, Int) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let export = try CredentialExchangeFormat.accountJSON(database)
        if let account = try? decoder.decode(ASImportableAccount.self, from: export.data) {
            return (account, export.count)
        }
        // The entries matter more than their groups.
        let plain = try CredentialExchangeFormat.accountJSON(database, includesGroups: false)
        return (try decoder.decode(ASImportableAccount.self, from: plain.data), plain.count)
    }

    static func isCancellation(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled || error is CancellationError
    }

    /// The entries another app handed over; a token works once.
    static func receive(token: UUID) async throws -> ImportedPasswords {
        let data = try await ASCredentialImportManager().importCredentials(token: token)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let accounts = try data.accounts.map { try encoder.encode($0) }
        let result = try CredentialExchangeFormat.read(accounts: accounts, appName: data.exporterDisplayName)
        return ImportedPasswords(result: result, isPlainFile: false)
    }
}

extension View {
    /// Receives entries that another password manager hands to SaveKey, and offers to add them to the open database.
    func receivesCredentialExchange(_ appState: AppState) -> some View {
        modifier(CredentialExchangeReceiver(appState: appState))
    }
}

private struct CredentialExchangeReceiver: ViewModifier {
    @ObservedObject var appState: AppState

    func body(content: Content) -> some View {
        listening(content)
            .alert("Import", isPresented: Binding(get: { appState.session != nil && appState.received != nil },
                                                  set: { if !$0 { appState.received = nil } }),
                   presenting: appState.received) { found in
                if let session = appState.session, !session.isReadOnly {
                    Button("Import") {
                        let done = found.add(to: session)
                        ToastCenter.shared.show(done, seconds: 4)
                    }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { found in
                if appState.session?.isReadOnly == true {
                    Text("This database is open read-only. Open one you can change, then export to SaveKey again.")
                } else {
                    Text(verbatim: found.summary)
                }
            }
    }

    @ViewBuilder
    private func listening(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.onContinueUserActivity(ASCredentialExchangeActivity) { activity in
                guard let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return }
                Task {
                    do {
                        let received = try await CredentialExchange.receive(token: token)
                        if received.result.items.isEmpty {
                            appState.openError = received.notice // Only passkeys.
                        } else {
                            appState.received = received
                        }
                    } catch {
                        appState.openError = error.localizedDescription
                    }
                }
            }
        } else {
            content
        }
    }
}
