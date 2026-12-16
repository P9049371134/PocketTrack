//
//  EncryptedBackupService.swift
//  PocketTrack
//
//  Password-protected offline backup encryption & authentication using Apple's
//  CryptoKit AES-256-GCM and CommonCrypto PBKDF2-HMAC-SHA256.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Versioned encrypted container written by `EncryptedBackupService`.
nonisolated struct EncryptedPocketTrackBackupEnvelope: Codable, Sendable, Equatable {
    static let expectedFormat = "PocketTrackEncryptedBackup"
    static let expectedApplicationName = "PocketTrack"
    static let currentEncryptionVersion = 1
    static let supportedEncryptionVersions: Set<Int> = [1]
    static let expectedKDF = "PBKDF2-HMAC-SHA256"

    let format: String
    let applicationName: String
    let encryptionVersion: Int
    let kdf: String
    let iterations: Int
    let saltBase64: String
    let nonceBase64: String
    let ciphertextBase64: String
    let tagBase64: String
}

nonisolated enum EncryptedBackupService {
    enum EncryptionError: LocalizedError, Equatable {
        case emptyPassword
        case passwordsDoNotMatch
        case fileTooLarge(maxMB: Int)
        case unsupportedVersion(Int)
        case corruptedEncryptedFile
        case invalidKDFParameters
        case keyDerivationFailed
        case incorrectPasswordOrTampered
        case encryptionFailed

        var errorDescription: String? {
            switch self {
            case .emptyPassword:
                return "Enter a backup password."
            case .passwordsDoNotMatch:
                return "Backup passwords do not match."
            case .fileTooLarge(let maxMB):
                return "Encrypted backup exceeds the \(maxMB) MB safety limit."
            case .unsupportedVersion(let version):
                return "Encrypted backup version \(version) is not supported."
            case .corruptedEncryptedFile:
                return "The selected encrypted backup file is invalid or corrupted."
            case .invalidKDFParameters:
                return "The backup file contains unsupported key-derivation settings."
            case .keyDerivationFailed:
                return "Unable to derive encryption key securely."
            case .incorrectPasswordOrTampered:
                return "Incorrect backup password, or the backup file was modified or corrupted."
            case .encryptionFailed:
                return "Unable to encrypt backup data."
            }
        }
    }

    static let defaultIterations = 310_000
    static let minAllowedIterations = 100_000
    static let maxAllowedIterations = 1_000_000
    static let saltByteCount = 16
    static let nonceByteCount = 12
    static let tagByteCount = 16
    static let keyByteCount = 32
    static let maxEncryptedFileBytes = 75 * 1024 * 1024

    /// Returns `true` when `data` decodes as an encrypted PocketTrack backup envelope.
    static func isEncryptedEnvelope(_ data: Data) -> Bool {
        guard data.count <= maxEncryptedFileBytes,
              let envelope = try? JSONDecoder().decode(EncryptedPocketTrackBackupEnvelope.self, from: data) else {
            return false
        }
        return envelope.format == EncryptedPocketTrackBackupEnvelope.expectedFormat
    }

    /// Encrypts plaintext JSON backup bytes with AES-256-GCM and a PBKDF2-HMAC-SHA256 derived key.
    static func encrypt(
        plaintextJSON: Data,
        password: String,
        iterations: Int = defaultIterations
    ) throws -> Data {
        guard !password.isEmpty else {
            throw EncryptionError.emptyPassword
        }
        guard iterations >= minAllowedIterations && iterations <= maxAllowedIterations else {
            throw EncryptionError.invalidKDFParameters
        }
        guard plaintextJSON.count <= BackupServiceLimits.maxImportFileBytes else {
            throw EncryptionError.fileTooLarge(maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024))
        }

        let salt = try randomBytes(count: saltByteCount)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let nonce = AES.GCM.Nonce()
        let aad = makeAAD(version: EncryptedPocketTrackBackupEnvelope.currentEncryptionVersion, iterations: iterations)

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(plaintextJSON, using: key, nonce: nonce, authenticating: aad)
        } catch {
            throw EncryptionError.encryptionFailed
        }

        let envelope = EncryptedPocketTrackBackupEnvelope(
            format: EncryptedPocketTrackBackupEnvelope.expectedFormat,
            applicationName: EncryptedPocketTrackBackupEnvelope.expectedApplicationName,
            encryptionVersion: EncryptedPocketTrackBackupEnvelope.currentEncryptionVersion,
            kdf: EncryptedPocketTrackBackupEnvelope.expectedKDF,
            iterations: iterations,
            saltBase64: salt.base64EncodedString(),
            nonceBase64: Data(nonce).base64EncodedString(),
            ciphertextBase64: sealedBox.ciphertext.base64EncodedString(),
            tagBase64: sealedBox.tag.base64EncodedString()
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(envelope)
    }

    /// Authenticates and decrypts an encrypted backup envelope, rejecting wrong passwords or tampered payloads.
    static func decrypt(encryptedData: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw EncryptionError.emptyPassword
        }
        guard encryptedData.count <= maxEncryptedFileBytes else {
            throw EncryptionError.fileTooLarge(maxMB: maxEncryptedFileBytes / (1024 * 1024))
        }

        let envelope: EncryptedPocketTrackBackupEnvelope
        do {
            envelope = try JSONDecoder().decode(EncryptedPocketTrackBackupEnvelope.self, from: encryptedData)
        } catch {
            throw EncryptionError.corruptedEncryptedFile
        }

        guard envelope.format == EncryptedPocketTrackBackupEnvelope.expectedFormat,
              envelope.applicationName == EncryptedPocketTrackBackupEnvelope.expectedApplicationName else {
            throw EncryptionError.corruptedEncryptedFile
        }
        guard EncryptedPocketTrackBackupEnvelope.supportedEncryptionVersions.contains(envelope.encryptionVersion) else {
            throw EncryptionError.unsupportedVersion(envelope.encryptionVersion)
        }
        guard envelope.kdf == EncryptedPocketTrackBackupEnvelope.expectedKDF,
              envelope.iterations >= minAllowedIterations,
              envelope.iterations <= maxAllowedIterations else {
            throw EncryptionError.invalidKDFParameters
        }

        guard let salt = Data(base64Encoded: envelope.saltBase64),
              salt.count >= saltByteCount && salt.count <= 64,
              let nonceData = Data(base64Encoded: envelope.nonceBase64),
              nonceData.count == nonceByteCount,
              let ciphertext = Data(base64Encoded: envelope.ciphertextBase64),
              ciphertext.count <= BackupServiceLimits.maxImportFileBytes,
              let tag = Data(base64Encoded: envelope.tagBase64),
              tag.count == tagByteCount else {
            throw EncryptionError.corruptedEncryptedFile
        }

        let nonce: AES.GCM.Nonce
        let sealedBox: AES.GCM.SealedBox
        do {
            nonce = try AES.GCM.Nonce(data: nonceData)
            sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw EncryptionError.corruptedEncryptedFile
        }

        let key = try deriveKey(password: password, salt: salt, iterations: envelope.iterations)
        let aad = makeAAD(version: envelope.encryptionVersion, iterations: envelope.iterations)

        do {
            let decrypted = try AES.GCM.open(sealedBox, using: key, authenticating: aad)
            guard decrypted.count <= BackupServiceLimits.maxImportFileBytes else {
                throw EncryptionError.fileTooLarge(maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024))
            }
            return decrypted
        } catch let known as EncryptionError {
            throw known
        } catch {
            throw EncryptionError.incorrectPasswordOrTampered
        }
    }

    // MARK: - Private Crypto Helpers

    private static func makeAAD(version: Int, iterations: Int) -> Data {
        Data("PocketTrackEncryptedBackup:v\(version):\(iterations)".utf8)
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw EncryptionError.encryptionFailed
        }
        return Data(bytes)
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var derivedBytes = [UInt8](repeating: 0, count: keyByteCount)

        let derivationStatus: Int32 = passwordData.withUnsafeBytes { passwordRaw in
            salt.withUnsafeBytes { saltRaw in
                guard let passwordBase = passwordRaw.bindMemory(to: Int8.self).baseAddress,
                      let saltBase = saltRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return Int32(kCCParamError)
                }
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBase,
                    passwordData.count,
                    saltBase,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derivedBytes,
                    keyByteCount
                )
            }
        }

        guard derivationStatus == kCCSuccess else {
            throw EncryptionError.keyDerivationFailed
        }

        defer {
            derivedBytes.resetBytes(in: 0..<derivedBytes.count)
        }
        return SymmetricKey(data: derivedBytes)
    }
}

/// Shared nonisolated size and decode caps referenced by both `BackupService` and `EncryptedBackupService`.
nonisolated enum BackupServiceLimits {
    static let maxImportFileBytes = 50 * 1024 * 1024
    static let maxDecodedAttachmentBytes = 10 * 1024 * 1024
    static let maxTotalAttachmentBytes = 80 * 1024 * 1024
    static let maxAttachmentCount = 500
    static let maxRecordCount = 50_000
}
