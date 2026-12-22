// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Bitwarden's password-protected export: its JSON, encrypted with AES-256-CBC and authenticated with
/// HMAC-SHA-256, with keys derived from the password by PBKDF2 or Argon2id. Bitwarden imports it into any
/// account, and so do SaveKey and other apps that read the format.
enum BitwardenEncryptedFile {
    /// What Bitwarden uses by default, and OWASP recommends for PBKDF2 with HMAC-SHA-256.
    static let defaultIterations: UInt32 = 600_000

    private enum KDF {
        case pbkdf2(iterations: UInt32)
        case argon2id(iterations: UInt32, memoryMiB: UInt32, parallelism: UInt32)

        /// The limits Bitwarden's own apps accept: a file can come from anywhere, and an absurd value would
        /// use up the memory or never finish.
        init?(_ file: [String: Any]) {
            func value(_ key: String, _ allowed: ClosedRange<Int>) -> UInt32? {
                (file[key] as? Int).flatMap { allowed.contains($0) ? UInt32($0) : nil }
            }
            switch file["kdfType"] as? Int {
            case 0:
                guard let iterations = value("kdfIterations", 5000...2_000_000) else { return nil }
                self = .pbkdf2(iterations: iterations)
            case 1:
                guard let iterations = value("kdfIterations", 2...10), let memory = value("kdfMemory", 16...1024),
                      let parallelism = value("kdfParallelism", 1...16) else { return nil }
                self = .argon2id(iterations: iterations, memoryMiB: memory, parallelism: parallelism)
            default:
                return nil
            }
        }
    }

    private struct Keys {
        let encryption: Data
        let authentication: Data

        /// The salt is used as the text in the file, not as the bytes that text stands for.
        init(password: String, salt: String, kdf: KDF) throws {
            let password = Data(password.utf8), salt = Data(salt.utf8)
            let key: Data
            switch kdf {
            case .pbkdf2(let iterations):
                key = try PBKDF2.sha256(password: password, salt: salt, iterations: iterations)
            case .argon2id(let iterations, let memoryMiB, let parallelism):
                key = try Argon2.hash(password: password, salt: Hash.sha256(salt), iterations: iterations,
                                      memoryKiB: memoryMiB * 1024, parallelism: parallelism, variant: .id)
            }
            // HKDF-Expand (RFC 5869), one block for each key.
            encryption = Hash.hmacSHA256(key: key, data: Data("enc".utf8) + Data([1]))
            authentication = Hash.hmacSHA256(key: key, data: Data("mac".utf8) + Data([1]))
        }

        /// "2.<iv>|<ciphertext>|<mac>", each in Base64.
        func seal(_ plain: Data) throws -> String {
            let iv = SecureRandom.bytes(16)
            let ciphertext = try AESCipher.cbcEncrypt(key: encryption, iv: iv, plaintext: plain)
            let mac = Hash.hmacSHA256(key: authentication, data: iv + ciphertext)
            return "2." + [iv, ciphertext, mac].map { $0.base64EncodedString() }.joined(separator: "|")
        }

        /// nil when the password is wrong or the text was changed.
        func open(_ sealed: String) -> Data? {
            guard sealed.hasPrefix("2.") else { return nil }
            let parts = sealed.dropFirst(2).split(separator: "|", omittingEmptySubsequences: false)
                .compactMap { Data(base64Encoded: String($0)) }
            guard parts.count == 3, parts[0].count == 16, parts[2].count == 32 else { return nil }
            let mac = Hash.hmacSHA256(key: authentication, data: parts[0] + parts[1])
            // Compares every byte, whatever the first difference is.
            guard zip(mac, parts[2]).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return nil }
            return try? AESCipher.cbcDecrypt(key: encryption, iv: parts[0], ciphertext: parts[1])
        }
    }

    static func seal(_ json: Data, password: String, iterations: UInt32 = defaultIterations) throws -> Data {
        let salt = SecureRandom.bytes(16).base64EncodedString()
        let keys = try Keys(password: password, salt: salt, kdf: .pbkdf2(iterations: iterations))
        let file: [String: Any] = [
            "encrypted": true,
            "passwordProtected": true,
            "salt": salt,
            "kdfType": 0,
            "kdfIterations": Int(iterations),
            // Any text will do: it only tells whether the password is right.
            "encKeyValidation_DO_NOT_EDIT": try keys.seal(Data(UUID().uuidString.lowercased().utf8)),
            "data": try keys.seal(json),
        ]
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func open(_ file: [String: Any], password: String) throws -> Data {
        guard let salt = file["salt"] as? String, let validation = file["encKeyValidation_DO_NOT_EDIT"] as? String,
              let data = file["data"] as? String, let kdf = KDF(file) else { throw PasswordImport.ImportError.unknownFormat }
        guard !password.isEmpty, let keys = try? Keys(password: password, salt: salt, kdf: kdf),
              keys.open(validation) != nil else { throw PasswordImport.ImportError.wrongPassword }
        // The password is right, so the contents were damaged or changed.
        guard let json = keys.open(data) else { throw PasswordImport.ImportError.damaged }
        return json
    }
}
