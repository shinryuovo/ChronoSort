import Foundation
import Photos

public enum PhotoKitAuthState: String, Sendable {
    case authorized
    case limited
    case denied
    case restricted
    case notDetermined
}

public protocol PhotoKitControlling: Sendable {
    func authorizationState() -> PhotoKitAuthState
    func requestReadWriteAuthorization() async -> PhotoKitAuthState
    func countUserLibraryInversions() throws -> (total: Int, inversions: Int)
    func setFavorites(uuids: [String], targetFavorite: Bool) async throws -> Int
}

/// Native macOS PhotoKit wrapper (no osascript subprocesses required).
public struct NativePhotoKitBridge: PhotoKitControlling {
    public init() {}

    public func authorizationState() -> PhotoKitAuthState {
        mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestReadWriteAuthorization() async -> PhotoKitAuthState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return mapStatus(status)
    }

    private func mapStatus(_ status: PHAuthorizationStatus) -> PhotoKitAuthState {
        switch status {
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    public func countUserLibraryInversions() throws -> (total: Int, inversions: Int) {
        guard authorizationState() == .authorized else {
            throw PhotosSortError.photosAuthorizationDenied
        }
        let opts = PHFetchOptions()
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumUserLibrary,
            options: opts
        )
        guard let library = collections.firstObject else {
            return (0, 0)
        }
        let assets = PHAsset.fetchAssets(in: library, options: opts)
        var inversions = 0
        var prevDate: TimeInterval?
        assets.enumerateObjects { asset, _, _ in
            guard let created = asset.creationDate?.timeIntervalSince1970 else { return }
            if let prev = prevDate, prev > created {
                inversions += 1
            }
            prevDate = created
        }
        return (assets.count, inversions)
    }

    public func setFavorites(uuids: [String], targetFavorite: Bool) async throws -> Int {
        guard authorizationState() == .authorized else {
            throw PhotosSortError.photosAuthorizationDenied
        }
        let localIDs = uuids.map { "\($0)/L0/001" }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: PHFetchOptions())
        guard fetchResult.count == localIDs.count else {
            throw PhotosSortError.assetNotFound("PhotoKit 仅返回 \(fetchResult.count)/\(localIDs.count) 项")
        }

        var toUpdate: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in
            if !asset.isHidden && asset.canPerform(.properties) && asset.isFavorite != targetFavorite {
                toUpdate.append(asset)
            }
        }
        guard !toUpdate.isEmpty else { return 0 }

        try await PHPhotoLibrary.shared().performChanges {
            for asset in toUpdate {
                PHAssetChangeRequest(for: asset).isFavorite = targetFavorite
            }
        }
        return toUpdate.count
    }
}

/// Coordinates crash-safe batch favorite toggles + read-only cloudCache confirmation.
public actor SyncOrchestrator {
    private let engine: PhotosAuditEngine
    private let photoKit: PhotoKitControlling
    private var pauseRequested = false

    public init(engine: PhotosAuditEngine, photoKit: PhotoKitControlling) {
        self.engine = engine
        self.photoKit = photoKit
    }

    public func requestSafePause() {
        pauseRequested = true
    }

    public func resetPauseFlag() {
        pauseRequested = false
    }

    public func recoverPendingIfNeeded(
        timeoutSeconds: TimeInterval = 360,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws {
        let pending = try engine.loadPendingUUIDs()
        guard !pending.isEmpty else { return }

        let baseline = try engine.loadBaseline()
        guard let firstBase = baseline[pending[0]] else {
            throw PhotosSortError.assetNotFound(pending[0])
        }
        let origFav = firstBase.favorite
        guard pending.allSatisfy({ baseline[$0]?.favorite == origFav }) else {
            throw PhotosSortError.mixedPendingFavorites
        }

        onProgress(
            SyncBatchUpdate(
                stage: "恢复原收藏",
                batchSize: pending.count,
                favConfirmed: 0,
                datesMatched: 0,
                pushQueueCount: 0,
                totalProcessed: 0,
                totalTarget: pending.count,
                message: "正在还原 \(pending.count) 项未恢复的原始收藏状态…"
            )
        )

        try await toggleWithRetry(uuids: pending, targetFav: origFav)
        let matched = try await waitCloudCache(
            uuids: pending,
            baseline: baseline,
            targetFav: origFav,
            stage: "还原确认",
            totalProcessed: 0,
            totalTarget: pending.count,
            timeoutSeconds: timeoutSeconds,
            onProgress: onProgress
        )
        try engine.archivePendingAsRestored()
        guard matched == pending.count else {
            throw PhotosSortError.restoreDateMismatch(matched: matched, expected: pending.count)
        }
    }

    public func runSync(
        limit: Int,
        batchSize: Int,
        restrictTo: Set<String>? = nil,
        timeoutSeconds: TimeInterval = 360,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws -> Int {
        pauseRequested = false
        try await recoverPendingIfNeeded(timeoutSeconds: timeoutSeconds, onProgress: onProgress)

        let baseline = try engine.loadBaseline()
        let todo = try engine.computeSyncEligibleUUIDs(restrictTo: restrictTo)
        guard !todo.isEmpty else { return 0 }

        var remainingQuota = limit == 0 ? todo.count : min(limit, todo.count)
        let totalTarget = remainingQuota
        var processed = 0

        for origFav in [0, 1] {
            var group = todo.filter { baseline[$0]?.favorite == origFav }
            while !group.isEmpty && remainingQuota > 0 {
                if pauseRequested {
                    throw PhotosSortError.cancelled
                }
                let n = min(remainingQuota, max(1, batchSize), group.count)
                let batch = Array(group.prefix(n))
                group.removeFirst(n)
                remainingQuota -= n

                try engine.savePendingUUIDs(batch)

                var batchError: Error?
                do {
                    onProgress(
                        SyncBatchUpdate(
                            stage: "触发上传",
                            batchSize: n,
                            favConfirmed: 0,
                            datesMatched: 0,
                            pushQueueCount: 0,
                            totalProcessed: processed,
                            totalTarget: totalTarget,
                            message: "批次 \(processed + 1)–\(processed + n) / \(totalTarget)：临时切换收藏状态…"
                        )
                    )
                    try await toggleWithRetry(uuids: batch, targetFav: 1 - origFav)
                    _ = try await waitCloudCache(
                        uuids: batch,
                        baseline: baseline,
                        targetFav: 1 - origFav,
                        stage: "等待上传确认",
                        totalProcessed: processed,
                        totalTarget: totalTarget,
                        timeoutSeconds: timeoutSeconds,
                        onProgress: onProgress
                    )
                } catch {
                    batchError = error
                }

                // Always restore original favorites before throwing or moving on
                try await recoverPendingIfNeeded(timeoutSeconds: timeoutSeconds, onProgress: onProgress)
                if let batchError {
                    throw batchError
                }

                processed += n
                onProgress(
                    SyncBatchUpdate(
                        stage: "批次完成",
                        batchSize: n,
                        favConfirmed: n,
                        datesMatched: n,
                        pushQueueCount: 0,
                        totalProcessed: processed,
                        totalTarget: totalTarget,
                        message: "已完成并还原 \(processed) / \(totalTarget) 项"
                    )
                )
            }
        }
        return processed
    }

    private func toggleWithRetry(uuids: [String], targetFav: Int) async throws {
        let targetBool = targetFav != 0
        for _ in 0..<3 {
            let pConn = try SQLiteConnection(path: engine.paths.photosSQLiteURL, readOnly: true)
            let local = try engine.loadActiveAssets(conn: pConn)
            pConn.close()

            let remaining = uuids.filter { local[$0]?.favorite != targetFav }
            if remaining.isEmpty { return }
            _ = try await photoKit.setFavorites(uuids: remaining, targetFavorite: targetBool)
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func waitCloudCache(
        uuids: [String],
        baseline: [String: AssetRow],
        targetFav: Int,
        stage: String,
        totalProcessed: Int,
        totalTarget: Int,
        timeoutSeconds: TimeInterval,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws -> Int {
        var targets: [String: Double] = [:]
        for u in uuids {
            if let guid = baseline[u]?.cloudGUID, let created = baseline[u]?.dateCreated {
                targets[guid] = created
            }
        }
        guard targets.count == uuids.count else {
            throw PhotosSortError.missingCloudGUID(uuids.count - targets.count)
        }

        let targetGUIDs = Set(targets.keys)
        let start = Date()

        while true {
            let cConn = try SQLiteConnection(path: engine.paths.cloudDBURL, readOnly: true)
            let cc = try engine.loadCloudCache(conn: cConn, filterGUIDs: targetGUIDs)
            let queues = try engine.readSyncQueues(conn: cConn)
            cConn.close()

            let gotFav = cc.values.filter { $0.favorite == targetFav }.count
            let gotDates = cc.filter { guid, entry in
                CoreDataTime.datesClose(entry.dateAdded, targets[guid], tolerance: 0.001)
            }.count

            onProgress(
                SyncBatchUpdate(
                    stage: stage,
                    batchSize: uuids.count,
                    favConfirmed: gotFav,
                    datesMatched: gotDates,
                    pushQueueCount: queues.pushRepository,
                    totalProcessed: totalProcessed,
                    totalTarget: totalTarget,
                    message: "\(stage)：已确认 \(gotFav)/\(uuids.count)，日期匹配 \(gotDates)/\(uuids.count)，推送队列 \(queues.pushRepository)"
                )
            )

            if gotFav == uuids.count {
                return gotDates
            }
            if Date().timeIntervalSince(start) > timeoutSeconds {
                throw PhotosSortError.syncTimeout(stage: stage, confirmed: gotFav, expected: uuids.count)
            }
            try await Task.sleep(for: .seconds(4))
        }
    }
}
