// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// PBKDF2 with HMAC-SHA-256 (RFC 8018), for a 32-byte key. CommonCrypto on Apple platforms.
enum PBKDF2 {
    static func sha256(password: Data, salt: Data, iterations: UInt32) throws -> Data {
        guard iterations > 0, !password.isEmpty, !salt.isEmpty else { throw KDBXError.invalidKDFParameters }
        #if canImport(CommonCrypto)
        var key = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                     saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &key, key.count)
            }
        }
        guard status == Int32(kCCSuccess) else { throw KDBXError.invalidKDFParameters }
        return Data(key)
        #else
        var block = [UInt8](Hash.hmacSHA256(key: password, data: salt + Data([0, 0, 0, 1])))
        var key = block
        let secret = [UInt8](password)
        for _ in 1..<max(iterations, 1) {
            block = softHMAC(key: secret, message: block, blockSize: 64, hash: SoftSHA256.hash)
            for i in 0..<key.count { key[i] ^= block[i] }
        }
        return Data(key)
        #endif
    }
}
