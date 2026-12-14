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
}

public struct AssetRow: Sendable, Codable, Identifiable, Hashable {
    public var id: String { uuid }
    public let uuid: String
    public let cloudGUID: String?
    public let favorite: Int
    public let dateCreated: Double
    public let dateAdded: Double?

    public init(
        uuid: String,
        cloudGUID: String?,
        favorite: Int,
        dateCreated: Double,
        dateAdded: Double?
    ) {
        self.uuid = uuid
        self.cloudGUID = cloudGUID
        self.favorite = favorite
        self.dateCreated = dateCreated
        self.dateAdded = dateAdded
    }

    public var isLocallyAligned: Bool {
        CoreDataTime.datesClose(dateAdded, dateCreated, tolerance: 1e-9)
    }

    public var dayDifference: Int {
        guard let dateAdded else { return 0 }
        return Int(abs(dateAdded - dateCreated) / 86_400)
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
        probeCandidates: [AssetRow]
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
        Local Aligned / Misaligned: \(localAlignedCount) / \(localMisalignedCount)
        CloudCache Total / Matched(<1ms) / Mismatched: \(cloudCacheTotal) / \(cloudCacheMatchedCount) / \(cloudCacheMismatchedCount)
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

    public init(
        stage: String,
        batchSize: Int,
        favConfirmed: Int,
        datesMatched: Int,
        pushQueueCount: Int,
        totalProcessed: Int,
        totalTarget: Int,
        message: String
    ) {
        self.stage = stage
        self.batchSize = batchSize
        self.favConfirmed = favConfirmed
        self.datesMatched = datesMatched
        self.pushQueueCount = pushQueueCount
        self.totalProcessed = totalProcessed
        self.totalTarget = totalTarget
        self.message = message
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
            return "没找到修改前的原始记录，请先从「拿 1 张照片试一下」开始。"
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
        }
    }
}
