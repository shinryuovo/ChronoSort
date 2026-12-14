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
    func filterEditableUUIDs(_ uuids: [String]) throws -> Set<String>
    func setFavorites(uuids: [String], targetFavorite: Bool, allowMissing: Bool) async throws -> Int
}

public extension PhotoKitControlling {
    func setFavorites(uuids: [String], targetFavorite: Bool) async throws -> Int {
        try await setFavorites(uuids: uuids, targetFavorite: targetFavorite, allowMissing: false)
    }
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

    public func filterEditableUUIDs(_ uuids: [String]) throws -> Set<String> {
        guard authorizationState() == .authorized else {
            throw PhotosSortError.photosAuthorizationDenied
        }
        guard !uuids.isEmpty else { return [] }
        let localIDs = uuids.map { "\($0)/L0/001" }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: PHFetchOptions())
        var editable: Set<String> = []
        editable.reserveCapacity(fetchResult.count)
        fetchResult.enumerateObjects { asset, _, _ in
            if !asset.isHidden && asset.canPerform(.properties) {
                if let uuid = asset.localIdentifier.split(separator: "/").first {
                    editable.insert(String(uuid))
                }
            }
        }
        return editable
    }

    public func setFavorites(uuids: [String], targetFavorite: Bool, allowMissing: Bool = false) async throws -> Int {
        guard authorizationState() == .authorized else {
            throw PhotosSortError.photosAuthorizationDenied
        }
        guard !uuids.isEmpty else { return 0 }
        let localIDs = uuids.map { "\($0)/L0/001" }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: PHFetchOptions())
        if !allowMissing && fetchResult.count != localIDs.count {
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
        guard let pending = try engine.loadPendingBatch(), !pending.uuids.isEmpty else { return }

        onProgress(
            SyncBatchUpdate(
                stage: "恢复原收藏",
                batchSize: pending.uuids.count,
                favConfirmed: 0,
                datesMatched: 0,
                pushQueueCount: 0,
                totalProcessed: 0,
                totalTarget: pending.uuids.count,
                message: "正在还原 \(pending.uuids.count) 项未恢复的原始收藏状态…",
                currentBatchUUIDs: pending.uuids
            )
        )

        // Allow missing items during recovery so 1 deleted/hidden photo never blocks restoring the rest of the batch.
        try await toggleWithRetry(uuids: pending.uuids, targetFav: pending.originalFavorite, allowMissing: true)

        let pConn = try SQLiteConnection(path: engine.paths.photosSQLiteURL, readOnly: true)
        let local = try engine.loadActiveAssets(conn: pConn)
        pConn.close()

        var presentTargets: [String: Double] = [:]
        var presentUUIDs: [String] = []
        for uuid in pending.uuids {
            if let row = local[uuid], let guid = row.cloudGUID {
                presentUUIDs.append(uuid)
                presentTargets[guid] = pending.targetAddedDates[uuid] ?? row.dateAdded ?? row.dateCreated
            }
        }

        if !presentUUIDs.isEmpty {
            let matched = try await waitCloudCache(
                targetByGUID: presentTargets,
                targetFav: pending.originalFavorite,
                stage: "还原确认",
                totalProcessed: 0,
                totalTarget: presentUUIDs.count,
                currentBatchUUIDs: presentUUIDs,
                timeoutSeconds: timeoutSeconds,
                onProgress: onProgress
            )
            try engine.archivePendingAsRestored()
            if matched != presentUUIDs.count {
                throw PhotosSortError.restoreDateMismatch(matched: matched, expected: presentUUIDs.count)
            }
        } else {
            try engine.archivePendingAsRestored()
        }
    }

    public func runSync(
        limit: Int,
        batchSize: Int,
        restrictTo: Set<String>? = nil,
        timeoutSeconds: TimeInterval = 360,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws -> Int {
        try await runSync(
            mode: .alignToCaptureDate,
            archiveID: nil,
            limit: limit,
            batchSize: batchSize,
            restrictTo: restrictTo,
            timeoutSeconds: timeoutSeconds,
            onProgress: onProgress
        )
    }

    public func runSync(
        mode: SyncTargetMode,
        archiveID: String? = nil,
        limit: Int,
        batchSize: Int,
        restrictTo: Set<String>? = nil,
        timeoutSeconds: TimeInterval = 360,
        misalignmentTolerance: TimeInterval = 1e-9,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws -> Int {
        pauseRequested = false
        try await recoverPendingIfNeeded(timeoutSeconds: timeoutSeconds, onProgress: onProgress)

        let rawTargets = try engine.computeSyncTargets(
            mode: mode,
            archiveID: archiveID,
            restrictTo: restrictTo,
            misalignmentTolerance: misalignmentTolerance
        )
        guard !rawTargets.isEmpty else { return 0 }

        // Pre-filter editable assets via PhotoKit so read-only / shared-library items cannot stall a batch.
        let editableUUIDs = try photoKit.filterEditableUUIDs(rawTargets.map(\.uuid))
        let todo = rawTargets.filter { editableUUIDs.contains($0.uuid) }
        guard !todo.isEmpty else { return 0 }

        var remainingQuota = limit == 0 ? todo.count : min(limit, todo.count)
        let totalTarget = remainingQuota
        var processed = 0
        let actionLabel = (mode == .restoreFromArchive) ? "恢复同步" : "触发上传"

        for origFav in [0, 1] {
            var group = todo.filter { $0.currentFavorite == origFav }
            while !group.isEmpty && remainingQuota > 0 {
                if pauseRequested {
                    throw PhotosSortError.cancelled
                }
                let n = min(remainingQuota, max(1, batchSize), group.count)
                let batch = Array(group.prefix(n))
                group.removeFirst(n)
                remainingQuota -= n

                let batchUUIDs = batch.map(\.uuid)
                let targetDatesByUUID = Dictionary(uniqueKeysWithValues: batch.map { ($0.uuid, $0.targetDateAdded) })
                let targetDatesByGUID = Dictionary(uniqueKeysWithValues: batch.map { ($0.cloudGUID, $0.targetDateAdded) })

                try engine.savePendingBatch(
                    PendingBatchState(
                        uuids: batchUUIDs,
                        originalFavorite: origFav,
                        targetAddedDates: targetDatesByUUID,
                        mode: mode
                    )
                )

                var batchError: Error?
                do {
                    onProgress(
                        SyncBatchUpdate(
                            stage: actionLabel,
                            batchSize: n,
                            favConfirmed: 0,
                            datesMatched: 0,
                            pushQueueCount: 0,
                            totalProcessed: processed,
                            totalTarget: totalTarget,
                            message: "批次 \(processed + 1)–\(processed + n) / \(totalTarget)：临时切换收藏状态…",
                            currentBatchUUIDs: batchUUIDs
                        )
                    )
                    try await toggleWithRetry(uuids: batchUUIDs, targetFav: 1 - origFav, allowMissing: false)
                    _ = try await waitCloudCache(
                        targetByGUID: targetDatesByGUID,
                        targetFav: 1 - origFav,
                        stage: "等待上传确认",
                        totalProcessed: processed,
                        totalTarget: totalTarget,
                        currentBatchUUIDs: batchUUIDs,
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
                        message: "已完成并还原 \(processed) / \(totalTarget) 项",
                        currentBatchUUIDs: batchUUIDs
                    )
                )
            }
        }
        return processed
    }

    private func toggleWithRetry(uuids: [String], targetFav: Int, allowMissing: Bool) async throws {
        let targetBool = targetFav != 0
        for _ in 0..<3 {
            let pConn = try SQLiteConnection(path: engine.paths.photosSQLiteURL, readOnly: true)
            let local = try engine.loadActiveAssets(conn: pConn)
            pConn.close()

            let remaining: [String]
            if allowMissing {
                remaining = uuids.filter { uuid in
                    guard let row = local[uuid] else { return false }
                    return row.favorite != targetFav
                }
            } else {
                remaining = uuids.filter { local[$0]?.favorite != targetFav }
            }
            if remaining.isEmpty { return }
            _ = try await photoKit.setFavorites(uuids: remaining, targetFavorite: targetBool, allowMissing: allowMissing)
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func waitCloudCache(
        targetByGUID: [String: Double],
        targetFav: Int,
        stage: String,
        totalProcessed: Int,
        totalTarget: Int,
        currentBatchUUIDs: [String] = [],
        timeoutSeconds: TimeInterval,
        onProgress: @Sendable (SyncBatchUpdate) -> Void
    ) async throws -> Int {
        let targetGUIDs = Set(targetByGUID.keys)
        let expectedCount = targetGUIDs.count
        let start = Date()

        while true {
            let cConn = try SQLiteConnection(path: engine.paths.cloudDBURL, readOnly: true)
            let cc = try engine.loadCloudCache(conn: cConn, filterGUIDs: targetGUIDs)
            let queues = try engine.readSyncQueues(conn: cConn)
            cConn.close()

            let gotFav = cc.values.filter { $0.favorite == targetFav }.count
            let gotDates = cc.filter { guid, entry in
                CoreDataTime.datesClose(entry.dateAdded, targetByGUID[guid], tolerance: 0.001)
            }.count

            onProgress(
                SyncBatchUpdate(
                    stage: stage,
                    batchSize: expectedCount,
                    favConfirmed: gotFav,
                    datesMatched: gotDates,
                    pushQueueCount: queues.pushRepository,
                    totalProcessed: totalProcessed,
                    totalTarget: totalTarget,
                    message: "\(stage)：已确认 \(gotFav)/\(expectedCount)，日期匹配 \(gotDates)/\(expectedCount)，推送队列 \(queues.pushRepository)",
                    currentBatchUUIDs: currentBatchUUIDs
                )
            )

            if gotFav == expectedCount {
                return gotDates
            }
            if Date().timeIntervalSince(start) > timeoutSeconds {
                throw PhotosSortError.syncTimeout(stage: stage, confirmed: gotFav, expected: expectedCount)
            }
            try await Task.sleep(for: .seconds(4))
        }
    }
}
