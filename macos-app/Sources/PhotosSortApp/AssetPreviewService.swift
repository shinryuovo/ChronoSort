import AppKit
import CoreGraphics
import Foundation
import Photos

struct AssetPreviewMetadata: Sendable, Hashable {
    let originalFilename: String?
    let mediaKind: String
    let isVideo: Bool
    let durationSeconds: TimeInterval?
    let pixelWidth: Int
    let pixelHeight: Int

    var dimensionsText: String? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var formattedDuration: String? {
        guard isVideo, let durationSeconds, durationSeconds > 0 else { return nil }
        let total = Int(round(durationSeconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct AssetPreviewPayload: Sendable {
    let cgImage: CGImage?
    let metadata: AssetPreviewMetadata?
}

private final class SyncImageBox: @unchecked Sendable {
    var cgImage: CGImage?
}

/// On-demand cached loader for PhotoKit thumbnails and original filenames.
@MainActor
final class AssetPreviewCache {
    static let shared = AssetPreviewCache()

    private var thumbnailCache: [String: NSImage] = [:]
    private var largePreviewCache: [String: NSImage] = [:]
    private var metadataCache: [String: AssetPreviewMetadata] = [:]
    private var missingThumbnails: Set<String> = []

    private init() {}

    func clear() {
        thumbnailCache.removeAll()
        largePreviewCache.removeAll()
        metadataCache.removeAll()
        missingThumbnails.removeAll()
    }

    func cachedThumbnail(for uuid: String) -> NSImage? {
        thumbnailCache[uuid]
    }

    func cachedMetadata(for uuid: String) -> AssetPreviewMetadata? {
        metadataCache[uuid]
    }

    func loadThumbnailAndMetadata(for uuid: String) async -> (image: NSImage?, metadata: AssetPreviewMetadata?) {
        if let img = thumbnailCache[uuid], let meta = metadataCache[uuid] {
            return (img, meta)
        }
        if missingThumbnails.contains(uuid), let meta = metadataCache[uuid] {
            return (nil, meta)
        }

        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return (nil, nil)
        }

        let payload = await Task.detached(priority: .utility) {
            Self.fetchFromPhotoKit(
                uuid: uuid,
                targetSize: CGSize(width: 140, height: 140),
                contentMode: .aspectFill,
                allowNetwork: false
            )
        }.value

        let nsImage = payload.cgImage.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        if let nsImage {
            if thumbnailCache.count > 400 {
                thumbnailCache.removeAll()
            }
            thumbnailCache[uuid] = nsImage
        } else {
            missingThumbnails.insert(uuid)
        }
        if let meta = payload.metadata {
            if metadataCache.count > 1000 {
                metadataCache.removeAll()
            }
            metadataCache[uuid] = meta
        }
        return (nsImage, payload.metadata)
    }

    func loadLargePreview(for uuid: String) async -> (image: NSImage?, metadata: AssetPreviewMetadata?) {
        if let img = largePreviewCache[uuid] {
            return (img, metadataCache[uuid])
        }

        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return (nil, nil)
        }

        let payload = await Task.detached(priority: .userInitiated) {
            Self.fetchFromPhotoKit(
                uuid: uuid,
                targetSize: CGSize(width: 900, height: 680),
                contentMode: .aspectFit,
                allowNetwork: true
            )
        }.value

        let nsImage = payload.cgImage.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        if let nsImage {
            if largePreviewCache.count > 40 {
                largePreviewCache.removeAll()
            }
            largePreviewCache[uuid] = nsImage
        }
        if let meta = payload.metadata {
            metadataCache[uuid] = meta
        }
        return (nsImage ?? thumbnailCache[uuid], payload.metadata ?? metadataCache[uuid])
    }

    nonisolated private static func fetchFromPhotoKit(
        uuid: String,
        targetSize: CGSize,
        contentMode: PHImageContentMode,
        allowNetwork: Bool
    ) -> AssetPreviewPayload {
        let localID = "\(uuid)/L0/001"
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
        guard let asset = fetch.firstObject else {
            return AssetPreviewPayload(cgImage: nil, metadata: nil)
        }

        let resources = PHAssetResource.assetResources(for: asset)
        let primaryResource = resources.first(where: { $0.type == .photo || $0.type == .video }) ?? resources.first
        let isVideo = asset.mediaType == .video
        let mediaKind: String
        if isVideo {
            mediaKind = "视频"
        } else if asset.mediaSubtypes.contains(.photoLive) {
            mediaKind = "实况照片"
        } else if asset.mediaSubtypes.contains(.photoScreenshot) {
            mediaKind = "截屏"
        } else {
            mediaKind = "照片"
        }

        let metadata = AssetPreviewMetadata(
            originalFilename: primaryResource?.originalFilename,
            mediaKind: mediaKind,
            isVideo: isVideo,
            durationSeconds: isVideo ? asset.duration : nil,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight
        )

        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = allowNetwork

        let box = SyncImageBox()
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: contentMode,
            options: options
        ) { image, _ in
            if let image {
                var proposed = NSRect(origin: .zero, size: image.size)
                box.cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
            }
        }

        return AssetPreviewPayload(cgImage: box.cgImage, metadata: metadata)
    }
}
