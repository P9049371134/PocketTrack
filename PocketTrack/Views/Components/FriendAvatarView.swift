//
//  FriendAvatarView.swift
//  PocketTrack
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Circular friend avatar that renders a locally stored profile photo when available,
/// falling back cleanly to a semantic initial badge if no photo exists or the file is missing.
struct FriendAvatarView: View {
    let name: String
    let photoFilename: String?
    let accentColor: Color
    var size: CGFloat = 40
    var previewImageData: Data? = nil

    #if canImport(UIKit)
    @Environment(\.displayScale) private var displayScale
    @State private var loadedThumbnail: UIImage?
    @State private var loadedKey: String?
    #endif

    private var targetPixelSize: CGFloat {
        #if canImport(UIKit)
        return (size * max(2, displayScale)).rounded(.up)
        #else
        return size * 3
        #endif
    }

    private var renderCacheKey: String {
        "\(photoFilename ?? "")#\(Int(targetPixelSize))"
    }

    var body: some View {
        Group {
            #if canImport(UIKit)
            if let previewImageData, let previewImage = UIImage(data: previewImageData) {
                avatarImage(previewImage)
            } else if let displayImage = resolvedCachedOrLoadedImage {
                avatarImage(displayImage)
            } else {
                fallbackAvatar
            }
            #else
            fallbackAvatar
            #endif
        }
        #if canImport(UIKit)
        .task(id: renderCacheKey) {
            guard previewImageData == nil, let photoFilename else {
                loadedThumbnail = nil
                loadedKey = renderCacheKey
                return
            }
            if let hit = AttachmentStorageService.shared.cachedThumbnailImage(
                for: photoFilename,
                maxPixelDimension: targetPixelSize
            ) {
                loadedThumbnail = hit
                loadedKey = renderCacheKey
                return
            }
            let currentKey = renderCacheKey
            let loaded = await AttachmentStorageService.shared.loadThumbnailImage(
                for: photoFilename,
                maxPixelDimension: targetPixelSize
            )
            guard !Task.isCancelled else { return }
            loadedThumbnail = loaded
            loadedKey = currentKey
        }
        #endif
        .accessibilityLabel("\(name) avatar")
    }

    #if canImport(UIKit)
    private var resolvedCachedOrLoadedImage: UIImage? {
        if let hit = AttachmentStorageService.shared.cachedThumbnailImage(
            for: photoFilename,
            maxPixelDimension: targetPixelSize
        ) {
            return hit
        }
        return loadedKey == renderCacheKey ? loadedThumbnail : nil
    }

    private func avatarImage(_ uiImage: UIImage) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .strokeBorder(accentColor.opacity(0.35), lineWidth: 1.5)
            )
    }
    #endif

    private var fallbackAvatar: some View {
        ZStack {
            Circle()
                .fill(accentColor.opacity(0.14))
                .frame(width: size, height: size)

            Text(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased())
                .font(.system(size: max(14, size * 0.4), weight: .bold))
                .foregroundStyle(accentColor)
        }
    }
}
