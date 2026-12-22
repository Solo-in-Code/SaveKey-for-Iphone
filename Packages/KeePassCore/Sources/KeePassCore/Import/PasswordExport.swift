// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Writes the database for other password managers, in the same formats as SaveKey for Desktop, and as
/// Bitwarden's password-protected JSON. The others are unencrypted: the screen warns before. Entries in the Recycle Bin are left out; so are attachments and
/// history, which these formats can't hold.
public enum PasswordExport {
    public struct Export: Sendable {
        public let data: Data
        /// Entries written, and entries this format can't hold.
        public let count: Int
        public let skipped: Int
    }

    static func entries(of db: Database) -> [KPEntry] {
        guard let bin = db.recycleBin else { return db.allEntries }
        let deleted = Set(bin.allEntries.map(ObjectIdentifier.init))
        return db.allEntries.filter { !deleted.contains(ObjectIdentifier($0)) }
    }

    /// The groups above the entry, without the top group: "Work/Mail".
    static func folder(of entry: KPEntry) -> String {
        var names: [String] = []
        var group = entry.parent
        while let g = group, g.parent != nil {
            names.insert(g.name, at: 0)
            group = g.parent
        }
        return names.joined(separator: "/")
    }

    static func otpLink(_ entry: KPEntry) -> String? { OTPConfig.from(entry: entry)?.uri }

    // MARK: Bitwarden JSON

    /// Bitwarden's unencrypted JSON: groups as folders, logins (with all web addresses and the one-time
    /// password), secure notes, cards and custom fields.
    public static func bitwardenJSON(_ db: Database) throws -> Export {
        let all = entries(of: db)
        var folders: [String: String] = [:]
        for name in Set(all.map(folder(of:))) where !name.isEmpty { folders[name] = UUID().uuidString.lowercased() }

        let format = ISO8601DateFormatter()
        let items = all.map { entry -> [String: Any] in
            var item: [String: Any] = [
                "id": entry.uuid.uuidString.lowercased(),
                "organizationId": NSNull(),
                "collectionIds": NSNull(),
                "folderId": folders[folder(of: entry)] as Any? ?? NSNull(),
                "reprompt": 0,
                "favorite": false,
                "name": entry.title,
                "notes": text(entry.notes),
                "creationDate": format.string(from: entry.times.creation),
                "revisionDate": format.string(from: entry.times.lastModification),
            ]
            let card = PaymentCard.from(entry: entry)
            var fields = customFields(of: entry, card: card)
            let otp = otpLink(entry)
            if let card {
                item["type"] = 3
                item["card"] = [
                    "cardholderName": text(card.holder),
                    "brand": text(card.resolvedBrand == .amex ? "Amex" : card.brandName),
                    "number": text(card.number),
                    "expMonth": text(card.expiry.map { String($0.month) } ?? ""),
                    "expYear": text(card.expiry.map { String($0.year) } ?? ""),
                    "code": text(card.cvv),
                ]
                // What a Bitwarden card has no place for is kept as fields.
                for (name, value, hidden) in [("PIN", card.pin, true), ("Username", entry.userName, false),
                                              ("Password", entry.password, true), ("One-time password", otp ?? "", true)]
                where !value.isEmpty { fields.append(field(name, value, hidden: hidden)) }
                fields += URLMatcher.urls(of: entry).map { field("Website", $0, hidden: false) }
            } else if entry.userName.isEmpty, entry.password.isEmpty, otp == nil, URLMatcher.urls(of: entry).isEmpty {
                item["type"] = 2
                item["secureNote"] = ["type": 0]
            } else {
                item["type"] = 1
                item["login"] = [
                    "uris": URLMatcher.urls(of: entry).map { ["match": NSNull(), "uri": $0] as [String: Any] },
                    "username": text(entry.userName),
                    "password": text(entry.password),
                    "totp": text(otp ?? ""),
                ] as [String: Any]
            }
            item["fields"] = fields
            return item
        }
        let root: [String: Any] = [
            "encrypted": false,
            "folders": folders.sorted { $0.key < $1.key }.map { ["id": $0.value, "name": $0.key] },
            "items": items,
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return Export(data: data, count: items.count, skipped: 0)
    }

    /// A `bitwardenJSON` export in Bitwarden's password-protected format. Slow on purpose, so that guessing
    /// the password is too: call it off the main thread.
    public static func protect(_ export: Export, password: String) throws -> Export {
        try protect(export, password: password, iterations: BitwardenEncryptedFile.defaultIterations)
    }

    static func protect(_ export: Export, password: String, iterations: UInt32) throws -> Export {
        let data = try BitwardenEncryptedFile.seal(export.data, password: password, iterations: iterations)
        return Export(data: data, count: export.count, skipped: export.skipped)
    }

    private static func text(_ value: String) -> Any { value.isEmpty ? NSNull() : value }

    private static func field(_ name: String, _ value: String, hidden: Bool) -> [String: Any] {
        ["name": name, "value": value, "type": hidden ? 1 : 0, "linkedId": NSNull()]
    }

    /// The fields that aren't exported elsewhere: no one-time password, card or extra address fields.
    private static func customFields(of entry: KPEntry, card: PaymentCard?) -> [[String: Any]] {
        let elsewhere = card?.fieldKeys ?? []
        return entry.customFields.filter {
            !OTPConfig.isOTPField($0.key) && !elsewhere.contains($0.key) && !URLMatcher.isURLField($0.key)
        }.map { field($0.key, $0.value, hidden: $0.isProtected) }
    }

    // MARK: CSV

    /// CSV in the layout Chrome exports (name, url, username, password, note), which most others import,
    /// plus Apple's OTPAuth column (the one-time password as an otpauth:// link), which the others skip.
    /// Logins only: cards, and entries without a password or address, are left out.
    public static func csv(_ db: Database) -> Export {
        let all = entries(of: db)
        let logins = all.filter {
            PaymentCard.from(entry: $0) == nil && (!$0.password.isEmpty || !$0.url.isEmpty || otpLink($0) != nil)
        }
        let rows = [["name", "url", "username", "password", "note", "OTPAuth"]] + logins.map {
            [$0.title, $0.url, $0.userName, $0.password, $0.notes, otpLink($0) ?? ""]
        }
        return Export(data: Data(CSV.write(rows).utf8), count: logins.count, skipped: all.count - logins.count)
    }
}
