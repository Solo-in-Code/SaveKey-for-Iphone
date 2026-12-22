// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Reads other password managers' export files: Bitwarden (JSON, also with a password, and CSV), Apple Passwords and
/// Safari (CSV, or the ZIP that Safari makes), Chrome, Edge, Brave, Firefox, 1Password, LastPass and
/// Proton Pass (CSV), and any CSV with a password column. The format is recognised from the file itself.
/// Behaves like SaveKey for Desktop's import.
public enum PasswordImport {
    public enum Source: String, CaseIterable, Sendable {
        case bitwarden = "Bitwarden"
        case apple = "Apple Passwords"
        case chrome = "Chrome, Edge, Brave"
        case firefox = "Firefox"
        case onePassword = "1Password"
        case lastPass = "LastPass"
        case proton = "Proton Pass"
        case csv = "CSV"

        public var displayName: String { rawValue }
    }

    public enum Kind: Equatable, Sendable { case login, note, card, other }

    public struct Field: Equatable, Sendable {
        public var name: String
        public var value: String
        public var isHidden: Bool

        public init(name: String, value: String, isHidden: Bool = false) {
            self.name = name; self.value = value; self.isHidden = isHidden
        }
    }

    /// One item of the other manager, as SaveKey will make it an entry.
    public struct Item: Equatable, Sendable {
        public var title = ""
        public var userName = ""
        public var password = ""
        public var urls: [String] = []
        public var notes = ""
        /// An otpauth:// link, a bare secret, or steam://…
        public var otp = ""
        /// Folder path, outermost first; empty for none.
        public var folder: [String] = []
        public var tags: [String] = []
        public var fields: [Field] = []
        public var card: PaymentCard?
        public var kind = Kind.login
        public var created: Date?
        public var modified: Date?

        public init() {}
    }

    public struct Result: Equatable, Sendable {
        public var source: Source
        public var items: [Item]
        /// Passkeys in the file. SaveKey can't use them, so they aren't imported: the app says so.
        public var passkeyCount = 0
        /// The app that handed over its entries itself (see CredentialExchange), instead of a file.
        public var appName: String?

        public var sourceName: String { appName ?? source.displayName }
    }

    public enum ImportError: LocalizedError, Equatable {
        case unknownFormat, encrypted, empty
        /// Protected with a password: read it again with one.
        case passwordNeeded
        case wrongPassword
        case damaged

        public var errorDescription: String? {
            switch self {
            case .unknownFormat: return localized("SaveKey doesn’t recognise this file. In the other password manager, export as CSV or as unencrypted JSON.")
            case .encrypted: return localized("This export only opens in the account it comes from. Export again with a password of your own (“Password protected”) or without encryption.")
            case .empty: return localized("This file has no entries.")
            case .passwordNeeded: return localized("This export is protected with a password. Enter the password it was exported with.")
            case .wrongPassword: return localized("That password doesn’t open this export. Try again.")
            case .damaged: return localized("This export is damaged: its contents were changed after it was made.")
            }
        }
    }

    /// Larger files are not password exports.
    public static let maximumSize = 100 * 1024 * 1024

    /// `password` is for Bitwarden's password-protected JSON; without it, that file throws `passwordNeeded`.
    public static func read(_ data: Data, password: String? = nil) throws -> Result {
        guard data.count <= maximumSize else { throw ImportError.unknownFormat }
        let result = ZipReader.isZip(data) ? try readZip(data) : try readText(data, password: password)
        guard !result.items.isEmpty else { throw ImportError.empty }
        return result
    }

    private static func readText(_ data: Data, password: String? = nil) throws -> Result {
        guard let text = decode(data) else { throw ImportError.unknownFormat }
        let start = text.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
        return start == "{" || start == "[" ? try readJSON(Data(text.utf8), password: password) : try readCSV(text)
    }

    /// UTF-8, or UTF-16 with a byte order mark (a CSV saved again by a spreadsheet).
    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, encoding: .utf8)
    }

    /// Safari's export (Settings › Apps › Safari › Export on iPhone): Passwords.csv and PaymentCards.json
    /// next to bookmarks and history, which are left alone.
    private static func readZip(_ data: Data) throws -> Result {
        do {
            let zip = try ZipReader(data)
            var result: Result?
            for entry in zip.entries {
                let name = (entry.name as NSString).lastPathComponent
                let type = (name as NSString).pathExtension.lowercased()
                guard !name.hasPrefix("."), !entry.name.hasPrefix("__MACOSX"), type == "csv" || type == "json",
                      entry.size <= maximumSize else { continue }
                do {
                    let part = try readText(try zip.contents(of: entry, limit: maximumSize))
                    if result == nil {
                        result = part
                    } else {
                        // Cards have no source of their own: the passwords' source names the result.
                        if type == "csv" { result?.source = part.source }
                        result?.items += part.items
                        result?.passkeyCount += part.passkeyCount
                    }
                } catch ImportError.unknownFormat {
                    continue // History.json and the like.
                } catch ImportError.empty {
                    if result == nil { result = Result(source: .apple, items: []) }
                }
            }
            guard let result else { throw ImportError.unknownFormat }
            return result
        } catch ZipReader.Failure.encrypted {
            throw ImportError.encrypted
        } catch is ZipReader.Failure {
            throw ImportError.unknownFormat
        }
    }

    // MARK: JSON

    typealias Object = [String: Any]

    private static func readJSON(_ data: Data, password: String?) throws -> Result {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw ImportError.unknownFormat }
        if let cards = root["payment_cards"] as? [Any] {
            return Result(source: .apple, items: cards.compactMap { $0 as? Object }.map(safariCard))
        }
        if root["encrypted"] as? Bool == true {
            guard root["passwordProtected"] as? Bool == true else { throw ImportError.encrypted }
            guard let password else { throw ImportError.passwordNeeded }
            let json = try BitwardenEncryptedFile.open(root, password: password)
            // Not again with the password: a file inside a file isn't a Bitwarden export.
            do { return try readJSON(json, password: nil) } catch ImportError.passwordNeeded { throw ImportError.damaged }
        }
        guard let items = root["items"] as? [Any] else { throw ImportError.unknownFormat }

        // Organisation exports have collections instead of folders.
        var folders: [String: String] = [:]
        for key in ["folders", "collections"] {
            for case let folder as Object in root[key] as? [Any] ?? [] {
                if let id = folder["id"] as? String { folders[id] = string(folder, "name") }
            }
        }
        var result = Result(source: .bitwarden, items: [])
        for case let item as Object in items {
            result.items.append(bitwardenItem(item, folders: folders))
            result.passkeyCount += ((item["login"] as? Object)?["fido2Credentials"] as? [Any])?.count ?? 0
        }
        return result
    }

    static func string(_ object: Object, _ key: String) -> String {
        if let text = object[key] as? String { return text }
        if let number = object[key] as? NSNumber { return number.stringValue }
        return ""
    }

    private static func safariCard(_ object: Object) -> Item {
        var item = Item()
        item.kind = .card
        item.title = string(object, "card_name")
        setCard(of: &item, holder: string(object, "cardholder_name"), number: string(object, "card_number"),
                month: string(object, "card_expiration_month"), year: string(object, "card_expiration_year"))
        return item
    }

    private static func bitwardenItem(_ object: Object, folders: [String: String]) -> Item {
        var item = Item()
        item.title = string(object, "name")
        item.notes = string(object, "notes")
        let folderID = object["folderId"] as? String ?? (object["collectionIds"] as? [Any])?.first as? String
        item.folder = path(folderID.flatMap { folders[$0] } ?? "")
        item.created = date(string(object, "creationDate"))
        item.modified = date(string(object, "revisionDate"))

        var custom: [Field] = []
        for case let field as Object in object["fields"] as? [Any] ?? [] {
            let name = string(field, "name"), value = string(field, "value")
            // Type 3 is a link to the item's own username or password, without a value.
            if (name.isEmpty && value.isEmpty) || (field["type"] as? Int == 3 && value.isEmpty) { continue }
            custom.append(Field(name: name.isEmpty ? "Field" : name, value: value, isHidden: field["type"] as? Int == 1))
        }

        switch object["type"] as? Int ?? 1 {
        case 1:
            let login = object["login"] as? Object ?? [:]
            item.userName = string(login, "username")
            item.password = string(login, "password")
            item.otp = string(login, "totp")
            item.urls = (login["uris"] as? [Any] ?? []).compactMap { $0 as? Object }.map { string($0, "uri") }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        case 2:
            item.kind = .note
        case 3:
            let card = object["card"] as? Object ?? [:]
            item.kind = .card
            setCard(of: &item, holder: string(card, "cardholderName"), number: string(card, "number"),
                    brand: string(card, "brand"), month: string(card, "expMonth"), year: string(card, "expYear"),
                    cvv: string(card, "code"))
        default:
            // Identity, SSH key, bank account, driver's license, passport, and whatever comes next:
            // the details object is the one that isn't part of every item.
            item.kind = .other
            for key in object.keys.sorted() where !["login", "secureNote", "card"].contains(key) {
                guard let details = object[key] as? Object else { continue }
                item.fields += detailFields(details, except: key == "identity" ? ["username"] : [])
                if key == "identity" { item.userName = string(details, "username") }
            }
        }
        item.fields += custom
        return item
    }

    /// Order of the known details; JSON objects have none in Swift.
    static let detailOrder = [
        "title", "firstName", "middleName", "lastName", "givenName", "surname", "fullName", "company", "email", "phone",
        "address1", "address2", "address3", "city", "state", "postalCode", "country", "ssn",
        "bankName", "nameOnAccount", "accountType", "accountNumber", "routingNumber", "branchNumber", "pin",
        "swiftCode", "iban", "bankContactPhone",
        "passportNumber", "passportType", "nationalIdentificationNumber", "licenseNumber", "licenseClass",
        "dateOfBirth", "birthPlace", "sex", "nationality", "issuingCountry", "issuingState", "issuingAuthority",
        "issueDate", "expirationDate", "privateKey", "publicKey", "keyFingerprint",
    ]
    private static let hiddenDetails: Set<String> = [
        "ssn", "socialSecurityNumber", "passportNumber", "licenseNumber", "nationalIdentificationNumber",
        "accountNumber", "pin", "privateKey",
    ]

    private static func detailFields(_ details: Object, except: Set<String> = []) -> [Field] {
        let known = detailOrder.filter { details[$0] != nil }
        let others = details.keys.filter { !detailOrder.contains($0) }.sorted()
        return (known + others).filter { !except.contains($0) }.flatMap { key -> [Field] in
            let value = string(details, key)
            if !value.isEmpty { return [Field(name: label(key), value: value, isHidden: hiddenDetails.contains(key))] }
            // Proton Pass's own custom fields: {"fieldName", "type", "data": {"content"}}.
            return (details[key] as? [Any] ?? []).compactMap { $0 as? Object }.compactMap { extra in
                let content = (extra["data"] as? Object).map { string($0, "content") } ?? ""
                guard !content.isEmpty else { return nil }
                return Field(name: string(extra, "fieldName"), value: content, isHidden: string(extra, "type") == "hidden")
            }
        }
    }

    /// "firstName" → "First name".
    static func label(_ key: String) -> String {
        switch key {
        case "ssn": return "SSN"
        case "iban": return "IBAN"
        case "pin": return "PIN"
        case "swiftCode": return "SWIFT code"
        case "keyFingerprint": return "Fingerprint"
        default: break
        }
        var words = ""
        for (i, c) in key.enumerated() {
            if i > 0, c.isUppercase || c.isNumber { words += " " }
            words += i == 0 ? c.uppercased() : c.lowercased()
        }
        return words
    }

    // MARK: CSV

    private static func readCSV(_ text: String) throws -> Result {
        let rows = CSV.parse(text)
        guard let first = rows.first else { throw ImportError.empty }
        let header = first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let names = Set(header)
        let source: Source
        if names.isSuperset(of: ["login_uri", "login_password"]) {
            source = .bitwarden
        } else if names.isSuperset(of: ["otpauth", "archived"]) {
            source = .onePassword
        } else if names.isSuperset(of: ["otpauth", "title"]) {
            source = .apple
        } else if names.contains("httprealm") || names.contains("formactionorigin") {
            source = .firefox
        } else if names.isSuperset(of: ["grouping", "extra"]) {
            source = .lastPass
        } else if names.contains("vault"), names.contains("createtime") || names.contains("email") {
            source = .proton
        } else if names.isSuperset(of: ["name", "url", "username", "password"]) {
            source = .chrome
        } else if names.contains(where: { $0.hasSuffix("password") }) {
            source = .csv
        } else {
            throw ImportError.unknownFormat
        }

        func column(_ candidates: String...) -> Int? {
            candidates.lazy.compactMap { header.firstIndex(of: $0) }.first
        }
        let title = column("name", "title"), url = column("login_uri", "url", "website", "uri", "web site", "address")
        let user = column("login_username", "username", "user name", "login", "user"), email = column("email", "e-mail")
        let password = column("login_password", "password") ?? header.firstIndex { $0.hasSuffix("password") }
        let notes = column("notes", "note", "extra", "comments"), otp = column("login_totp", "otpauth", "totp", "otp")
        let folder = column("folder", "collections", "grouping", "vault", "group"), tags = column("tags")
        let type = column("type"), fields = column("fields"), structuredURLs = column("autofillurls")
        let created = column("createtime", "timecreated"), modified = column("modifytime", "timepasswordchanged")

        var items: [Item] = []
        for row in rows.dropFirst() {
            func get(_ index: Int?) -> String { index.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
            var item = Item()
            item.title = get(title).trimmingCharacters(in: .whitespacesAndNewlines)
            item.userName = get(user)
            item.password = get(password)
            item.notes = get(notes).replacingOccurrences(of: "\r\n", with: "\n")
            item.otp = get(otp).trimmingCharacters(in: .whitespacesAndNewlines)
            item.tags = get(tags).components(separatedBy: CharacterSet(charactersIn: ",;"))
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            item.created = date(get(created))
            item.modified = date(get(modified))
            // LastPass separates levels with "\"; a Proton Pass vault or a 1Password folder has none.
            item.folder = source == .proton ? [get(folder)].filter { !$0.isEmpty }
                : path(source == .lastPass ? get(folder).replacingOccurrences(of: "\\", with: "/") : get(folder))

            let address = get(url).trimmingCharacters(in: .whitespacesAndNewlines)
            // Proton Pass and Bitwarden put several addresses in one cell.
            switch source {
            case .proton:
                let structured = addresses(inJSON: get(structuredURLs))
                item.urls = structured.isEmpty ? address.components(separatedBy: ", ") : structured
            case .bitwarden:
                item.urls = severalAddresses(address)
            default:
                item.urls = [address]
            }
            item.urls = item.urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

            let mail = get(email)
            if item.userName.isEmpty {
                item.userName = mail
            } else if !mail.isEmpty, mail != item.userName {
                item.fields.append(Field(name: "Email", value: mail))
            }
            // Bitwarden CSV: "name: value" on each line.
            for line in get(fields).components(separatedBy: .newlines) {
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                item.fields.append(Field(name: parts[0].isEmpty ? "Field" : parts[0], value: parts.count > 1 ? parts[1] : ""))
            }

            switch (source, get(type)) {
            case (.bitwarden, "note"), (.proton, "note"):
                item.kind = .note
            case (.proton, "creditCard"):
                protonCard(&item)
            case (.proton, "identity"):
                protonIdentity(&item)
            default:
                if source == .lastPass, address.lowercased() == "http://sn" { lastPassNote(&item) }
            }

            if item.title.isEmpty, item.kind == .login { item.title = item.urls.first.flatMap(URLMatcher.host(from:)) ?? "" }
            let isEmpty = item.title.isEmpty && item.userName.isEmpty && item.password.isEmpty && item.notes.isEmpty
                && item.otp.isEmpty && item.urls.isEmpty && item.fields.isEmpty && item.card == nil
            if !isEmpty { items.append(item) }
        }
        return Result(source: source, items: items)
    }

    /// Bitwarden joins addresses with a comma, which an address can contain too: only split where
    /// every part is an address of its own.
    private static func severalAddresses(_ text: String) -> [String] {
        let parts = text.components(separatedBy: ",")
        return parts.count > 1 && parts.allSatisfy { $0.contains("://") } ? parts : [text]
    }

    private static func addresses(inJSON text: String) -> [String] {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any] else { return [] }
        return list.compactMap { ($0 as? Object).map { string($0, "url") } ?? $0 as? String }
    }

    /// Proton Pass writes a card or an identity as JSON in the note column.
    private static func protonCard(_ item: inout Item) {
        guard let details = (try? JSONSerialization.jsonObject(with: Data(item.notes.utf8))) as? Object else { return }
        item.kind = .card
        item.notes = string(details, "note")
        // "2027-01"; older exports have "012027".
        let expiry = string(details, "expirationDate")
        let digits = PaymentCard.digits(expiry)
        let yearFirst = expiry.contains("-") && expiry.prefix(4).allSatisfy(\.isNumber)
        setCard(of: &item, holder: string(details, "cardholderName"), number: string(details, "number"),
                month: String(yearFirst ? digits.dropFirst(4).prefix(2) : digits.prefix(2)),
                year: String(yearFirst ? digits.prefix(4) : digits.dropFirst(2)),
                expiryText: expiry, cvv: string(details, "verificationNumber"), pin: string(details, "pin"))
    }

    private static func protonIdentity(_ item: inout Item) {
        guard let details = (try? JSONSerialization.jsonObject(with: Data(item.notes.utf8))) as? Object else { return }
        item.kind = .other
        item.notes = string(details, "note")
        item.fields += detailFields(details, except: ["note"])
    }

    /// A LastPass secure note. Its typed notes are "Name:Value" lines; a card becomes a card, the
    /// others stay readable as they are.
    private static func lastPassNote(_ item: inout Item) {
        item.kind = .note
        item.urls = []
        guard item.notes.hasPrefix("NoteType:Credit Card") else { return }
        var values: [String: String] = [:]
        var notes: [String] = []
        for line in item.notes.components(separatedBy: "\n") {
            if !notes.isEmpty {
                notes.append(line)
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == "Notes" { notes.append(parts[1]) } else { values[parts[0]] = parts[1] }
        }
        item.kind = .card
        item.notes = notes.joined(separator: "\n")
        // "January,2027"
        let expiry = (values["Expiration Date"] ?? "").components(separatedBy: ",")
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                      "october", "november", "december"]
        let month = months.firstIndex(of: expiry[0].lowercased()).map { String($0 + 1) } ?? ""
        setCard(of: &item, holder: values["Name on Card"] ?? "", number: values["Number"] ?? "", brand: values["Type"] ?? "",
                month: month, year: expiry.count > 1 ? expiry[1] : "",
                expiryText: expiry.contains { !$0.isEmpty } ? expiry.joined(separator: " ") : "", cvv: values["Security Code"] ?? "")
        if let start = values["Start Date"], start.contains(where: { $0 != "," }) {
            item.fields.append(Field(name: "Start date", value: start.replacingOccurrences(of: ",", with: " ")))
        }
    }

    // MARK: Values

    static func setCard(of item: inout Item, holder: String, number: String, brand: String = "",
                                month: String, year: String, expiryText: String? = nil, cvv: String = "", pin: String = "") {
        var card = PaymentCard()
        card.holder = holder
        // Anything that isn't a card number is kept as it was written.
        let digits = PaymentCard.digits(number)
        card.number = (12...19).contains(digits.count) ? digits : number
        switch brand.lowercased() {
        case "other": break // Recognised from the number.
        case "amex": card.brand = CardBrand.amex.rawValue
        default: card.brand = CardBrand.allCases.first { $0.rawValue.lowercased() == brand.lowercased() }?.rawValue ?? brand
        }
        card.cvv = cvv
        card.pin = pin
        if let m = Int(month), let y = Int(year), y > 0 {
            card.expiry = CardExpiry(month: m, year: y < 100 ? 2000 + y : y)
        }
        if card.expiry == nil {
            let written = expiryText ?? [month, year].filter { !$0.isEmpty }.joined(separator: "/")
            if !written.isEmpty { item.fields.append(Field(name: "Expiry date", value: written)) }
        }
        item.card = card
    }

    private static func path(_ text: String) -> [String] {
        text.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Seconds (Proton Pass) or milliseconds (Firefox) since 1970, or an ISO 8601 date.
    private static func date(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let number = Int64(text) {
            guard number > 0 else { return nil }
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? Double(number / 1000) : Double(number))
        }
        // KeePass keeps whole seconds, and the fraction's length differs between exports.
        let whole = text.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: whole)
    }

    // MARK: Into the database

    /// Adds the items in a new group under the top group, with the other manager's folders as groups inside it.
    @discardableResult
    public static func add(_ result: Result, to db: Database, inNewGroup name: String) -> KPGroup {
        let group = db.createGroup(named: name, in: db.root)
        add(result, to: db, into: group)
        return group
    }

    /// Adds the items to `top`, with the other manager's folders as groups inside it.
    public static func add(_ result: Result, to db: Database, into top: KPGroup) {
        var groups: [[String]: KPGroup] = [[]: top]
        func group(_ path: [String]) -> KPGroup {
            if let known = groups[path] { return known }
            let new = db.createGroup(named: path[path.count - 1], in: group(Array(path.dropLast())))
            groups[path] = new
            return new
        }
        for item in result.items { fill(db.createEntry(in: group(item.folder)), with: item) }
    }

    private static func fill(_ entry: KPEntry, with item: Item) {
        entry.title = item.title
        entry.userName = item.userName
        entry.password = item.password
        entry.url = item.urls.first ?? ""
        entry.notes = item.notes
        entry.tags = item.tags
        for (i, url) in item.urls.dropFirst().enumerated() {
            entry.setValue(url, for: i == 0 ? "KP2A_URL" : "KP2A_URL_\(i)")
        }
        // The card and the one-time password first: a custom field of the same name gets another one,
        // so nothing is overwritten.
        switch item.kind {
        case .card:
            item.card?.apply(to: entry)
            entry.iconID = 37
            if entry.title.isEmpty { entry.title = item.card?.defaultTitle ?? "" }
        case .note:
            entry.iconID = 7
        case .login, .other:
            break
        }
        if !item.otp.isEmpty {
            if let config = otpConfig(item.otp) {
                config.apply(to: entry)
            } else {
                addField(Field(name: "TOTP", value: item.otp, isHidden: true), to: entry)
            }
        }
        for field in item.fields { addField(field, to: entry) }
        if let created = item.created { entry.times.creation = created }
        if let modified = item.modified ?? item.created { entry.times.lastModification = modified }
    }

    private static func addField(_ field: Field, to entry: KPEntry) {
        var name = field.name
        var n = 2
        while entry.field(name) != nil || KPEntry.standardKeys.contains(name) || OTPConfig.isOTPField(name) {
            name = "\(field.name) (\(n))"
            n += 1
            if OTPConfig.isOTPField(name) { name = "_" + name } // "TimeOtp-…" stays one whatever follows it.
        }
        entry.setValue(field.value, for: name, protected: field.isHidden)
    }

    private static func otpConfig(_ text: String) -> OTPConfig? {
        if text.contains("://") { return OTPConfig(uri: text) }
        guard let secret = Base32.decode(text), !secret.isEmpty else { return nil }
        return OTPConfig(secret: secret)
    }
}
