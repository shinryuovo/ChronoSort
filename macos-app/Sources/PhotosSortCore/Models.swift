import Foundation

public enum CoreDataTime {
    /// Core Data reference date (2001-01-01T00:00:00Z) offset from Unix epoch.
    public static let unixOffset: TimeInterval = 978_307_200

    public static func date(fromCoreData seconds: Double) -> Date {
        Date(timeIntervalSinceReferenceDate: seconds)
    }

    public static func formatLocal(_ seconds: Double?) -> String {
        guard let seconds else { return "—" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = .current
        return df.string(from: date(fromCoreData: seconds))
    }

    public static func localDayString(_ seconds: Double) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = .current
        return df.string(from: date(fromCoreData: seconds))
    }

    public static func datesClose(_ a: Double?, _ b: Double?, tolerance: Double = 0.001) -> Bool {
        guard let a, let b else { return false }
        return abs(a - b) < tolerance
    }

    public static func formatThreshold(_ seconds: Double) -> String {
        let absSec = abs(seconds)
        if absSec < 0.001 {
            return "严格模式"
        }
        if absSec < 1 {
            let ms = absSec * 1000
            if abs(ms.rounded() - ms) < 1e-6 {
                return "\(Int(ms.rounded())) 毫秒"
            }
            return String(format: "%.1f 毫秒", ms)
        }
        if absSec < 60 {
            if abs(absSec.rounded() - absSec) < 1e-6 {
                return "\(Int(absSec.rounded())) 秒"
            }
            return String(format: "%.1f 秒", absSec)
        }
        if absSec < 3600 {
            let mins = absSec / 60
            if abs(mins.rounded() - mins) < 1e-6 {
                return "\(Int(mins.rounded())) 分钟"
            }
            return String(format: "%.1f 分钟", mins)
        }
        if absSec < 86_400 {
            let hours = absSec / 3600
            if abs(hours.rounded() - hours) < 1e-6 {
                return "\(Int(hours.rounded())) 小时"
            }
            return String(format: "%.1f 小时", hours)
        }
        let days = absSec / 86_400
        if abs(days.rounded() - days) < 1e-6 {
            return "\(Int(days.rounded())) 天"
        }
        return String(format: "%.1f 天", days)
    }

    public static func formatDuration(_ seconds: Double?) -> String {
        guard let seconds else { return "缺少添加时间" }
        let absSec = abs(seconds)
        if absSec < 0.001 {
            return "不足 1 毫秒"
        }
        if absSec < 1 {
            return "约 \(Int(round(absSec * 1000))) 毫秒"
        }
        if absSec < 60 {
            return "约 \(Int(round(absSec))) 秒"
        }
        if absSec < 3600 {
            let mins = Int(absSec) / 60
            let secs = Int(absSec) % 60
            if mins < 10 && secs > 0 {
                return "约 \(mins) 分 \(secs) 秒"
            }
            return "约 \(mins) 分钟"
        }
        if absSec < 86_400 {
            let hours = Int(absSec) / 3600
            let mins = (Int(absSec) % 3600) / 60
            if mins > 0 {
                return "约 \(hours) 小时 \(mins) 分钟"
            }
            return "约 \(hours) 小时"
        }
        let days = Int(absSec / 86_400)
        return "约 \(days) 天"
    }
}

public struct AssetRow: Sendable, Codable, Identifiable, Hashable {
    public var id: String { uuid }
    public let uuid: String
    public let cloudGUID: String?
    public let favorite: Int
    public let dateCreated: Double
    public let dateAdded: Double?
    public let filename: String?

    public init(
        uuid: String,
        cloudGUID: String?,
        favorite: Int,
        dateCreated: Double,
        dateAdded: Double?,
        filename: String? = nil
    ) {
        self.uuid = uuid
        self.cloudGUID = cloudGUID
        self.favorite = favorite
        self.dateCreated = dateCreated
        self.dateAdded = dateAdded
        self.filename = filename
    }

    public var isLocallyAligned: Bool {
        isLocallyAligned(tolerance: 1e-9)
    }

    public func isLocallyAligned(tolerance: TimeInterval) -> Bool {
        CoreDataTime.datesClose(dateAdded, dateCreated, tolerance: max(1e-9, tolerance))
    }

    public var timeDifferenceSeconds: Double? {
        guard let dateAdded else { return nil }
        return abs(dateAdded - dateCreated)
    }

    public var dayDifference: Int {
        guard let dateAdded else { return 0 }
        return Int(abs(dateAdded - dateCreated) / 86_400)
    }

    public var formattedTimeDifference: String {
        CoreDataTime.formatDuration(timeDifferenceSeconds)
    }
}

public struct AssetIssueItem: Sendable, Identifiable, Hashable {
    public var id: String { asset.uuid }
    public let asset: AssetRow
    public let localMisaligned: Bool
    public let cloudMismatched: Bool
    public let cloudDateAdded: Double?

    public init(
        asset: AssetRow,
        localMisaligned: Bool,
        cloudMismatched: Bool,
        cloudDateAdded: Double?
    ) {
        self.asset = asset
        self.localMisaligned = localMisaligned
        self.cloudMismatched = cloudMismatched
        self.cloudDateAdded = cloudDateAdded
    }

    public var cloudTimeDifferenceSeconds: Double? {
        guard let cloudDateAdded else { return nil }
        return abs(cloudDateAdded - asset.dateCreated)
    }

    public var formattedCloudTimeDifference: String {
        CoreDataTime.formatDuration(cloudTimeDifferenceSeconds)
    }

    public var primaryGapSeconds: Double {
        if localMisaligned {
            return asset.timeDifferenceSeconds ?? Double.greatestFiniteMagnitude
        }
        return cloudTimeDifferenceSeconds ?? 0
    }
}

public struct CloudCacheEntry: Sendable, Hashable {
    public let identifier: String
    public let favorite: Int
    public let dateAdded: Double?
    public let assetDate: Double?

    public init(identifier: String, favorite: Int, dateAdded: Double?, assetDate: Double?) {
        self.identifier = identifier
        self.favorite = favorite
        self.dateAdded = dateAdded
        self.assetDate = assetDate
    }
}

public struct SyncQueues: Sendable, Hashable {
    public let pushRepository: Int
    public let pullQueue: Int
    public let recordComputeStatePushQueue: Int
    public let quarantinedRecords: Int

    public init(
        pushRepository: Int = 0,
        pullQueue: Int = 0,
        recordComputeStatePushQueue: Int = 0,
        quarantinedRecords: Int = 0
    ) {
        self.pushRepository = pushRepository
        self.pullQueue = pullQueue
        self.recordComputeStatePushQueue = recordComputeStatePushQueue
        self.quarantinedRecords = quarantinedRecords
    }

    public var total: Int {
        pushRepository + pullQueue + recordComputeStatePushQueue + quarantinedRecords
    }
}

public struct ImportCluster: Sendable, Identifiable, Hashable {
    public var id: String { importDay }
    public let importDay: String
    public let misplacedCount: Int
    public let earliestCaptureDay: String
    public let sampleUUID: String

    public init(
        importDay: String,
        misplacedCount: Int,
        earliestCaptureDay: String,
        sampleUUID: String
    ) {
        self.importDay = importDay
        self.misplacedCount = misplacedCount
        self.earliestCaptureDay = earliestCaptureDay
        self.sampleUUID = sampleUUID
    }
}

public struct BaselineSummary: Sendable, Hashable {
    public let totalRecorded: Int
    public let captureChangedCount: Int
    public let localFavoriteDiffCount: Int
    public let cacheFavoriteMatchedCount: Int

    public init(
        totalRecorded: Int,
        captureChangedCount: Int,
        localFavoriteDiffCount: Int,
        cacheFavoriteMatchedCount: Int
    ) {
        self.totalRecorded = totalRecorded
        self.captureChangedCount = captureChangedCount
        self.localFavoriteDiffCount = localFavoriteDiffCount
        self.cacheFavoriteMatchedCount = cacheFavoriteMatchedCount
    }
}

// MARK: - Built-in Archive & Rollback Models

public enum ArchiveTrigger: String, Sendable, Codable, Hashable {
    case manual
    case autoBeforeSingleAlign
    case autoBeforeFullAlign
    case autoBeforeRestore
    case imported
    case migratedBaseline

    public var displayName: String {
        switch self {
        case .manual: return "手动存档"
        case .autoBeforeSingleAlign: return "试修前自动存档"
        case .autoBeforeFullAlign: return "批量修改前自动存档"
        case .autoBeforeRestore: return "恢复前防反悔存档"
        case .imported: return "导入的存档"
        case .migratedBaseline: return "历史原始记录"
        }
    }

    public var isAutomaticSafetyPoint: Bool {
        switch self {
        case .autoBeforeSingleAlign, .autoBeforeFullAlign, .migratedBaseline:
            return true
        case .manual, .autoBeforeRestore, .imported:
            return false
        }
    }
}

public struct LibraryArchiveSummary: Sendable, Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let note: String
    public let createdAt: Date
    public let trigger: ArchiveTrigger
    public let libraryPath: String
    public let assetCount: Int
    public let misalignedCount: Int
    public let fileSizeBytes: Int64
    public let isEncrypted: Bool

    public init(
        id: String,
        name: String,
        note: String,
        createdAt: Date,
        trigger: ArchiveTrigger,
        libraryPath: String,
        assetCount: Int,
        misalignedCount: Int,
        fileSizeBytes: Int64,
        isEncrypted: Bool = true
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.trigger = trigger
        self.libraryPath = libraryPath
        self.assetCount = assetCount
        self.misalignedCount = misalignedCount
        self.fileSizeBytes = fileSizeBytes
        self.isEncrypted = isEncrypted
    }
}

public struct LibraryArchive: Sendable, Codable, Identifiable {
    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let note: String
    public let createdAt: Date
    public let trigger: ArchiveTrigger
    public let libraryPath: String
    public let assetCount: Int
    public let misalignedCount: Int
    public let assets: [String: AssetRow]

    public init(
        schemaVersion: Int = 1,
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        createdAt: Date = Date(),
        trigger: ArchiveTrigger,
        libraryPath: String,
        assets: [String: AssetRow]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.trigger = trigger
        self.libraryPath = libraryPath
        self.assetCount = assets.count
        self.misalignedCount = assets.values.filter { !$0.isLocallyAligned }.count
        self.assets = assets
    }

    public func renamed(to newName: String) -> LibraryArchive {
        LibraryArchive(
            schemaVersion: schemaVersion,
            id: id,
            name: newName,
            note: note,
            createdAt: createdAt,
            trigger: trigger,
            libraryPath: libraryPath,
            assets: assets
        )
    }

    public func makeSummary(fileSizeBytes: Int64, isEncrypted: Bool = true) -> LibraryArchiveSummary {
        LibraryArchiveSummary(
            id: id,
            name: name,
            note: note,
            createdAt: createdAt,
            trigger: trigger,
            libraryPath: libraryPath,
            assetCount: assetCount,
            misalignedCount: misalignedCount,
            fileSizeBytes: fileSizeBytes,
            isEncrypted: isEncrypted
        )
    }
}

public enum ArchiveImportRequirement: Sendable, Equatable {
    case passphraseRequired
    case localDeviceEncrypted
    case legacyPlaintextJSON
}

public struct ArchiveDiffSummary: Sendable, Hashable {
    public let archiveID: String
    public let totalInArchive: Int
    public let matchedInCurrent: Int
    public let dateAddedWillChangeCount: Int
    public let alreadyIdenticalCount: Int
    public let missingInCurrentCount: Int
    public let newInCurrentCount: Int
    public let cloudNeedsSyncCount: Int
    public let localAlignedToArchiveCloudPendingCount: Int
    public let nullDateAddedCount: Int

    public init(
        archiveID: String,
        totalInArchive: Int,
        matchedInCurrent: Int,
        dateAddedWillChangeCount: Int,
        alreadyIdenticalCount: Int,
        missingInCurrentCount: Int,
        newInCurrentCount: Int,
        cloudNeedsSyncCount: Int,
        localAlignedToArchiveCloudPendingCount: Int,
        nullDateAddedCount: Int
    ) {
        self.archiveID = archiveID
        self.totalInArchive = totalInArchive
        self.matchedInCurrent = matchedInCurrent
        self.dateAddedWillChangeCount = dateAddedWillChangeCount
        self.alreadyIdenticalCount = alreadyIdenticalCount
        self.missingInCurrentCount = missingInCurrentCount
        self.newInCurrentCount = newInCurrentCount
        self.cloudNeedsSyncCount = cloudNeedsSyncCount
        self.localAlignedToArchiveCloudPendingCount = localAlignedToArchiveCloudPendingCount
        self.nullDateAddedCount = nullDateAddedCount
    }
}

public struct RestoreLocalResult: Sendable, Hashable {
    public let updatedCount: Int
    public let unchangedCount: Int
    public let skippedMissingCount: Int
    public let safetyArchive: LibraryArchiveSummary?

    public init(
        updatedCount: Int,
        unchangedCount: Int,
        skippedMissingCount: Int,
        safetyArchive: LibraryArchiveSummary?
    ) {
        self.updatedCount = updatedCount
        self.unchangedCount = unchangedCount
        self.skippedMissingCount = skippedMissingCount
        self.safetyArchive = safetyArchive
    }
}

public enum SyncTargetMode: String, Sendable, Codable, Hashable {
    case alignToCaptureDate
    case restoreFromArchive
}

public struct SyncTargetItem: Sendable, Hashable {
    public let uuid: String
    public let cloudGUID: String
    public let currentFavorite: Int
    public let targetDateAdded: Double

    public init(uuid: String, cloudGUID: String, currentFavorite: Int, targetDateAdded: Double) {
        self.uuid = uuid
        self.cloudGUID = cloudGUID
        self.currentFavorite = currentFavorite
        self.targetDateAdded = targetDateAdded
    }
}

public struct PendingBatchState: Sendable, Codable, Hashable {
    public let uuids: [String]
    public let originalFavorite: Int
    public let targetAddedDates: [String: Double]
    public let mode: SyncTargetMode
    public let createdAt: Date

    public init(
        uuids: [String],
        originalFavorite: Int,
        targetAddedDates: [String: Double],
        mode: SyncTargetMode,
        createdAt: Date = Date()
    ) {
        self.uuids = uuids
        self.originalFavorite = originalFavorite
        self.targetAddedDates = targetAddedDates
        self.mode = mode
        self.createdAt = createdAt
    }
}

public struct InspectionReport: Sendable {
    public let inspectedAt: Date
    public let totalActiveAssets: Int
    public let localAlignedCount: Int
    public let localMisalignedCount: Int
    public let cloudCacheTotal: Int
    public let cloudCacheMatchedCount: Int
    public let cloudCacheMismatchedCount: Int
    public let queues: SyncQueues
    public let lastSyncLocalString: String?
    public let quickCheckResult: String
    public let schemaCompatible: Bool
    public let baselineSummary: BaselineSummary?
    public let pendingRecoveryCount: Int
    public let topClusters: [ImportCluster]
    public let probeCandidates: [AssetRow]
    public let issueItems: [AssetIssueItem]
    public let appliedToleranceSeconds: Double
    public let ignoredSmallDiffCount: Int

    public init(
        inspectedAt: Date,
        totalActiveAssets: Int,
        localAlignedCount: Int,
        localMisalignedCount: Int,
        cloudCacheTotal: Int,
        cloudCacheMatchedCount: Int,
        cloudCacheMismatchedCount: Int,
        queues: SyncQueues,
        lastSyncLocalString: String?,
        quickCheckResult: String,
        schemaCompatible: Bool,
        baselineSummary: BaselineSummary?,
        pendingRecoveryCount: Int,
        topClusters: [ImportCluster],
        probeCandidates: [AssetRow],
        issueItems: [AssetIssueItem] = [],
        appliedToleranceSeconds: Double = 1e-9,
        ignoredSmallDiffCount: Int = 0
    ) {
        self.inspectedAt = inspectedAt
        self.totalActiveAssets = totalActiveAssets
        self.localAlignedCount = localAlignedCount
        self.localMisalignedCount = localMisalignedCount
        self.cloudCacheTotal = cloudCacheTotal
        self.cloudCacheMatchedCount = cloudCacheMatchedCount
        self.cloudCacheMismatchedCount = cloudCacheMismatchedCount
        self.queues = queues
        self.lastSyncLocalString = lastSyncLocalString
        self.quickCheckResult = quickCheckResult
        self.schemaCompatible = schemaCompatible
        self.baselineSummary = baselineSummary
        self.pendingRecoveryCount = pendingRecoveryCount
        self.topClusters = topClusters
        self.probeCandidates = probeCandidates
        self.issueItems = issueItems
        self.appliedToleranceSeconds = appliedToleranceSeconds
        self.ignoredSmallDiffCount = ignoredSmallDiffCount
    }

    /// Generates a fully redacted diagnostic summary safe for public GitHub issues.
    public func redactedDiagnosticText(macOSVersion: String, appVersion: String) -> String {
        let df = ISO8601DateFormatter()
        return """
        PhotosSortFix Redacted Diagnostic Report
        Generated: \(df.string(from: inspectedAt))
        App Version: \(appVersion)
        macOS: \(macOSVersion)
        Schema Compatible: \(schemaCompatible)
        Photos.sqlite quick_check: \(quickCheckResult)
        Active Assets: \(totalActiveAssets)
        Applied Tolerance (s): \(appliedToleranceSeconds) (ignoredSmallDiff=\(ignoredSmallDiffCount))
        Local Aligned / Misaligned: \(localAlignedCount) / \(localMisalignedCount)
        CloudCache Total / Matched / Mismatched: \(cloudCacheTotal) / \(cloudCacheMatchedCount) / \(cloudCacheMismatchedCount)
        Queues: push=\(queues.pushRepository), pull=\(queues.pullQueue), compute=\(queues.recordComputeStatePushQueue), quarantined=\(queues.quarantinedRecords)
        Pending Recovery Count: \(pendingRecoveryCount)
        Baseline Summary: \(baselineSummary.map { "total=\($0.totalRecorded), captureChanged=\($0.captureChangedCount), favDiff=\($0.localFavoriteDiffCount), cacheFavMatched=\($0.cacheFavoriteMatchedCount)" } ?? "none")
        """
    }
}

public struct SyncBatchUpdate: Sendable {
    public let stage: String
    public let batchSize: Int
    public let favConfirmed: Int
    public let datesMatched: Int
    public let pushQueueCount: Int
    public let totalProcessed: Int
    public let totalTarget: Int
    public let message: String
    public let currentBatchUUIDs: [String]

    public init(
        stage: String,
        batchSize: Int,
        favConfirmed: Int,
        datesMatched: Int,
        pushQueueCount: Int,
        totalProcessed: Int,
        totalTarget: Int,
        message: String,
        currentBatchUUIDs: [String] = []
    ) {
        self.stage = stage
        self.batchSize = batchSize
        self.favConfirmed = favConfirmed
        self.datesMatched = datesMatched
        self.pushQueueCount = pushQueueCount
        self.totalProcessed = totalProcessed
        self.totalTarget = totalTarget
        self.message = message
        self.currentBatchUUIDs = currentBatchUUIDs
    }
}

public enum PhotosSortError: LocalizedError, Sendable {
    case databaseNotFound(String)
    case sqliteOpenFailed(String)
    case sqliteQueryFailed(String)
    case schemaIncompatible(String)
    case integrityCheckFailed(String)
    case photosAppRunning
    case photosAuthorizationDenied
    case missingBaseline
    case assetNotFound(String)
    case missingCloudGUID(Int)
    case mixedPendingFavorites
    case syncTimeout(stage: String, confirmed: Int, expected: Int)
    case restoreDateMismatch(matched: Int, expected: Int)
    case cancelled
    case syncQueuesNotEmpty(Int)
    case libraryPathMismatch(selected: String, system: String)
    case archiveNotFound(String)
    case archiveCorrupted(String)
    case noRestorableAssets
    case invalidArchiveName
    case archivePassphraseRequired
    case archivePassphraseTooShort(Int)
    case archiveDecryptionFailed
    case archiveBoundToAnotherDevice

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound(let name):
            return "找不到相册数据文件（\(name)），请检查图库路径，或先开启「完全磁盘访问权限」。"
        case .sqliteOpenFailed:
            return "暂时读不到系统图库文件，请到「系统设置 → 隐私与安全性 → 完全磁盘访问权限」里勾选「归序」。"
        case .sqliteQueryFailed(let detail):
            return "读取图库数据时出错：\(detail)"
        case .schemaIncompatible:
            return "当前 macOS 版本的相册结构有变化，为了安全起见，应用已自动切到只看不改的模式。"
        case .integrityCheckFailed(let result):
            return "相册数据库自检没通过（\(result)），已停止写入，避免破坏图库。"
        case .photosAppRunning:
            return "「照片」App 现在还开着，请先彻底退出（按 Cmd+Q），再点修改。"
        case .photosAuthorizationDenied:
            return "还没有拿到「照片」访问权限，请到「系统设置 → 隐私与安全性 → 照片」里把「归序」设为完全访问。"
        case .missingBaseline:
            return "没找到修改前的原始记录，请先从「拿 1 张照片试一下」开始，或先在「存档与恢复」里建一份存档。"
        case .assetNotFound:
            return "在图库里找不到这张照片，可能已被隐藏或删除，请先点右上角刷新一下。"
        case .missingCloudGUID(let count):
            return "有 \(count) 张照片还没传上 iCloud，暂时不能触发云端同步。"
        case .mixedPendingFavorites:
            return "上次中断的那批照片里收藏状态不一致，已先暂停，避免把你原本的收藏弄乱。"
        case let .syncTimeout(stage, confirmed, expected):
            return "等 iCloud 回传确认超时了（\(stage)，已完成 \(confirmed)/\(expected)）。请确认网络正常、「照片」App 开着，再重试一次。"
        case let .restoreDateMismatch(matched, expected):
            return "红心收藏已还原，但还有 \(expected - matched) 张的时间没在本地同步记录里对上，请先刷新看看。"
        case .cancelled:
            return "已经把这一批的收藏红心全部还原，安全停下来了。"
        case .syncQueuesNotEmpty(let count):
            return "当前 iCloud 同步队列里还有 \(count) 项正在处理。请先打开「照片」App 等队列全部归零，再退出「照片」App 执行本地修改，避免云端冲突。"
        case let .libraryPathMismatch(selected, system):
            return "当前选择的图库（\(selected)）不是 macOS 的「系统照片图库」（\(system)）。系统同步接口只支持系统照片图库，为防跨库误操作已暂停，请先到「设置」切换一致。"
        case .archiveNotFound(let id):
            return "找不到对应的存档文件（\(id)），可能已被手动移走或删除。"
        case .archiveCorrupted(let detail):
            return "存档文件格式损坏或无法读取：\(detail)"
        case .noRestorableAssets:
            return "当前图库与这份存档的本地添加日期已经完全一致，没有需要恢复的照片。"
        case .invalidArchiveName:
            return "存档名称仅支持英文、数字、空格及 - _ . 符号，不能包含中文。"
        case .archivePassphraseRequired:
            return "这份存档已启用加密保护，请输入导出时设置的加密口令后再导入。"
        case .archivePassphraseTooShort(let minLen):
            return "为保护你的相册隐私，导出加密口令至少需要 \(minLen) 位字符。"
        case .archiveDecryptionFailed:
            return "解密失败：口令不正确或存档文件已被篡改损坏。"
        case .archiveBoundToAnotherDevice:
            return "这份存档已与另一台 Mac 设备加密绑定，无法在当前设备读取。如需跨设备迁移，请在原设备上通过「导出加密备份」设置口令后再导入。"
        }
    }
}
