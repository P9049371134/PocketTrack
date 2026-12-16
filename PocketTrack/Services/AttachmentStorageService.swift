//
//  AttachmentStorageService.swift
//  PocketTrack
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Manages offline, app-owned attachment storage inside Application Support
/// with resizing, JPEG compression, validation, and reference-safe deletion.
nonisolated final class AttachmentStorageService: @unchecked Sendable {
    enum AttachmentKind {
        case friendProfile
        case expenseReceipt

        var maxPixelDimension: Int {
            switch self {
            case .friendProfile: return 512
            case .expenseReceipt: return 1600
            }
        }

        var compressionQuality: CGFloat {
            switch self {
            case .friendProfile: return 0.78
            case .expenseReceipt: return 0.75
            }
        }

        var prefix: String {
            switch self {
            case .friendProfile: return "friend"
            case .expenseReceipt: return "receipt"
            }
        }
    }

    enum StorageError: LocalizedError, Equatable {
        case invalidImageData
        case invalidFilename
        case failedToEncodeJPEG
        case failedToWriteFile

        var errorDescription: String? {
            switch self {
            case .invalidImageData:
                return "The selected photo could not be read as a valid image."
            case .invalidFilename:
                return "Attachment filename is invalid."
            case .failedToEncodeJPEG:
                return "Unable to compress the selected image."
            case .failedToWriteFile:
                return "Unable to save the photo to local app storage."
            }
        }
    }

    enum AttachmentReferenceState: Equatable, Sendable {
        case referenced
        case unreferenced
        case unknown
    }

    enum AttachmentDeletionOutcome: Equatable, Sendable {
        case deleted
        case keptReferenced
        case keptUnknownReference
        case invalidFilename
        case fileNotFound
        case deleteFailed
    }

    static let shared = AttachmentStorageService()

    let directoryURL: URL
    private let fileManager: FileManager
    private let fileRemover: @Sendable (URL) throws -> Void
    private let existenceLock = NSLock()
    private var existenceCache: [String: Bool] = [:]
    #if canImport(UIKit)
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 180
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    #endif

    init(
        baseDirectoryURL: URL? = nil,
        fileManager: FileManager = .default,
        fileRemover: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.fileManager = fileManager
        if let fileRemover {
            self.fileRemover = fileRemover
        } else {
            nonisolated(unsafe) let activeFileManager = fileManager
            self.fileRemover = { url in
                try activeFileManager.removeItem(at: url)
            }
        }
        if let baseDirectoryURL {
            self.directoryURL = baseDirectoryURL.appendingPathComponent("PocketTrackAttachments", isDirectory: true)
        } else {
            let base = AppRuntimeIdentity.applicationSupportBaseURL(fileManager: fileManager)
            self.directoryURL = base.appendingPathComponent("PocketTrackAttachments", isDirectory: true)
        }
        ensureDirectoryExists()
    }

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    /// Validates that raw bytes decode to an image.
    static func isValidImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0 && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// Validates that a filename is a simple basename with no directory traversal.
    static func isSafeFilename(_ filename: String) -> Bool {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard filename == trimmed,
              !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              trimmed == (trimmed as NSString).lastPathComponent else {
            return false
        }
        return true
    }

    /// Resizes (keeping aspect ratio and EXIF orientation) and compresses image data to JPEG.
    static func processImageData(_ rawData: Data, kind: AttachmentKind) throws -> Data {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw StorageError.invalidImageData
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: kind.maxPixelDimension
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw StorageError.invalidImageData
        }

        let outputData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            outputData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw StorageError.failedToEncodeJPEG
        }

        let destinationProperties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: kind.compressionQuality
        ]
        CGImageDestinationAddImage(destination, cgImage, destinationProperties as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw StorageError.failedToEncodeJPEG
        }

        return outputData as Data
    }

    /// Compresses and writes a new attachment file with a unique filename, returning that filename.
    func saveImageData(_ rawData: Data, kind: AttachmentKind) throws -> String {
        let compressed = try Self.processImageData(rawData, kind: kind)
        let filename = "\(kind.prefix)-\(UUID().uuidString).jpg"
        try writeValidatedData(compressed, filename: filename)
        return filename
    }

    /// Writes already-validated image bytes under an explicit filename (used during backup restore).
    func writeValidatedData(_ data: Data, filename: String) throws {
        guard Self.isSafeFilename(filename) else {
            throw StorageError.invalidFilename
        }
        guard Self.isValidImageData(data) else {
            throw StorageError.invalidImageData
        }
        ensureDirectoryExists()
        let destinationURL = directoryURL.appendingPathComponent(filename, isDirectory: false)
        do {
            try data.write(to: destinationURL, options: .atomic)
            setCachedFileExists(true, for: filename)
            invalidateThumbnailCache(for: filename)
        } catch {
            throw StorageError.failedToWriteFile
        }
    }

    func fileURL(for filename: String) -> URL? {
        guard Self.isSafeFilename(filename) else { return nil }
        let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
        guard fileExists(filename: filename) else { return nil }
        return url
    }

    func loadImageData(filename: String?) -> Data? {
        guard let filename, let url = fileURL(for: filename),
              let data = try? Data(contentsOf: url),
              Self.isValidImageData(data) else {
            return nil
        }
        return data
    }

    func fileExists(filename: String?) -> Bool {
        guard let filename, Self.isSafeFilename(filename) else { return false }
        existenceLock.lock()
        if let cached = existenceCache[filename] {
            existenceLock.unlock()
            return cached
        }
        existenceLock.unlock()

        let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
        let exists = fileManager.fileExists(atPath: url.path)
        setCachedFileExists(exists, for: filename)
        return exists
    }

    @discardableResult
    func removeFile(filename: String?) -> Bool {
        guard let filename, Self.isSafeFilename(filename) else { return false }
        let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            setCachedFileExists(false, for: filename)
            invalidateThumbnailCache(for: filename)
            return true
        }
        do {
            try fileRemover(url)
            setCachedFileExists(false, for: filename)
            invalidateThumbnailCache(for: filename)
            return true
        } catch {
            invalidateFileExistenceCache(for: filename)
            return false
        }
    }

    #if canImport(UIKit)
    /// Synchronously returns an already-decoded thumbnail from memory without performing disk I/O.
    func cachedThumbnailImage(for filename: String?, maxPixelDimension: CGFloat = 160) -> UIImage? {
        guard let filename, Self.isSafeFilename(filename) else { return nil }
        let key = thumbnailCacheKey(filename: filename, maxPixelDimension: maxPixelDimension)
        return thumbnailCache.object(forKey: key)
    }

    /// Decodes a downsampled display thumbnail off the main actor and stores it in a bounded memory cache.
    func loadThumbnailImage(for filename: String?, maxPixelDimension: CGFloat = 160) async -> UIImage? {
        guard let filename, Self.isSafeFilename(filename) else { return nil }
        if let cached = cachedThumbnailImage(for: filename, maxPixelDimension: maxPixelDimension) {
            return cached
        }
        guard let url = fileURL(for: filename) else { return nil }

        let targetPixels = max(32, Int(maxPixelDimension.rounded(.up)))
        let decoded: UIImage? = await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixels
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                    ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }.value

        if let decoded {
            let cost = decoded.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            thumbnailCache.setObject(
                decoded,
                forKey: thumbnailCacheKey(filename: filename, maxPixelDimension: maxPixelDimension),
                cost: cost
            )
        }
        return decoded
    }
    #endif

    private func setCachedFileExists(_ exists: Bool, for filename: String) {
        existenceLock.lock()
        existenceCache[filename] = exists
        existenceLock.unlock()
    }

    private func invalidateFileExistenceCache(for filename: String) {
        existenceLock.lock()
        existenceCache.removeValue(forKey: filename)
        existenceLock.unlock()
    }

    private func invalidateAllFileExistenceCaches() {
        existenceLock.lock()
        existenceCache.removeAll()
        existenceLock.unlock()
    }

    private func thumbnailCacheKey(filename: String, maxPixelDimension: CGFloat) -> NSString {
        "\(filename)#\(Int(maxPixelDimension.rounded(.up)))" as NSString
    }

    private func invalidateThumbnailCache(for filename: String) {
        #if canImport(UIKit)
        // Bounded common avatar/receipt display sizes
        for bucket in [64, 80, 96, 120, 160, 240, 320, 480] {
            thumbnailCache.removeObject(forKey: "\(filename)#\(bucket)" as NSString)
        }
        #endif
    }

    /// Evaluates whether `filename` is currently referenced by any `Friend` or `Transaction` in SwiftData.
    /// Returns `.unknown` whenever either fetch fails or the filename fails path-safety validation.
    @MainActor
    func referenceState(
        for filename: String,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) -> AttachmentReferenceState {
        guard Self.isSafeFilename(filename) else {
            return .unknown
        }

        do {
            let friends = try operations.fetchFriends(context)
            let transactions = try operations.fetchTransactions(context)
            let isReferenced = friends.contains { $0.profilePhotoFilename == filename }
                || transactions.contains { $0.receiptPhotoFilename == filename }
            return isReferenced ? .referenced : .unreferenced
        } catch {
            return .unknown
        }
    }

    /// Deletes a file only when reference fetches succeed AND confirm no remaining `Friend`
    /// or `Transaction` in SwiftData references it. Failed fetches preserve the file.
    @MainActor
    @discardableResult
    func deleteFileIfUnreferenced(
        _ filename: String?,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) -> AttachmentDeletionOutcome {
        guard let filename else { return .fileNotFound }
        guard Self.isSafeFilename(filename) else { return .invalidFilename }

        switch referenceState(for: filename, in: context, operations: operations) {
        case .referenced:
            return .keptReferenced
        case .unknown:
            return .keptUnknownReference
        case .unreferenced:
            let url = directoryURL.appendingPathComponent(filename, isDirectory: false)
            guard fileManager.fileExists(atPath: url.path) else {
                return .fileNotFound
            }
            do {
                try fileRemover(url)
                setCachedFileExists(false, for: filename)
                invalidateThumbnailCache(for: filename)
                return .deleted
            } catch {
                invalidateFileExistenceCache(for: filename)
                return .deleteFailed
            }
        }
    }

    /// Removes leftover files in the attachments directory only when SwiftData reference fetches succeed.
    @MainActor
    @discardableResult
    func cleanupOrphanedFiles(
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) -> Int {
        let friends: [Friend]
        let transactions: [Transaction]
        do {
            friends = try operations.fetchFriends(context)
            transactions = try operations.fetchTransactions(context)
        } catch {
            // Unknown reference state: never risk deleting active financial attachments.
            return 0
        }

        var referenced = Set<String>()
        for friend in friends {
            if let file = friend.profilePhotoFilename {
                referenced.insert(file)
            }
        }
        for tx in transactions {
            if let file = tx.receiptPhotoFilename {
                referenced.insert(file)
            }
        }

        guard let contents = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var deletedCount = 0
        for fileURL in contents {
            let name = fileURL.lastPathComponent
            guard Self.isSafeFilename(name), !referenced.contains(name) else { continue }
            do {
                try fileRemover(fileURL)
                setCachedFileExists(false, for: name)
                invalidateThumbnailCache(for: name)
                deletedCount += 1
            } catch {
                // Leave file safely on disk if removal fails.
            }
        }
        if deletedCount > 0 {
            invalidateAllFileExistenceCaches()
        }
        return deletedCount
    }
}
