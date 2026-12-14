import Foundation

public struct LibraryPaths: Sendable {
    public let libraryURL: URL
    public let stateDirectoryURL: URL

    public init(libraryURL: URL, stateDirectoryURL: URL) {
        self.libraryURL = libraryURL
        self.stateDirectoryURL = stateDirectoryURL
    }

    public static var defaultLibraryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("Photos Library.photoslibrary", isDirectory: true)
    }

    public static var defaultStateDirectoryURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("PhotosSortFix", isDirectory: true)
    }

    public var photosSQLiteURL: URL {
        libraryURL
            .appendingPathComponent("database", isDirectory: true)
            .appendingPathComponent("Photos.sqlite")
    }

    public var cloudSyncDirURL: URL {
        libraryURL
            .appendingPathComponent("resources", isDirectory: true)
            .appendingPathComponent("cpl", isDirectory: true)
            .appendingPathComponent("cloudsync.noindex", isDirectory: true)
    }

    public var cloudDBURL: URL {
        cloudSyncDirURL
            .appendingPathComponent("storage", isDirectory: true)
            .appendingPathComponent("store.cloudphotodb")
    }

    public var syncStatusPlistURL: URL {
        cloudSyncDirURL.appendingPathComponent("syncstatus.plist")
    }

    public var baselineURL: URL {
        stateDirectoryURL.appendingPathComponent("baseline.json")
    }

    public var pendingURL: URL {
        stateDirectoryURL.appendingPathComponent("pending.json")
    }

    public var lastRestoredURL: URL {
        stateDirectoryURL.appendingPathComponent("last-restored.json")
    }
}

public struct PhotosAuditEngine: Sendable {
    public let paths: LibraryPaths

    private static let requiredAssetColumns: Set<String> = [
        "ZUUID", "ZCLOUDASSETGUID", "ZFAVORITE", "ZDATECREATED", "ZADDEDDATE", "ZHIDDEN", "ZTRASHEDSTATE"
    ]

    private static let activeAssetsSQL = """
    SELECT ZUUID, ZCLOUDASSETGUID, ZFAVORITE, ZDATECREATED, ZADDEDDATE
    FROM ZASSET
    WHERE ZHIDDEN = 0
      AND ZTRASHEDSTATE = 0
      AND ZDATECREATED IS NOT NULL
    """

    public init(paths: LibraryPaths) {
        self.paths = paths
    }

    // MARK: - Schema & Read-Only Queries

    public func checkSchemaCompatibility(conn: SQLiteConnection) throws -> Bool {
        let cols = try conn.tableColumns("ZASSET")
        return Self.requiredAssetColumns.isSubset(of: cols)
    }

    public func loadActiveAssets(conn: SQLiteConnection) throws -> [String: AssetRow] {
        let list = try conn.query(Self.activeAssetsSQL) { stmt in
            AssetRow(
                uuid: SQLiteConnection.columnText(stmt, 0) ?? "",
                cloudGUID: SQLiteConnection.columnText(stmt, 1),
                favorite: SQLiteConnection.columnInt(stmt, 2) != 0 ? 1 : 0,
                dateCreated: SQLiteConnection.columnDouble(stmt, 3) ?? 0,
                dateAdded: SQLiteConnection.columnDouble(stmt, 4)
            )
        }
        var dict: [String: AssetRow] = [:]
        dict.reserveCapacity(list.count)
        for row in list where !row.uuid.isEmpty {
            dict[row.uuid] = row
        }
        return dict
    }

    /// Strictly read-only read of `store.cloudphotodb`.
    public func loadCloudCache(filterGUIDs: Set<String>? = nil) throws -> [String: CloudCacheEntry] {
        let conn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: true)
        defer { conn.close() }
        return try loadCloudCache(conn: conn, filterGUIDs: filterGUIDs)
    }

    public func loadCloudCache(
        conn: SQLiteConnection,
        filterGUIDs: Set<String>? = nil
    ) throws -> [String: CloudCacheEntry] {
        let sql = """
        SELECT identifier, serializedRecord
        FROM cloudCache
        WHERE class = 'CPLAssetChange' AND confirmed = 1
        """
        var result: [String: CloudCacheEntry] = [:]
        let rows = try conn.query(sql) { stmt -> (String, Data?) in
            (
                SQLiteConnection.columnText(stmt, 0) ?? "",
                SQLiteConnection.columnBlob(stmt, 1)
            )
        }
        for (identifier, blob) in rows {
            if let filterGUIDs, !filterGUIDs.contains(identifier) {
                continue
            }
            guard let blob,
                  let plist = try? PropertyListSerialization.propertyList(
                    from: blob,
                    options: [],
                    format: nil
                  ) as? [String: Any],
                  let payload = plist["p"] as? [String: Any] else {
                continue
            }
            let favBool = (payload["fav"] as? Bool) ?? ((payload["fav"] as? Int ?? 0) != 0)
            let addVal = (payload["add"] as? NSNumber)?.doubleValue
            let asdtVal = (payload["asdt"] as? NSNumber)?.doubleValue
            result[identifier] = CloudCacheEntry(
                identifier: identifier,
                favorite: favBool ? 1 : 0,
                dateAdded: addVal,
                assetDate: asdtVal
            )
        }
        return result
    }

    public func readSyncQueues(conn: SQLiteConnection) throws -> SyncQueues {
        func count(_ table: String) throws -> Int {
            let vals = try conn.query("SELECT COUNT(*) FROM \(table)") { stmt in
                SQLiteConnection.columnInt(stmt, 0)
            }
            return vals.first ?? 0
        }
        return SyncQueues(
            pushRepository: try count("pushRepository"),
            pullQueue: try count("pullQueue"),
            recordComputeStatePushQueue: try count("recordComputeStatePushQueue"),
            quarantinedRecords: try count("quarantinedRecords")
        )
    }

    public func readLastSyncLocalString() -> String? {
        guard let data = try? Data(contentsOf: paths.syncStatusPlistURL),
              let dict = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
              ) as? [String: Any],
              let date = dict["lastSyncDate"] as? Date else {
            return nil
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = .current
        return df.string(from: date)
    }

    // MARK: - Full Read-Only Inspection

    public func inspect() throws -> InspectionReport {
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        defer { pConn.close() }

        let compatible = try checkSchemaCompatibility(conn: pConn)
        let qc = try pConn.quickCheck()
        guard compatible else {
            throw PhotosSortError.schemaIncompatible("ZASSET 缺少预期字段")
        }

        let local = try loadActiveAssets(conn: pConn)
        let guids = Set(local.values.compactMap(\.cloudGUID))

        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: true)
        defer { cConn.close() }
        let cache = try loadCloudCache(conn: cConn, filterGUIDs: guids)
        let queues = try readSyncQueues(conn: cConn)
        let lastSync = readLastSyncLocalString()

        var localAligned = 0
        var cacheMatched = 0
        var cacheMismatched = 0
        var clusterBuckets: [String: [AssetRow]] = [:]

        for row in local.values {
            if row.isLocallyAligned {
                localAligned += 1
            } else if let added = row.dateAdded, abs(added - row.dateCreated) > 86_400 {
                let day = CoreDataTime.localDayString(added)
                clusterBuckets[day, default: []].append(row)
            }

            if let guid = row.cloudGUID, let entry = cache[guid] {
                if CoreDataTime.datesClose(entry.dateAdded, row.dateCreated, tolerance: 0.001) {
                    cacheMatched += 1
                } else {
                    cacheMismatched += 1
                }
            }
        }

        let topClusters: [ImportCluster] = clusterBuckets.compactMap { day, items in
            guard let oldest = items.min(by: { $0.dateCreated < $1.dateCreated }) else { return nil }
            return ImportCluster(
                importDay: day,
                misplacedCount: items.count,
                earliestCaptureDay: CoreDataTime.localDayString(oldest.dateCreated),
                sampleUUID: oldest.uuid
            )
        }
        .sorted { $0.misplacedCount > $1.misplacedCount }
        .prefix(8)
        .map { $0 }

        // Suggest clear cross-year probe candidates (sorted by largest gap between added and created)
        let probeCandidates = local.values
            .filter { !$0.isLocallyAligned && $0.cloudGUID != nil && $0.dayDifference >= 30 }
            .sorted { $0.dayDifference > $1.dayDifference }
            .prefix(12)
            .map { $0 }

        var baselineSummary: BaselineSummary?
        if let baseline = try? loadBaseline() {
            var capChanged = 0
            var favDiff = 0
            var cacheFavMatched = 0
            for (uuid, baseRow) in baseline {
                if let cur = local[uuid] {
                    if !CoreDataTime.datesClose(cur.dateCreated, baseRow.dateCreated, tolerance: 1e-9) {
                        capChanged += 1
                    }
                    if cur.favorite != baseRow.favorite {
                        favDiff += 1
                    }
                }
                if let guid = baseRow.cloudGUID, let entry = cache[guid], entry.favorite == baseRow.favorite {
                    cacheFavMatched += 1
                }
            }
            baselineSummary = BaselineSummary(
                totalRecorded: baseline.count,
                captureChangedCount: capChanged,
                localFavoriteDiffCount: favDiff,
                cacheFavoriteMatchedCount: cacheFavMatched
            )
        }

        let pendingCount = (try? loadPendingUUIDs().count) ?? 0

        return InspectionReport(
            inspectedAt: Date(),
            totalActiveAssets: local.count,
            localAlignedCount: localAligned,
            localMisalignedCount: local.count - localAligned,
            cloudCacheTotal: cache.count,
            cloudCacheMatchedCount: cacheMatched,
            cloudCacheMismatchedCount: cacheMismatched,
            queues: queues,
            lastSyncLocalString: lastSync,
            quickCheckResult: qc,
            schemaCompatible: compatible,
            baselineSummary: baselineSummary,
            pendingRecoveryCount: pendingCount,
            topClusters: topClusters,
            probeCandidates: probeCandidates
        )
    }

    // MARK: - State Persistence (0600)

    public func ensureStateDirectory() throws {
        try FileManager.default.createDirectory(
            at: paths.stateDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    public func saveBaselineIfMissing(_ assets: [String: AssetRow]) throws {
        guard !FileManager.default.fileExists(atPath: paths.baselineURL.path) else { return }
        try ensureStateDirectory()
        let data = try JSONEncoder().encode(assets)
        let tmp = paths.baselineURL.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        if FileManager.default.fileExists(atPath: paths.baselineURL.path) {
            try FileManager.default.removeItem(at: paths.baselineURL)
        }
        try FileManager.default.moveItem(at: tmp, to: paths.baselineURL)
    }

    public func loadBaseline() throws -> [String: AssetRow] {
        guard FileManager.default.fileExists(atPath: paths.baselineURL.path) else {
            throw PhotosSortError.missingBaseline
        }
        let data = try Data(contentsOf: paths.baselineURL)
        return try JSONDecoder().decode([String: AssetRow].self, from: data)
    }

    public func savePendingUUIDs(_ uuids: [String]) throws {
        try ensureStateDirectory()
        let data = try JSONEncoder().encode(uuids)
        let tmp = paths.pendingURL.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        if FileManager.default.fileExists(atPath: paths.pendingURL.path) {
            try FileManager.default.removeItem(at: paths.pendingURL)
        }
        try FileManager.default.moveItem(at: tmp, to: paths.pendingURL)
    }

    public func loadPendingUUIDs() throws -> [String] {
        guard FileManager.default.fileExists(atPath: paths.pendingURL.path) else { return [] }
        let data = try Data(contentsOf: paths.pendingURL)
        return try JSONDecoder().decode([String].self, from: data)
    }

    public func archivePendingAsRestored() throws {
        guard FileManager.default.fileExists(atPath: paths.pendingURL.path) else { return }
        if FileManager.default.fileExists(atPath: paths.lastRestoredURL.path) {
            try FileManager.default.removeItem(at: paths.lastRestoredURL)
        }
        try FileManager.default.moveItem(at: paths.pendingURL, to: paths.lastRestoredURL)
    }

    public func clearTemporaryState() throws {
        for url in [paths.baselineURL, paths.lastRestoredURL] {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Guarded SQLite Alignment

    /// Aligns ZASSET.ZADDEDDATE = ZDATECREATED inside an atomic transaction.
    /// Caller must verify Photos.app is closed and user confirmed backups.
    public func alignAddedDates(targetUUIDs: [String]? = nil, dryRun: Bool = true) throws -> Int {
        let conn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: dryRun)
        defer { conn.close() }

        guard try checkSchemaCompatibility(conn: conn) else {
            throw PhotosSortError.schemaIncompatible("ZASSET 字段校验失败")
        }

        let assets = try loadActiveAssets(conn: conn)
        let candidates: [AssetRow]
        if let targetUUIDs {
            var found: [AssetRow] = []
            for uuid in targetUUIDs {
                guard let row = assets[uuid] else {
                    throw PhotosSortError.assetNotFound(uuid)
                }
                if !row.isLocallyAligned {
                    found.append(row)
                }
            }
            candidates = found
        } else {
            candidates = assets.values.filter { !$0.isLocallyAligned }
        }

        if dryRun || candidates.isEmpty {
            return candidates.count
        }

        let beforeCheck = try conn.quickCheck()
        guard beforeCheck == "ok" else {
            throw PhotosSortError.integrityCheckFailed(beforeCheck)
        }

        try saveBaselineIfMissing(assets)

        try conn.execute("BEGIN IMMEDIATE")
        do {
            if targetUUIDs != nil {
                for row in candidates {
                    _ = try conn.executeStatement(
                        """
                        UPDATE ZASSET
                        SET ZADDEDDATE = ZDATECREATED
                        WHERE ZUUID = ?
                          AND ZHIDDEN = 0
                          AND ZTRASHEDSTATE = 0
                          AND ZDATECREATED IS NOT NULL
                        """
                    ) { stmt in
                        SQLiteConnection.bindText(stmt, index: 1, value: row.uuid)
                    }
                }
            } else {
                try conn.execute(
                    """
                    UPDATE ZASSET
                    SET ZADDEDDATE = ZDATECREATED
                    WHERE ZHIDDEN = 0
                      AND ZTRASHEDSTATE = 0
                      AND ZDATECREATED IS NOT NULL
                      AND (ZADDEDDATE IS NULL OR ZADDEDDATE != ZDATECREATED)
                    """
                )
            }
            try conn.execute("COMMIT")
        } catch {
            try? conn.execute("ROLLBACK")
            throw error
        }

        let afterCheck = try conn.quickCheck()
        guard afterCheck == "ok" else {
            throw PhotosSortError.integrityCheckFailed(afterCheck)
        }

        return candidates.count
    }

    // MARK: - Sync Eligibility Computation

    public func computeSyncEligibleUUIDs(restrictTo: Set<String>? = nil) throws -> [String] {
        let baseline = try loadBaseline()
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        defer { pConn.close() }
        let local = try loadActiveAssets(conn: pConn)

        let guids = Set(baseline.values.compactMap(\.cloudGUID))
        let cache = try loadCloudCache(filterGUIDs: guids)

        var eligible: [String] = []
        for (uuid, baseRow) in baseline {
            if let restrictTo, !restrictTo.contains(uuid) { continue }
            guard let cur = local[uuid],
                  let guid = baseRow.cloudGUID,
                  let cc = cache[guid] else { continue }
            guard CoreDataTime.datesClose(cur.dateAdded, baseRow.dateCreated, tolerance: 1e-9) else { continue }
            guard cur.favorite == baseRow.favorite && cc.favorite == baseRow.favorite else { continue }
            if !CoreDataTime.datesClose(cc.dateAdded, baseRow.dateCreated, tolerance: 0.001) {
                eligible.append(uuid)
            }
        }
        return eligible.sorted()
    }
}
