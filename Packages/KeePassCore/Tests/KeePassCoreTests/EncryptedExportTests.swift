// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import KeePassCore

/// Bitwarden's password-protected export, and the format apps hand entries to each other in (CXF).
final class EncryptedExportTests: XCTestCase {
    private let secret = "JBSWY3DPEHPK3PXP"
    private let password = "pass phrase é"

    private func error(_ data: Data, password: String?) -> PasswordImport.ImportError? {
        do { _ = try PasswordImport.read(data, password: password); return nil } catch { return error as? PasswordImport.ImportError }
    }

    func testPBKDF2() throws {
        // RFC 7914, section 11 (the first 32 of its 64 bytes).
        XCTAssertEqual(try PBKDF2.sha256(password: Data("passwd".utf8), salt: Data("salt".utf8), iterations: 1).map { String(format: "%02x", $0) }.joined(),
                       "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
        XCTAssertEqual(try PBKDF2.sha256(password: Data("password".utf8), salt: Data("salt".utf8), iterations: 4096).map { String(format: "%02x", $0) }.joined(),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    /// Files written by a separate implementation (Python) of Bitwarden's format, with both of its key derivations.
    func testReadsPasswordProtectedFiles() throws {
        for file in [Self.pbkdf2File, Self.argon2File] {
            let data = Data(file.utf8)
            let result = try PasswordImport.read(data, password: password)
            XCTAssertEqual(result.source, .bitwarden)
            XCTAssertEqual(result.items.first?.password, "pw é")
            XCTAssertEqual(error(data, password: nil), .passwordNeeded)
            XCTAssertEqual(error(data, password: "pass phrase e"), .wrongPassword)
            XCTAssertEqual(error(data, password: ""), .wrongPassword)
        }
    }

    func testRefusesChangedAndAbsurdFiles() throws {
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.pbkdf2File.utf8)) as? [String: Any])
        func check(_ expected: PasswordImport.ImportError, line: UInt = #line) throws {
            XCTAssertEqual(error(try JSONSerialization.data(withJSONObject: file), password: password), expected, line: line)
        }
        let sealed = try XCTUnwrap(file["data"] as? String)
        var parts = sealed.dropFirst(2).split(separator: "|").map(String.init)
        var ciphertext = try XCTUnwrap(Data(base64Encoded: parts[1]))
        ciphertext[3] ^= 1
        parts[1] = ciphertext.base64EncodedString()
        file["data"] = "2." + parts.joined(separator: "|")
        try check(.damaged)
        file["data"] = "2.x|y|z"
        try check(.damaged)
        file["kdfIterations"] = 2_000_000_000
        try check(.unknownFormat)
        file["kdfType"] = 1
        file["kdfIterations"] = 3
        file["kdfMemory"] = 1_000_000
        file["kdfParallelism"] = 1
        try check(.unknownFormat)
    }

    func testEncryptedExportRoundTrip() throws {
        let db = sample()
        let export = try PasswordExport.protect(PasswordExport.bitwardenJSON(db), password: password, iterations: 5000)
        XCTAssertEqual(export.count, 3)
        let text = String(decoding: export.data, as: UTF8.self)
        for word in ["Mail", "ada", "pw-1", "example.com", "Work"] { XCTAssertFalse(text.contains(word), word) }
        let plain = try PasswordImport.read(try PasswordExport.bitwardenJSON(db).data)
        XCTAssertEqual(try PasswordImport.read(export.data, password: password).items, plain.items)
        // A new salt each time.
        XCTAssertNotEqual(export.data, try PasswordExport.protect(PasswordExport.bitwardenJSON(db), password: password, iterations: 5000).data)
        XCTAssertEqual(BitwardenEncryptedFile.defaultIterations, 600_000)
    }

    // MARK: From app to app

    private func sample() -> Database {
        let db = Database.create(name: "Home", groups: [])
        let work = db.createGroup(named: "Work", in: db.root)
        let mail = db.createEntry(in: db.createGroup(named: "Mail", in: work))
        mail.title = "Mail"; mail.userName = "ada"; mail.password = "pw-1"; mail.url = "mail.example.com"
        mail.notes = "line 1\nline 2"; mail.tags = ["one", "two"]
        mail.setValue("https://example.com/a b", for: "KP2A_URL")
        mail.setValue("answer", for: "Question", protected: true)
        mail.setValue("B2", for: "Room")
        OTPConfig(uri: "otpauth://totp/Mail:ada?secret=\(secret)&issuer=Mail&digits=8&period=60&algorithm=SHA256")!.apply(to: mail)
        let visa = db.createEntry(in: db.root)
        visa.title = "Visa"
        var card = PaymentCard()
        card.holder = "Ada"; card.number = "4111111111111111"; card.cvv = "123"; card.pin = "9999"
        card.expiry = CardExpiry(month: 8, year: 2030)
        card.apply(to: visa)
        let steam = db.createEntry(in: work)
        steam.title = "Steam"
        OTPConfig(secret: Base32.decode(secret)!, kind: .steam).apply(to: steam)
        let old = db.createEntry(in: db.root)
        old.title = "Old"; old.password = "gone"
        db.delete(old)
        return db
    }

    func testExchangeWritesTheStandardLayout() throws {
        let export = try CredentialExchangeFormat.accountJSON(sample())
        XCTAssertEqual(export.count, 3)
        let account = try XCTUnwrap(JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        XCTAssertEqual(Set(account.keys), ["id", "username", "email", "fullName", "collections", "items"])
        let items = try XCTUnwrap(account["items"] as? [[String: Any]])
        let mail = try XCTUnwrap(items.first { $0["title"] as? String == "Mail" })
        XCTAssertEqual((mail["id"] as? String)?.count, 22, "base64url of a UUID, without padding")
        // iOS reads the addresses as URLs: one that isn't would make it refuse everything.
        XCTAssertEqual((mail["scope"] as? [String: Any])?["urls"] as? [String], ["https://mail.example.com"])
        let credentials = try XCTUnwrap(mail["credentials"] as? [[String: Any]])
        XCTAssertEqual(credentials.compactMap { $0["type"] as? String }, ["basic-auth", "totp", "note", "custom-fields"])
        XCTAssertEqual(credentials[0]["password"] as? [String: String], ["fieldType": "concealed-string", "value": "pw-1"])
        XCTAssertEqual(credentials[1]["algorithm"] as? String, "sha256")
        XCTAssertEqual(credentials[1]["secret"] as? String, secret)
        let visa = try XCTUnwrap(items.first { $0["title"] as? String == "Visa" }?["credentials"] as? [[String: Any]])
        XCTAssertEqual(visa[0]["expiryDate"] as? [String: String], ["fieldType": "year-month", "value": "2030-08"])
        XCTAssertNil(items.first { $0["title"] as? String == "Old" })
        let plain = try CredentialExchangeFormat.accountJSON(sample(), includesGroups: false)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: plain.data) as? [String: Any])?["collections"] as? [String], [])
    }

    func testExchangeRoundTrip() throws {
        let db = sample()
        let result = try CredentialExchangeFormat.read(accounts: [CredentialExchangeFormat.accountJSON(db).data], appName: "SaveKey")
        XCTAssertEqual(result.sourceName, "SaveKey")
        XCTAssertEqual(result.items.count, 3)
        let copy = Database.create(name: "Copy", groups: [])
        PasswordImport.add(result, to: copy, into: copy.root)
        let mail = try XCTUnwrap(copy.allEntries.first { $0.title == "Mail" })
        let original = try XCTUnwrap(db.allEntries.first { $0.title == "Mail" })
        XCTAssertEqual(mail.path, "Work / Mail")
        XCTAssertEqual([mail.userName, mail.password, mail.url, mail.notes], ["ada", "pw-1", "https://mail.example.com", "line 1\nline 2"])
        XCTAssertEqual(mail.tags, ["one", "two"])
        XCTAssertEqual(OTPConfig.from(entry: mail), OTPConfig.from(entry: original))
        XCTAssertEqual(mail.field("Question"), EntryField(key: "Question", value: "answer", isProtected: true))
        XCTAssertEqual(mail.field("Website")?.value, "https://example.com/a b", "an address that isn't a URL is kept as a field")
        let visa = try XCTUnwrap(copy.allEntries.first { $0.title == "Visa" })
        let card = try XCTUnwrap(PaymentCard.from(entry: visa))
        XCTAssertEqual([card.number, card.holder, card.cvv, card.pin], ["4111111111111111", "Ada", "123", "9999"])
        XCTAssertEqual(card.expiry, CardExpiry(month: 8, year: 2030))
        let steam = try XCTUnwrap(copy.allEntries.first { $0.title == "Steam" })
        XCTAssertEqual(steam.path, "Work")
        XCTAssertTrue(steam.field("One-time password")?.value.contains(secret) ?? false)
    }

    /// The kinds that other apps send and SaveKey doesn't.
    func testExchangeReadsOtherApps() throws {
        let json = #"""
        {"id": "a", "username": "", "email": "ada@example.com",
         "collections": [{"id": "c", "title": "Outer", "items": [], "subCollections": [{"id": "d", "title": "Inner", "items": [{"item": "1", "account": "a"}]}]}],
         "items": [
          {"id": "1", "title": "Shop", "creationAt": 1700000000, "modifiedAt": 1700000100.5, "scope": {"urls": ["https://shop.example"], "androidApps": [{"bundleId": "com.shop"}]},
           "credentials": [{"type": "basic-auth", "username": {"fieldType": "string", "value": "ada", "id": "x"}, "password": {"fieldType": "concealed-string", "value": "p"}},
                           {"type": "passkey", "credentialId": "x", "rpId": "shop.example"},
                           {"type": "totp", "secret": "JBSWY3DPEHPK3PXP", "period": 30, "digits": 6, "algorithm": "sha1"}]},
          {"id": "2", "title": "Only a passkey", "credentials": [{"type": "passkey", "credentialId": "y"}]},
          {"id": "3", "title": "Home", "credentials": [{"type": "wifi", "ssid": {"fieldType": "string", "value": "Net"}, "passphrase": {"fieldType": "concealed-string", "value": "wpa"}, "hidden": {"fieldType": "boolean", "value": "false"}}]},
          {"id": "4", "title": "Key", "credentials": [{"type": "ssh-key", "keyType": "ssh-ed25519", "privateKey": "AAAA"}, {"type": "note", "content": {"fieldType": "string", "value": "n"}}]},
          {"id": "5", "title": "", "credentials": [{"type": "basic-auth", "urls": ["https://old.example"], "username": {"fieldType": "string", "value": "u"}}]},
          {"id": "6", "title": "New", "credentials": [{"type": "something-new", "detail": {"fieldType": "string", "value": "kept"}}]}
         ]}
        """#
        let result = try CredentialExchangeFormat.read(accounts: [Data(json.utf8)], appName: "Apple Passwords")
        XCTAssertEqual(result.passkeyCount, 2)
        XCTAssertEqual(result.items.map(\.title), ["Shop", "Home", "Key", "old.example", "New"])
        let shop = result.items[0]
        XCTAssertEqual(shop.folder, ["Outer", "Inner"])
        XCTAssertEqual(shop.urls, ["https://shop.example", "androidapp://com.shop"])
        XCTAssertEqual(shop.modified, Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertEqual(OTPConfig(uri: shop.otp)?.secret, Base32.decode(secret))
        XCTAssertEqual(result.items[1].fields, [.init(name: "Hidden", value: "false"), .init(name: "Passphrase", value: "wpa", isHidden: true), .init(name: "Ssid", value: "Net")])
        XCTAssertEqual(result.items[2].fields.first, .init(name: "Private key", value: "AAAA", isHidden: true))
        XCTAssertEqual(result.items[2].notes, "n")
        XCTAssertEqual(result.items[4].fields, [.init(name: "Detail", value: "kept")])
        XCTAssertThrowsError(try CredentialExchangeFormat.read(accounts: [Data("[]".utf8)], appName: "X"))
        XCTAssertThrowsError(try CredentialExchangeFormat.read(accounts: [], appName: "X"))
    }

    private static let pbkdf2File = #"""
    {"encrypted": true, "passwordProtected": true, "salt": "x3Yxekxl+gSLlJ1FyeI1eA==", "kdfType": 0, "kdfIterations": 5000, "encKeyValidation_DO_NOT_EDIT": "2.o/BBa9ZH64lzv5uaddHfFw==|TMFAdcyl/61vpqDkjEj3EA==|iCnRXKa3tUsZSqOc1i3gdWdzlijvw95PbQZwd8k3QN0=", "data": "2.kFrOajKbvpMEl/yS7XQcVQ==|m6Bz8kpAQk8Fbrc/InmBnNuUxqTVrYCy3CJQZH8EioTzmFLZ7+o9VA9D0baOUFG/HskLYk4X99k91jI1FX0/4Z4hOD1G78tNLiDvVtMKPSUosgmEBamccy7GVmj9ZEEGL2A5/95uAIdCxOZp2Lp6eXPDaUvwE5tEzAesvsjsKJE=|2adaf3ObLlJrZNdmuOf4MkDum5/Vy2eVCUpZ0n+H3DE="}
    """#
    private static let argon2File = #"""
    {"encrypted": true, "passwordProtected": true, "salt": "36HQldRLrUBy1Yk063+Qlw==", "kdfType": 1, "kdfIterations": 2, "kdfMemory": 16, "kdfParallelism": 1, "encKeyValidation_DO_NOT_EDIT": "2.sni7Y4GOBQrr5mSx0FilmQ==|FUsMuTVtZCMCNs9U6hMstQ==|mDVnrL9mSDwNtlHN6SY/pP/drxmg33YMrunm/3ZqYbw=", "data": "2.NwvwuD/mkM/Lz6vlQj7opw==|HF15E/iwuowIeQmm/K21meGSFhPJJUjyblxPqgwV/hnNIVSD7L3fp1foDaU+nw9BWC438CVsD2zDwrN1MvLx2BKGJYnEy8DE6aHDAQptHGez/vNeDWl6c3k875RersKhtgPnCmAfs5s3AcGZhJ4RMkfyICL69ELYEoqg4TZBNNs=|EmU6PGl26TUiHFxviBMfzEI6imiInPqWS7UzcTOFtG4="}
    """#
}
