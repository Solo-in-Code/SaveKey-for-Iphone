// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The FIDO Alliance's Credential Exchange Format (CXF) 1.0: how password managers hand entries to each other
/// on iOS 26 and later ("Export to another app"). iOS carries it from app to app without a file; its
/// ASImportableAccount type is this JSON, so everything but that last step is here.
public enum CredentialExchangeFormat {
    private typealias Object = [String: Any]

    // MARK: Writing

    /// One CXF account with every entry that isn't in the Recycle Bin. Groups are collections; leave them out
    /// with `includesGroups: false` for a receiver that can't take them.
    public static func accountJSON(_ db: Database, includesGroups: Bool = true) throws -> PasswordExport.Export {
        let entries = PasswordExport.entries(of: db)
        let account: Object = [
            "id": identifier(db.root.uuid),
            "username": "",
            "email": "",
            "fullName": db.meta.databaseName,
            "collections": includesGroups ? collections(in: db.root, entries: Set(entries.map(\.uuid))) : [],
            "items": entries.map(item),
        ]
        return PasswordExport.Export(data: try JSONSerialization.data(withJSONObject: account, options: [.sortedKeys, .withoutEscapingSlashes]),
                                     count: entries.count, skipped: 0)
    }

    /// Base64url without padding.
    private static func identifier(_ uuid: UUID) -> String {
        withUnsafeBytes(of: uuid.uuid) { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The groups below `group` that lead to an exported entry.
    private static func collections(in group: KPGroup, entries: Set<UUID>) -> [Object] {
        group.groups.compactMap { child in
            let items = child.entries.filter { entries.contains($0.uuid) }.map { ["item": identifier($0.uuid)] }
            let inner = collections(in: child, entries: entries)
            guard !items.isEmpty || !inner.isEmpty else { return nil }
            var collection: Object = ["id": identifier(child.uuid), "title": child.name, "items": items]
            if !inner.isEmpty { collection["subCollections"] = inner }
            return collection
        }
    }

    private static func field(_ value: String, type: String = "string", label: String? = nil) -> Object {
        var field: Object = ["fieldType": type, "value": value]
        if let label { field["label"] = label }
        return field
    }

    private static func item(_ entry: KPEntry) -> Object {
        var credentials: [Object] = []
        var custom: [Object] = []
        let card = PaymentCard.from(entry: entry)

        if let card {
            var details: Object = ["type": "credit-card", "number": field(card.number, type: "concealed-string")]
            if !card.holder.isEmpty { details["fullName"] = field(card.holder) }
            if !card.brandName.isEmpty { details["cardType"] = field(card.brandName) }
            if !card.cvv.isEmpty { details["verificationNumber"] = field(card.cvv, type: "concealed-string") }
            if !card.pin.isEmpty { details["pin"] = field(card.pin, type: "concealed-string") }
            if let expiry = card.expiry {
                details["expiryDate"] = field(String(format: "%04d-%02d", expiry.year, expiry.month), type: "year-month")
            }
            credentials.append(details)
        }

        var urls: [String] = []
        for address in URLMatcher.urls(of: entry) {
            if let url = webAddress(address) { urls.append(url) } else { custom.append(field(address, label: "Website")) }
        }
        if !entry.userName.isEmpty || !entry.password.isEmpty || !urls.isEmpty {
            var login: Object = ["type": "basic-auth"]
            if !entry.userName.isEmpty { login["username"] = field(entry.userName) }
            if !entry.password.isEmpty { login["password"] = field(entry.password, type: "concealed-string") }
            credentials.append(login)
        }

        if let otp = OTPConfig.from(entry: entry) {
            if case .totp = otp.kind, (1...255).contains(otp.period) {
                var totp: Object = ["type": "totp", "secret": Base32.encode(otp.secret).replacingOccurrences(of: "=", with: ""), "period": otp.period,
                                    "digits": otp.digits, "algorithm": otp.algorithm.rawValue.lowercased()]
                if !otp.issuer.isEmpty { totp["issuer"] = otp.issuer }
                if !otp.account.isEmpty { totp["username"] = otp.account }
                credentials.append(totp)
            } else {
                // The format has only time-based codes: a counter-based or Steam one goes as its link.
                custom.append(field(otp.uri, type: "concealed-string", label: "One-time password"))
            }
        }
        if !entry.notes.isEmpty { credentials.append(["type": "note", "content": field(entry.notes)]) }

        let elsewhere = card?.fieldKeys ?? []
        custom += entry.customFields.filter {
            !OTPConfig.isOTPField($0.key) && !elsewhere.contains($0.key) && !URLMatcher.isURLField($0.key)
        }.map { field($0.value, type: $0.isProtected ? "concealed-string" : "string", label: $0.key) }
        if !custom.isEmpty { credentials.append(["type": "custom-fields", "fields": custom]) }

        var item: Object = [
            "id": identifier(entry.uuid),
            "creationAt": max(0, Int(entry.times.creation.timeIntervalSince1970)),
            "modifiedAt": max(0, Int(entry.times.lastModification.timeIntervalSince1970)),
            "title": entry.title,
            "credentials": credentials,
        ]
        if !urls.isEmpty { item["scope"] = ["urls": urls, "androidApps": [Any]()] as Object }
        if !entry.tags.isEmpty { item["tags"] = entry.tags }
        return item
    }

    /// The address as a URL that iOS accepts, "https://" added when it has no scheme; nil if it isn't one.
    private static func webAddress(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, let url = URL(string: full),
              url.host?.isEmpty == false else { return nil }
        return url.absoluteString
    }

    // MARK: Reading

    /// The entries of the accounts that `appName` handed over, each a CXF account as JSON.
    public static func read(accounts: [Data], appName: String) throws -> PasswordImport.Result {
        var result = PasswordImport.Result(source: .csv, items: [], appName: appName)
        for data in accounts {
            guard let account = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
                throw PasswordImport.ImportError.unknownFormat
            }
            var folders: [String: [String]] = [:]
            read(collections: account["collections"], below: [], into: &folders)
            for case let object as Object in account["items"] as? [Any] ?? [] {
                let (item, passkeys) = read(item: object)
                result.passkeyCount += passkeys
                guard var item else { continue }
                item.folder = folders[PasswordImport.string(object, "id")] ?? []
                result.items.append(item)
            }
        }
        guard !result.items.isEmpty || result.passkeyCount > 0 else { throw PasswordImport.ImportError.empty }
        return result
    }

    private static func read(collections: Any?, below path: [String], into folders: inout [String: [String]]) {
        for case let collection as Object in collections as? [Any] ?? [] {
            let title = PasswordImport.string(collection, "title")
            let inner = title.isEmpty ? path : path + [title]
            for case let link as Object in collection["items"] as? [Any] ?? [] {
                folders[PasswordImport.string(link, "item")] = inner
            }
            read(collections: collection["subCollections"], below: inner, into: &folders)
        }
    }

    /// A field is {"fieldType", "value", "label"}; some values are plain text or numbers.
    private static func value(_ object: Object, _ key: String) -> String {
        (object[key] as? Object).map { PasswordImport.string($0, "value") } ?? PasswordImport.string(object, key)
    }

    private static func date(_ object: Object, _ key: String) -> Date? {
        guard let seconds = (object[key] as? NSNumber)?.doubleValue, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds.rounded(.down))
    }

    /// nil for an item with nothing but passkeys.
    private static func read(item object: Object) -> (PasswordImport.Item?, passkeys: Int) {
        var item = PasswordImport.Item()
        item.title = PasswordImport.string(object, "title")
        item.created = date(object, "creationAt")
        item.modified = date(object, "modifiedAt")
        item.tags = object["tags"] as? [String] ?? []
        let scope = object["scope"] as? Object
        item.urls = scope?["urls"] as? [String] ?? []
        item.urls += (scope?["androidApps"] as? [Any] ?? []).compactMap { ($0 as? Object)?["bundleId"] as? String }
            .map { "androidapp://" + $0 }

        let credentials = (object["credentials"] as? [Any] ?? []).compactMap { $0 as? Object }
        var notes: [String] = []
        var passkeys = 0
        var hasLogin = false
        for credential in credentials {
            switch PasswordImport.string(credential, "type") {
            case "basic-auth":
                let user = value(credential, "username"), password = value(credential, "password")
                // Older versions of the format have the addresses here.
                for url in credential["urls"] as? [String] ?? [] where !item.urls.contains(url) { item.urls.append(url) }
                if !hasLogin {
                    item.userName = user
                    item.password = password
                    hasLogin = true
                } else {
                    if !user.isEmpty { item.fields.append(.init(name: "Username", value: user)) }
                    if !password.isEmpty { item.fields.append(.init(name: "Password", value: password, isHidden: true)) }
                }
            case "totp":
                let link = totpLink(credential)
                if item.otp.isEmpty { item.otp = link } else { item.fields.append(.init(name: "One-time password", value: link, isHidden: true)) }
            case "note":
                notes.append(value(credential, "content"))
            case "credit-card" where item.card == nil:
                let expiry = value(credential, "expiryDate")
                let parts = expiry.components(separatedBy: "-")
                PasswordImport.setCard(of: &item, holder: value(credential, "fullName"), number: value(credential, "number"),
                                       brand: value(credential, "cardType"), month: parts.count > 1 ? parts[1] : "",
                                       year: parts[0], expiryText: expiry, cvv: value(credential, "verificationNumber"),
                                       pin: value(credential, "pin"))
                item.kind = .card
                let start = value(credential, "validFrom")
                if !start.isEmpty { item.fields.append(.init(name: "Start date", value: start)) }
            case "custom-fields":
                for case let field as Object in credential["fields"] as? [Any] ?? [] {
                    let label = PasswordImport.string(field, "label"), value = PasswordImport.string(field, "value")
                    guard !label.isEmpty || !value.isEmpty else { continue }
                    item.fields.append(.init(name: label.isEmpty ? "Field" : label, value: value,
                                             isHidden: PasswordImport.string(field, "fieldType") == "concealed-string"))
                }
            case "generated-password":
                let password = value(credential, "password")
                if !hasLogin, item.password.isEmpty {
                    item.password = password
                } else if password != item.password {
                    item.fields.append(.init(name: "Generated password", value: password, isHidden: true))
                }
            case "passkey":
                passkeys += 1
            case "file", "item-reference":
                break // Only a name and a size, or a link to another item: there is nothing to keep.
            default:
                // Wi-Fi, SSH key, address, passport and so on: every value as a field.
                item.fields += details(of: credential)
            }
        }
        item.notes = notes.filter { !$0.isEmpty }.joined(separator: "\n\n")

        if !credentials.isEmpty, passkeys == credentials.count { return (nil, passkeys) }
        if item.kind == .login, item.userName.isEmpty, item.password.isEmpty, item.otp.isEmpty, item.urls.isEmpty {
            item.kind = item.fields.isEmpty ? .note : .other
        }
        if item.title.isEmpty, item.kind == .login { item.title = item.urls.first.flatMap(URLMatcher.host(from:)) ?? "" }
        return (item, passkeys)
    }

    private static func details(of credential: Object) -> [PasswordImport.Field] {
        let known = PasswordImport.detailOrder.filter { credential[$0] != nil }
        let others = credential.keys.filter { !PasswordImport.detailOrder.contains($0) && $0 != "type" }.sorted()
        return (known + others).compactMap { key in
            let text = value(credential, key)
            guard !text.isEmpty else { return nil }
            let type = (credential[key] as? Object).map { PasswordImport.string($0, "fieldType") }
            return .init(name: PasswordImport.label(key), value: text, isHidden: type == "concealed-string" || key == "privateKey")
        }
    }

    private static func totpLink(_ totp: Object) -> String {
        let secret = value(totp, "secret")
        guard let bytes = Base32.decode(secret), !bytes.isEmpty else { return secret }
        let algorithm = OTPConfig.Algorithm(rawValue: PasswordImport.string(totp, "algorithm").uppercased()) ?? .sha1
        return OTPConfig(secret: bytes, digits: (totp["digits"] as? NSNumber)?.intValue ?? 6,
                         period: (totp["period"] as? NSNumber)?.intValue ?? 30, algorithm: algorithm,
                         issuer: PasswordImport.string(totp, "issuer"), account: PasswordImport.string(totp, "username")).uri
    }
}
