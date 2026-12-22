// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import KeePassCore

/// Other managers' export files, in their own layouts, and SaveKey's exports.
final class ImportExportTests: XCTestCase {
    private let secret = "JBSWY3DPEHPK3PXP"

    private func read(_ text: String) throws -> PasswordImport.Result { try PasswordImport.read(Data(text.utf8)) }

    private func database(_ result: PasswordImport.Result) -> Database {
        let db = Database.create(name: "Home", groups: [])
        PasswordImport.add(result, to: db, inNewGroup: "Imported")
        return db
    }

    private func entry(_ title: String, in db: Database) throws -> KPEntry {
        try XCTUnwrap(db.allEntries.first { $0.title == title }, title)
    }

    private func error(_ text: String) -> PasswordImport.ImportError? {
        do { _ = try read(text); return nil } catch { return error as? PasswordImport.ImportError }
    }

    // MARK: Bitwarden

    func testBitwardenJSON() throws {
        let result = try read(#"""
        {"encrypted": false,
         "folders": [{"id": "f1", "name": "Work/Mail"}],
         "items": [
          {"id": "1", "folderId": "f1", "type": 1, "name": "Mail", "notes": "n", "favorite": false,
           "fields": [{"name": "PIN", "value": "1234", "type": 1}, {"name": "Room", "value": "B2", "type": 0},
                      {"name": "otp", "value": "mine", "type": 0}, {"name": "Password", "value": "other", "type": 1},
                      {"name": "Link", "value": null, "type": 3, "linkedId": 100}],
           "login": {"username": "ada", "password": "pw\"1", "totp": "JBSWY3DPEHPK3PXP", "fido2Credentials": [{"credentialId": "x"}],
                     "uris": [{"match": null, "uri": "https://mail.example.com"}, {"match": null, "uri": "https://example.com"}]},
           "creationDate": "2024-01-02T03:04:05.000Z", "revisionDate": "2025-06-07T08:09:10.123456Z"},
          {"id": "2", "folderId": null, "type": 2, "name": "Wi-Fi", "notes": "Key: 42", "secureNote": {"type": 0}},
          {"id": "3", "type": 3, "name": "Amex", "fields": [{"name": "Number", "value": "membership 7", "type": 0}],
           "card": {"cardholderName": "Ada L", "brand": "Amex", "number": "3782 822463 10005", "expMonth": "8", "expYear": "2030", "code": "1234"}},
          {"id": "4", "type": 4, "name": "Me", "identity": {"lastName": "Lovelace", "firstName": "Ada", "ssn": "000", "username": "adal", "city": null}},
          {"id": "5", "type": 5, "name": "Server", "sshKey": {"privateKey": "PRIV", "publicKey": "PUB", "keyFingerprint": "FP"}},
          {"id": "6", "type": 6, "name": "Bank", "bankAccount": {"bankName": "Acme", "accountNumber": "123", "pin": "9", "swiftCode": "ACME"}},
          {"id": "7", "type": 7, "name": "Licence", "driversLicense": {"licenseNumber": "D1", "issuingState": "CA"}},
          {"id": "8", "type": 8, "name": "Pass", "passport": {"passportNumber": "P1", "surname": "L"}},
          {"id": "9", "type": 99, "name": "Later", "somethingNew": {"newDetail": "kept"}}
         ]}
        """#)
        XCTAssertEqual(result.source, .bitwarden)
        XCTAssertEqual(result.items.count, 9, "nothing is dropped, whatever its type")
        XCTAssertEqual(result.passkeyCount, 1)

        let db = database(result)
        let mail = try entry("Mail", in: db)
        XCTAssertEqual(mail.path, "Imported / Work / Mail")
        XCTAssertEqual(mail.userName, "ada")
        XCTAssertEqual(mail.password, "pw\"1")
        XCTAssertEqual(URLMatcher.urls(of: mail), ["https://mail.example.com", "https://example.com"])
        XCTAssertEqual(OTPConfig.from(entry: mail)?.secret, Base32.decode(secret))
        XCTAssertEqual(mail.field("PIN")?.isProtected, true)
        XCTAssertEqual(mail.field("Room")?.value, "B2")
        XCTAssertEqual(mail.field("otp (2)")?.value, "mine", "a field named like the one-time password keeps its value")
        XCTAssertEqual(mail.field("Password (2)")?.value, "other")
        XCTAssertNil(mail.field("Link"))
        XCTAssertEqual(mail.times.creation, ISO8601DateFormatter().date(from: "2024-01-02T03:04:05Z"))
        XCTAssertEqual(mail.times.lastModification, ISO8601DateFormatter().date(from: "2025-06-07T08:09:10Z"))

        let amex = try entry("Amex", in: db)
        let card = try XCTUnwrap(PaymentCard.from(entry: amex))
        XCTAssertEqual(card.number, "378282246310005")
        XCTAssertEqual(card.resolvedBrand, .amex)
        XCTAssertEqual(card.expiry, CardExpiry(month: 8, year: 2030))
        XCTAssertEqual(amex.field("Number (2)")?.value, "membership 7", "a custom field doesn't replace the card number")

        XCTAssertEqual(try entry("Wi-Fi", in: db).notes, "Key: 42")
        let me = try entry("Me", in: db)
        XCTAssertEqual(me.userName, "adal")
        XCTAssertEqual(me.customFields.map(\.key), ["First name", "Last name", "SSN"])
        XCTAssertEqual(me.field("SSN")?.isProtected, true)
        XCTAssertEqual(try entry("Server", in: db).field("Private key")?.isProtected, true)
        XCTAssertEqual(try entry("Bank", in: db).field("Account number")?.value, "123")
        XCTAssertEqual(try entry("Licence", in: db).field("License number")?.value, "D1")
        XCTAssertEqual(try entry("Pass", in: db).field("Surname")?.value, "L")
        XCTAssertEqual(try entry("Later", in: db).field("New detail")?.value, "kept")
    }

    func testBitwardenOrganisationExportUsesCollections() throws {
        let result = try read(#"{"encrypted":false,"collections":[{"id":"c","name":"Team"}],"items":[{"type":1,"name":"A","collectionIds":["c"],"login":{"password":"p"}}]}"#)
        XCTAssertEqual(result.items[0].folder, ["Team"])
    }

    func testBitwardenCSV() throws {
        let result = try read("""
        folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
        Social,1,login,Forum,,"handle: @ada
        link: https://x.example",0,"https://a.example,https://b.example",ada,tw-pass,
        ,,note,My note,"line1
        line2",,0,,,,
        """)
        XCTAssertEqual(result.source, .bitwarden)
        XCTAssertEqual(result.items[0].folder, ["Social"])
        XCTAssertEqual(result.items[0].urls, ["https://a.example", "https://b.example"])
        XCTAssertEqual(result.items[0].fields, [.init(name: "handle", value: "@ada"), .init(name: "link", value: "https://x.example")])
        XCTAssertEqual(result.items[1].kind, .note)
        XCTAssertEqual(result.items[1].notes, "line1\nline2")
    }

    // MARK: The others

    func testAppleCSVAndSafariZip() throws {
        let csv = try read("""
        Title,URL,Username,Password,Notes,OTPAuth
        example.com (ada),https://example.com/,ada,apple-pw,,otpauth://totp/Example:ada?secret=\(secret)&issuer=Example
        """)
        XCTAssertEqual(csv.source, .apple)
        XCTAssertEqual(OTPConfig.from(entry: try entry("example.com (ada)", in: database(csv)))?.issuer, "Example")

        // As Safari exports it, with the history and a macOS side file that are left alone.
        let zip = try PasswordImport.read(ImportExportTests.safariZip)
        XCTAssertEqual(zip.source, .apple)
        XCTAssertEqual(zip.items.count, 2)
        let db = database(zip)
        XCTAssertEqual(try entry("example.com (ada)", in: db).password, "apple-pw")
        XCTAssertEqual(PaymentCard.from(entry: try entry("Everyday", in: db))?.expiry, CardExpiry(month: 8, year: 2030))
    }

    func testChromeFirefoxAnd1Password() throws {
        let chrome = try read("name,url,username,password,note\nexample.com,https://example.com/,ada,c\"pw,hello")
        XCTAssertEqual(chrome.source, .chrome)
        XCTAssertEqual(chrome.items[0].password, "c\"pw", "a quote inside an unquoted password is kept")
        XCTAssertEqual(chrome.items[0].notes, "hello")

        let firefox = try read(#"""
        "url","username","password","httpRealm","formActionOrigin","guid","timeCreated","timeLastUsed","timePasswordChanged"
        "https://accounts.example.org","ada","ff-pw",,"https://accounts.example.org","{abc}","1700000000123","1700000000000","1700000100000"
        """#.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(firefox.source, .firefox)
        XCTAssertEqual(firefox.items[0].title, "accounts.example.org")
        XCTAssertEqual(firefox.items[0].created, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(firefox.items[0].modified, Date(timeIntervalSince1970: 1_700_000_100))

        let onePassword = try read(#"""
        "Title","Url","Username","Password","OTPAuth","Favorite","Archived","Tags","Notes"
        "GitHub","https://github.com","ada","gh-pw","","false","false","dev;work","n"
        """#)
        XCTAssertEqual(onePassword.source, .onePassword)
        XCTAssertEqual(onePassword.items[0].tags, ["dev", "work"])
    }

    func testLastPass() throws {
        let result = try read("""
        url,username,password,totp,extra,name,grouping,fav
        https://bank.example,ada,lp-pw,\(secret),,Bank,Finance\\Banks,0
        http://sn,,,,just text,Secret note,,0
        http://sn,,,,"NoteType:Credit Card
        Language:en-US
        Name on Card:Ada L
        Type:Visa
        Number:4111111111111111
        Security Code:123
        Start Date:,
        Expiration Date:January,2030
        Notes:first
        second: line",Visa,,0
        http://sn,,,,"NoteType:Server
        Hostname:h",Box,,0
        """)
        XCTAssertEqual(result.source, .lastPass)
        XCTAssertEqual(result.items[0].folder, ["Finance", "Banks"])
        XCTAssertEqual(result.items[1].kind, .note)
        XCTAssertEqual(result.items[1].urls, [])
        XCTAssertEqual(result.items[2].card?.expiry, CardExpiry(month: 1, year: 2030))
        XCTAssertEqual(result.items[2].card?.holder, "Ada L")
        XCTAssertEqual(result.items[2].notes, "first\nsecond: line")
        XCTAssertEqual(result.items[2].fields, [])
        XCTAssertEqual(result.items[3].notes, "NoteType:Server\nHostname:h")
        XCTAssertNotNil(OTPConfig.from(entry: try entry("Bank", in: database(result))))
    }

    func testProtonPass() throws {
        let result = try read(#"""
        type,name,url,autofillUrls,email,username,password,note,totp,createTime,modifyTime,vault
        login,Proton,"https://proton.me, https://pm.example","[{""url"":""https://proton.me""},{""url"":""https://pm.example""}]",ada@proton.me,,pp-pw,,,1700000000,1700000100,Home/Work
        login,Both,"https://a.example, https://b.example",,ada@proton.me,ada,x,,,1700000000,1700000100,Personal
        note,Text,,,,,,hello,,1700000000,1700000100,Personal
        creditCard,Visa,,,,,,"{""cardholderName"":""Ada"",""number"":""4111111111111111"",""verificationNumber"":""123"",""expirationDate"":""2030-08"",""pin"":""9999"",""note"":""mine""}",,1700000000,1700000100,Personal
        identity,Me,,,,,,"{""fullName"":""Ada L"",""socialSecurityNumber"":""1"",""extraPersonalDetails"":[{""fieldName"":""Nickname"",""type"":""text"",""data"":{""content"":""A""}}],""note"":""""}",,1700000000,1700000100,Personal
        alias,Shop,,,shop.x@passmail.net,,,,,1700000000,1700000100,Personal
        """#)
        XCTAssertEqual(result.source, .proton)
        XCTAssertEqual(result.items[0].userName, "ada@proton.me")
        XCTAssertEqual(result.items[0].urls, ["https://proton.me", "https://pm.example"])
        XCTAssertEqual(result.items[0].folder, ["Home/Work"], "a vault is one folder, whatever its name")
        XCTAssertEqual(result.items[1].urls.count, 2)
        XCTAssertEqual(result.items[1].fields, [.init(name: "Email", value: "ada@proton.me")])
        XCTAssertEqual(result.items[2].kind, .note)
        XCTAssertEqual(result.items[3].card?.expiry, CardExpiry(month: 8, year: 2030))
        XCTAssertEqual(result.items[3].card?.pin, "9999")
        XCTAssertEqual(result.items[3].notes, "mine")
        XCTAssertEqual(result.items[4].fields.map(\.name), ["Full name", "Nickname", "Social security number"])
        XCTAssertEqual(result.items[4].fields.last?.isHidden, true)
        XCTAssertEqual(result.items[5].userName, "shop.x@passmail.net")
    }

    func testOtherCSVsAndEncodings() throws {
        let excel = "Name;Login;Password\nOne;ada;p,w\n"
        XCTAssertEqual(try read(excel).items[0].password, "p,w")
        XCTAssertEqual(try read("\u{FEFF}" + excel).items[0].title, "One")
        XCTAssertEqual(try PasswordImport.read(excel.data(using: .utf16)!).items[0].userName, "ada")
        // A code that isn't valid Base32 isn't lost.
        let odd = try read("title,url,username,password,otpauth\nA,,u,p,not a code!")
        XCTAssertEqual(try entry("A", in: database(odd)).field("TOTP")?.value, "not a code!")
    }

    func testCardDetailsThatDoNotFitAreKept() throws {
        let result = try read(#"{"items":[{"type":3,"name":"Gift","card":{"number":"AB-12","expMonth":"8"}}]}"#)
        let gift = try entry("Gift", in: database(result))
        XCTAssertEqual(gift.field("Number")?.value, "AB-12")
        XCTAssertEqual(gift.field("Expiry date")?.value, "8")
    }

    func testRefusedFiles() {
        XCTAssertEqual(error(#"{"encrypted": true, "items": []}"#), .encrypted)
        XCTAssertEqual(error(#"{"encrypted": true, "passwordProtected": true, "data": "x"}"#), .passwordNeeded)
        XCTAssertEqual(error("a,b,c\n1,2,3"), .unknownFormat)
        XCTAssertEqual(error("{not json"), .unknownFormat)
        XCTAssertEqual(error("[1]"), .unknownFormat)
        XCTAssertEqual(error("name,url,username,password\n"), .empty)
        XCTAssertEqual(error(""), .empty)
        // Damaged archives are refused, not crashed on.
        let zip = ImportExportTests.safariZip
        for length in stride(from: 4, to: zip.count, by: 7) {
            XCTAssertThrowsError(try PasswordImport.read(zip.prefix(length)))
        }
        for i in 0..<zip.count {
            var damaged = zip
            damaged[i] ^= 0xFF
            _ = try? PasswordImport.read(damaged)
        }
    }

    // MARK: Export

    private func sample() -> Database {
        let db = Database.create(name: "Home", groups: [])
        let mail = db.createEntry(in: db.createGroup(named: "Work", in: db.root))
        mail.title = "Mail, home"; mail.userName = "ada"; mail.password = "p\"w\nx"; mail.url = "https://mail.example.com"; mail.notes = "n"
        mail.setValue("https://example.com", for: "KP2A_URL")
        mail.setValue("secret answer", for: "Question", protected: true)
        OTPConfig(uri: "otpauth://totp/Mail:ada?secret=\(secret)&issuer=Mail&digits=8&period=60&algorithm=SHA256")!.apply(to: mail)
        let visa = db.createEntry(in: db.root)
        visa.title = "Visa"; visa.userName = "bankuser"
        var card = PaymentCard()
        card.holder = "Ada"; card.number = "4111111111111111"; card.cvv = "123"; card.pin = "9999"
        card.expiry = CardExpiry(month: 8, year: 2030)
        card.apply(to: visa)
        let note = db.createEntry(in: db.root)
        note.title = "Just a note"; note.notes = "é — 🔑"
        let code = db.createEntry(in: db.root)
        code.title = "Only a code"
        OTPConfig(secret: Base32.decode(secret)!).apply(to: code)
        let old = db.createEntry(in: db.root)
        old.title = "Old"; old.password = "gone"
        db.delete(old)
        return db
    }

    func testBitwardenJSONRoundTrip() throws {
        let db = sample()
        let export = try PasswordExport.bitwardenJSON(db)
        XCTAssertEqual(export.count, 4)
        let back = try PasswordImport.read(export.data)
        XCTAssertEqual(back.source, .bitwarden)
        XCTAssertNil(back.items.first { $0.title == "Old" }, "the Recycle Bin isn't exported")

        let again = database(back)
        let mail = try entry("Mail, home", in: again)
        XCTAssertEqual(mail.path, "Imported / Work")
        XCTAssertEqual(mail.password, "p\"w\nx")
        XCTAssertEqual(URLMatcher.urls(of: mail), ["https://mail.example.com", "https://example.com"])
        XCTAssertEqual(OTPConfig.from(entry: mail), OTPConfig.from(entry: try entry("Mail, home", in: db)))
        XCTAssertEqual(mail.field("Question"), EntryField(key: "Question", value: "secret answer", isProtected: true))
        let visa = try entry("Visa", in: again)
        let card = try XCTUnwrap(PaymentCard.from(entry: visa))
        XCTAssertEqual(card.cvv, "123")
        XCTAssertEqual(card.pin, "9999")
        XCTAssertEqual(card.expiry, CardExpiry(month: 8, year: 2030))
        XCTAssertEqual(visa.field("Username")?.value, "bankuser")
        XCTAssertEqual(back.items.first { $0.title == "Just a note" }?.kind, .note)
        XCTAssertEqual(try entry("Just a note", in: again).notes, "é — 🔑")
        XCTAssertNotNil(OTPConfig.from(entry: try entry("Only a code", in: again)), "a one-time password is never left out")
    }

    func testCSVExport() throws {
        let export = PasswordExport.csv(sample())
        XCTAssertEqual(export.count, 2)
        XCTAssertEqual(export.skipped, 2)
        let rows = CSV.parse(String(decoding: export.data, as: UTF8.self))
        XCTAssertEqual(rows[0], ["name", "url", "username", "password", "note", "OTPAuth"])
        let mail = try XCTUnwrap(rows.first { $0[0] == "Mail, home" })
        XCTAssertEqual(Array(mail[1...4]), ["https://mail.example.com", "ada", "p\"w\nx", "n"])
        XCTAssertTrue(mail[5].hasPrefix("otpauth://totp/"))
        let back = try PasswordImport.read(export.data)
        XCTAssertEqual(back.source, .chrome)
        XCTAssertEqual(back.items.first { $0.title == "Mail, home" }?.otp, mail[5])
    }

    func testCSV() {
        XCTAssertEqual(CSV.parse("\"a;b\",\"c\"\"d\"\r\n1,\n"), [["a;b", "c\"d"], ["1", ""]])
        XCTAssertEqual(CSV.parse("\"\",x\n,,\n"), [["", "x"]])
        let odd = [["a,b", "c\"d", "e\r\nf", " g "], ["", "é🔑", "=1+1", "h"]]
        XCTAssertEqual(CSV.parse(CSV.write(odd)), odd)
    }

    /// An imported database saves and opens like any other.
    func testImportedDatabaseSaves() throws {
        let db = database(try PasswordImport.read(PasswordExport.bitwardenJSON(sample()).data))
        db.settings.kdf = .aes(rounds: 1000, seed: SecureRandom.bytes(32))
        let key = try CompositeKey(password: "x", keyFileData: nil)
        let reopened = try KDBX.open(try KDBX.save(db, key: key), key: key)
        XCTAssertEqual(reopened.allEntries.map(\.title).sorted(), db.allEntries.map(\.title).sorted())
    }

    private static let safariZip = Data(base64Encoded:
        "UEsDBBQAAAAIAGA1ll1QmEECTQAAALcDAAAaAAAAU2FmYXJpIEV4cG9ydC9IaXN0b3J5Lmpzb26rVspNLUlMSSxJVLJSqFYCMeJLKgtSlawUlD" +
        "Iyi0vyiyqVanUQbCuF6Gql0qIcsHxJSUGxlb5+ol5qRWJuQU4qSOWo7KjsqCxtZWNrAVBLAwQUAAAACABgNZZd6NIkWBQAAAASAAAAJgAAAF9f" +
        "TUFDT1NYL1NhZmFyaSBFeHBvcnQvLl9QYXNzd29yZHMuY3N2yyrNy9YpSCwuLs8vSuEy1DHiAgBQSwMEFAAAAAgAYDWWXZGowX2hAAAADgEAAB" +
        "8AAABTYWZhcmkgRXhwb3J0L1BheW1lbnRDYXJkcy5qc29ubU7LCsIwEPyVsOcirQ+Q3Dx48+ZRJGybFQNNUpKtGkr/XaJWVNzTMI+dGcASo0ZG" +
        "kGKAOvhrpKAcWgIpYI8nDAYKAdmiOHUPusNkybFqMOgIY/HLSHEYIEPleltTyJll9X356dPy6tpeKCSNaRLOvtUfUzYaxe4doltnArLxTlnv+A" +
        "xSrP9oiTCXz8tFOaktRlZ9JK3YWMqoASmq2Wo8jndQSwMEFAAAAAgAYDWWXfV/3SWJAAAAowAAABsAAABTYWZhcmkgRXhwb3J0L1Bhc3N3b3Jk" +
        "cy5jc3ZNysEKgkAQANC74D90ioKpPXgTJIqEqKillPI4uAMraDvsjNjnd6hD5/eqTnuC+naGWii+cCCwKDKF6OASlASuld2O6tOE3jhwT+s2DL" +
        "MFOlyCV2XJjfkTA+gQkLmnFU8AQRlH9bkxGpRN+Z05OtwItZG0OO7ujybb2/JgT5l92nknMlIsfjVNPlBLAQIUAxQAAAAIAGA1ll1QmEECTQAA" +
        "ALcDAAAaAAAAAAAAAAAAAACAAQAAAABTYWZhcmkgRXhwb3J0L0hpc3RvcnkuanNvblBLAQIUAxQAAAAIAGA1ll3o0iRYFAAAABIAAAAmAAAAAA" +
        "AAAAAAAACAAYUAAABfX01BQ09TWC9TYWZhcmkgRXhwb3J0Ly5fUGFzc3dvcmRzLmNzdlBLAQIUAxQAAAAIAGA1ll2RqMF9oQAAAA4BAAAfAAAA" +
        "AAAAAAAAAACAAd0AAABTYWZhcmkgRXhwb3J0L1BheW1lbnRDYXJkcy5qc29uUEsBAhQDFAAAAAgAYDWWXfV/3SWJAAAAowAAABsAAAAAAAAAAA" +
        "AAAIABuwEAAFNhZmFyaSBFeHBvcnQvUGFzc3dvcmRzLmNzdlBLBQYAAAAABAAEADIBAAB9AgAAAAA=")!
}
