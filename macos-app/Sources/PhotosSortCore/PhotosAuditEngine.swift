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

    public var archivesDirectoryURL: URL {
        stateDirectoryURL.appendingPathComponent("archives", isDirectory: true)
    }

    public func archiveFileURL(id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return archivesDirectoryURL.appendingPathComponent("\(safeID).csarchive")
    }

    public func legacyArchiveFileURL(id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return archivesDirectoryURL.appendingPathComponent("\(safeID).json")
    }

    /// Best-effort lookup of macOS System Photo Library path from Photos preferences.
    public static func detectSystemPhotoLibraryURL() -> URL? {
        if let bookmark = CFPreferencesCopyAppValue(
            "IPXDefaultLibraryURLBookmark" as CFString,
            "com.apple.Photos" as CFString
        ) as? Data {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return url.standardizedFileURL
            }
        }
        return nil
    }
}

public struct PhotosAuditEngine: Sendable {
    public let paths: LibraryPaths
    public let crypto: ArchiveCryptoProvider
    public let appDisplayName: String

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

    private static let activeAssetsWithFilenameSQL = """
    SELECT ZUUID, ZCLOUDASSETGUID, ZFAVORITE, ZDATECREATED, ZADDEDDATE, ZFILENAME
    FROM ZASSET
    WHERE ZHIDDEN = 0
      AND ZTRASHEDSTATE = 0
      AND ZDATECREATED IS NOT NULL
    """

    public init(
        paths: LibraryPaths,
        crypto: ArchiveCryptoProvider = SystemArchiveCryptoProvider(),
        appDisplayName: String = "ChronoSort"
    ) {
        self.paths = paths
        self.crypto = crypto
        self.appDisplayName = appDisplayName
    }

    // MARK: - Schema & Read-Only Queries

    public func checkSchemaCompatibility(conn: SQLiteConnection) throws -> Bool {
        let cols = try conn.tableColumns("ZASSET")
        return Self.requiredAssetColumns.isSubset(of: cols)
    }

    public func loadActiveAssets(conn: SQLiteConnection) throws -> [String: AssetRow] {
        let cols = (try? conn.tableColumns("ZASSET")) ?? []
        let hasFilename = cols.contains("ZFILENAME")
        let sql = hasFilename ? Self.activeAssetsWithFilenameSQL : Self.activeAssetsSQL
        let list = try conn.query(sql) { stmt in
            AssetRow(
                uuid: SQLiteConnection.columnText(stmt, 0) ?? "",
                cloudGUID: SQLiteConnection.columnText(stmt, 1),
                favorite: SQLiteConnection.columnInt(stmt, 2) != 0 ? 1 : 0,
                dateCreated: SQLiteConnection.columnDouble(stmt, 3) ?? 0,
                dateAdded: SQLiteConnection.columnDouble(stmt, 4),
                filename: hasFilename ? SQLiteConnection.columnText(stmt, 5) : nil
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

    public func inspect(misalignmentTolerance: TimeInterval = 1e-9) throws -> InspectionReport {
        let localTolerance = max(1e-9, misalignmentTolerance)
        let cloudTolerance = max(0.001, misalignmentTolerance)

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
        var ignoredSmallDiffCount = 0
        var clusterBuckets: [String: [AssetRow]] = [:]
        var issueItems: [AssetIssueItem] = []

        for row in local.values {
            let isStrictLocalAligned = row.isLocallyAligned(tolerance: 1e-9)
            let isLocalAligned = row.isLocallyAligned(tolerance: localTolerance)
            let isLocalMisaligned = !isLocalAligned

            if !isLocalMisaligned {
                localAligned += 1
            } else if let added = row.dateAdded, abs(added - row.dateCreated) > 86_400 {
                let day = CoreDataTime.localDayString(added)
                clusterBuckets[day, default: []].append(row)
            }

            var isCloudMismatched = false
            var isStrictCloudMismatched = false
            var cloudDateAdded: Double?
            if let guid = row.cloudGUID, let entry = cache[guid] {
                cloudDateAdded = entry.dateAdded
                if !CoreDataTime.datesClose(entry.dateAdded, row.dateCreated, tolerance: 0.001) {
                    isStrictCloudMismatched = true
                }
                if CoreDataTime.datesClose(entry.dateAdded, row.dateCreated, tolerance: cloudTolerance) {
                    cacheMatched += 1
                } else {
                    cacheMismatched += 1
                    isCloudMismatched = true
                }
            }

            if isLocalMisaligned || isCloudMismatched {
                issueItems.append(
                    AssetIssueItem(
                        asset: row,
                        localMisaligned: isLocalMisaligned,
                        cloudMismatched: isCloudMismatched,
                        cloudDateAdded: cloudDateAdded
                    )
                )
            } else if (!isStrictLocalAligned || isStrictCloudMismatched) && localTolerance > 1e-9 {
                ignoredSmallDiffCount += 1
            }
        }

        issueItems.sort { lhs, rhs in
            if lhs.primaryGapSeconds != rhs.primaryGapSeconds {
                return lhs.primaryGapSeconds > rhs.primaryGapSeconds
            }
            return lhs.asset.dateCreated > rhs.asset.dateCreated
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
            .filter { !$0.isLocallyAligned(tolerance: localTolerance) && $0.cloudGUID != nil && $0.dayDifference >= 30 }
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
            probeCandidates: probeCandidates,
            issueItems: issueItems,
            appliedToleranceSeconds: localTolerance,
            ignoredSmallDiffCount: ignoredSmallDiffCount
        )
    }

    // MARK: - State Persistence (0600)

    private static func makeArchiveEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeArchiveDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func ensureStateDirectory() throws {
        try FileManager.default.createDirectory(
            at: paths.stateDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    public func ensureArchivesDirectory() throws {
        try ensureStateDirectory()
        try FileManager.default.createDirectory(
            at: paths.archivesDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func atomicWriteSecure(_ data: Data, to destination: URL) throws {
        let tmp = destination.appendingPathExtension("tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tmp, to: destination)
    }

    public func saveBaselineIfMissing(_ assets: [String: AssetRow]) throws {
        guard !FileManager.default.fileExists(atPath: paths.baselineURL.path) else { return }
        try ensureStateDirectory()
        let data = try JSONEncoder().encode(assets)
        try atomicWriteSecure(data, to: paths.baselineURL)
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
        try atomicWriteSecure(data, to: paths.pendingURL)
    }

    public func savePendingBatch(_ state: PendingBatchState) throws {
        try ensureStateDirectory()
        let data = try Self.makeArchiveEncoder().encode(state)
        try atomicWriteSecure(data, to: paths.pendingURL)
    }

    public func loadPendingBatch() throws -> PendingBatchState? {
        guard FileManager.default.fileExists(atPath: paths.pendingURL.path) else { return nil }
        let data = try Data(contentsOf: paths.pendingURL)
        if let state = try? Self.makeArchiveDecoder().decode(PendingBatchState.self, from: data) {
            return state
        }
        // Backward compatibility with legacy `[String]` pending.json
        if let legacyUUIDs = try? JSONDecoder().decode([String].self, from: data), !legacyUUIDs.isEmpty {
            let baseline = try loadBaseline()
            guard let firstBase = baseline[legacyUUIDs[0]] else {
                throw PhotosSortError.assetNotFound(legacyUUIDs[0])
            }
            let origFav = firstBase.favorite
            guard legacyUUIDs.allSatisfy({ baseline[$0]?.favorite == origFav }) else {
                throw PhotosSortError.mixedPendingFavorites
            }
            var targetDates: [String: Double] = [:]
            for uuid in legacyUUIDs {
                if let created = baseline[uuid]?.dateCreated {
                    targetDates[uuid] = created
                }
            }
            return PendingBatchState(
                uuids: legacyUUIDs,
                originalFavorite: origFav,
                targetAddedDates: targetDates,
                mode: .alignToCaptureDate
            )
        }
        return nil
    }

    public func loadPendingUUIDs() throws -> [String] {
        try loadPendingBatch()?.uuids ?? []
    }

    public func archivePendingAsRestored() throws {
        guard FileManager.default.fileExists(atPath: paths.pendingURL.path) else { return }
        if FileManager.default.fileExists(atPath: paths.lastRestoredURL.path) {
            try FileManager.default.removeItem(at: paths.lastRestoredURL)
        }
        try FileManager.default.moveItem(at: paths.pendingURL, to: paths.lastRestoredURL)
    }

    /// Clears only transient state files and preserves all user archives safely.
    public func clearTemporaryState() throws {
        // Ensure legacy baseline is migrated into permanent archives before removing baseline.json
        _ = try? migrateLegacyBaselineIfNeeded()
        for url in [paths.baselineURL, paths.lastRestoredURL] {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Built-in Multi-Version Encrypted Archives

    public static func isValidArchiveName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (
                (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || scalar == "-" || scalar == "_" || scalar == "." || scalar == " "
            )
        }
    }

    public func defaultArchiveName(for date: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        df.timeZone = .current
        let prefix = Self.isValidArchiveName(appDisplayName) ? appDisplayName : "ChronoSort"
        return "\(prefix)-\(df.string(from: date))"
    }

    @discardableResult
    public func createArchive(
        note: String = "",
        trigger: ArchiveTrigger = .manual
    ) throws -> LibraryArchiveSummary {
        let conn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        defer { conn.close() }
        guard try checkSchemaCompatibility(conn: conn) else {
            throw PhotosSortError.schemaIncompatible("ZASSET 字段校验失败")
        }
        let assets = try loadActiveAssets(conn: conn)
        return try saveArchive(assets: assets, note: note, trigger: trigger)
    }

    @discardableResult
    private func saveArchive(
        assets: [String: AssetRow],
        note: String,
        trigger: ArchiveTrigger,
        createdAt: Date = Date(),
        explicitName: String? = nil,
        explicitID: String? = nil
    ) throws -> LibraryArchiveSummary {
        try ensureArchivesDirectory()
        let resolvedName: String
        if let explicitName, !explicitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = explicitName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedName = defaultArchiveName(for: createdAt)
        }

        let archive = LibraryArchive(
            id: explicitID ?? UUID().uuidString,
            name: resolvedName,
            note: note,
            createdAt: createdAt,
            trigger: trigger,
            libraryPath: paths.libraryURL.path,
            assets: assets
        )
        return try writeEncryptedArchive(archive)
    }

    @discardableResult
    private func writeEncryptedArchive(_ archive: LibraryArchive) throws -> LibraryArchiveSummary {
        try ensureArchivesDirectory()
        let plaintext = try Self.makeArchiveEncoder().encode(archive)
        let encrypted = try crypto.encryptForLocalDevice(plaintext)
        let fileURL = paths.archiveFileURL(id: archive.id)
        try atomicWriteSecure(encrypted, to: fileURL)
        return archive.makeSummary(fileSizeBytes: Int64(encrypted.count), isEncrypted: true)
    }

    @discardableResult
    public func renameArchive(id: String, newName: String) throws -> LibraryArchiveSummary {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidArchiveName(trimmed) else {
            throw PhotosSortError.invalidArchiveName
        }
        let existing = try loadArchive(id: id)
        let updated = existing.renamed(to: trimmed)
        return try writeEncryptedArchive(updated)
    }

    @discardableResult
    public func migrateLegacyBaselineIfNeeded() throws -> LibraryArchiveSummary? {
        guard FileManager.default.fileExists(atPath: paths.baselineURL.path) else { return nil }
        let existing = (try? readArchiveSummariesOnly()) ?? []
        if existing.contains(where: { $0.trigger.isAutomaticSafetyPoint }) {
            return nil
        }
        let baseline = try loadBaseline()
        guard !baseline.isEmpty else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: paths.baselineURL.path)
        let modDate = (attrs?[.modificationDate] as? Date) ?? Date()
        return try saveArchive(
            assets: baseline,
            note: "从旧版 baseline.json 自动加密迁移，可用于将图库恢复到首次修改前的原始添加时间。",
            trigger: .migratedBaseline,
            createdAt: modDate
        )
    }

    private func readArchiveSummariesOnly() throws -> [LibraryArchiveSummary] {
        guard FileManager.default.fileExists(atPath: paths.archivesDirectoryURL.path) else {
            return []
        }
        let files = try FileManager.default.contentsOfDirectory(
            at: paths.archivesDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        let decoder = Self.makeArchiveDecoder()
        var summaries: [LibraryArchiveSummary] = []

        // Migrate any legacy plaintext .json archives into encrypted .csarchive and remove plaintext copies
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let raw = try? Data(contentsOf: url),
                  let legacyArchive = try? decoder.decode(LibraryArchive.self, from: raw) else {
                continue
            }
            if let migrated = try? writeEncryptedArchive(legacyArchive) {
                try? FileManager.default.removeItem(at: url)
                summaries.append(migrated)
            }
        }

        var seenIDs = Set(summaries.map(\.id))
        let currentFiles = (try? FileManager.default.contentsOfDirectory(
            at: paths.archivesDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? files

        for url in currentFiles where url.pathExtension.lowercased() == "csarchive" {
            guard let encrypted = try? Data(contentsOf: url),
                  let plaintext = try? crypto.decryptFromLocalDevice(encrypted),
                  let decoded = try? decoder.decode(LibraryArchive.self, from: plaintext) else {
                continue
            }
            if seenIDs.insert(decoded.id).inserted {
                let needsNameMigration = !Self.isValidArchiveName(decoded.name)
                let needsKeychainMigration = crypto.inspectEnvelope(encrypted)?.keyMode == .deviceKeychain
                if needsNameMigration || needsKeychainMigration {
                    let targetArchive = needsNameMigration
                        ? decoded.renamed(to: defaultArchiveName(for: decoded.createdAt))
                        : decoded
                    if let migrated = try? writeEncryptedArchive(targetArchive) {
                        summaries.append(migrated)
                        continue
                    }
                }
                summaries.append(decoded.makeSummary(fileSizeBytes: Int64(encrypted.count), isEncrypted: true))
            }
        }
        return summaries.sorted { $0.createdAt > $1.createdAt }
    }

    public func listArchives() throws -> [LibraryArchiveSummary] {
        _ = try? migrateLegacyBaselineIfNeeded()
        return try readArchiveSummariesOnly()
    }

    public func loadArchive(id: String) throws -> LibraryArchive {
        let encryptedURL = paths.archiveFileURL(id: id)
        if FileManager.default.fileExists(atPath: encryptedURL.path) {
            let encrypted = try Data(contentsOf: encryptedURL)
            let plaintext = try crypto.decryptFromLocalDevice(encrypted)
            do {
                return try Self.makeArchiveDecoder().decode(LibraryArchive.self, from: plaintext)
            } catch {
                throw PhotosSortError.archiveCorrupted(error.localizedDescription)
            }
        }

        // Seamless migration if an unencrypted legacy .json archive exists
        let legacyURL = paths.legacyArchiveFileURL(id: id)
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            let raw = try Data(contentsOf: legacyURL)
            let archive = try Self.makeArchiveDecoder().decode(LibraryArchive.self, from: raw)
            _ = try? writeEncryptedArchive(archive)
            try? FileManager.default.removeItem(at: legacyURL)
            return archive
        }

        throw PhotosSortError.archiveNotFound(id)
    }

    public func deleteArchive(id: String) throws {
        let encryptedURL = paths.archiveFileURL(id: id)
        let legacyURL = paths.legacyArchiveFileURL(id: id)
        var removed = false
        for url in [encryptedURL, legacyURL] {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
                removed = true
            }
        }
        if !removed {
            throw PhotosSortError.archiveNotFound(id)
        }
    }

    /// Exports an archive encrypted with a user-chosen passphrase (PBKDF2-HMAC-SHA256 + AES-256-GCM).
    public func exportArchive(id: String, to destinationURL: URL, passphrase: String) throws {
        let archive = try loadArchive(id: id)
        let plaintext = try Self.makeArchiveEncoder().encode(archive)
        let encrypted = try crypto.encryptWithPassphrase(plaintext, passphrase: passphrase)
        try encrypted.write(to: destinationURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }

    public func inspectImportRequirement(at sourceURL: URL) throws -> ArchiveImportRequirement {
        let data = try Data(contentsOf: sourceURL)
        if let envelope = crypto.inspectEnvelope(data) {
            switch envelope.keyMode {
            case .passphrasePBKDF2:
                return .passphraseRequired
            case .deviceKeychain, .deviceHardware:
                return .localDeviceEncrypted
            }
        }
        return .legacyPlaintextJSON
    }

    public func importArchive(from sourceURL: URL, passphrase: String? = nil) throws -> LibraryArchiveSummary {
        let rawData = try Data(contentsOf: sourceURL)
        let plaintext: Data

        if let envelope = crypto.inspectEnvelope(rawData) {
            switch envelope.keyMode {
            case .passphrasePBKDF2:
                guard let passphrase, !passphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PhotosSortError.archivePassphraseRequired
                }
                plaintext = try crypto.decryptWithPassphrase(rawData, passphrase: passphrase)
            case .deviceKeychain, .deviceHardware:
                plaintext = try crypto.decryptFromLocalDevice(rawData)
            }
        } else {
            plaintext = rawData
        }

        let decoded: LibraryArchive
        do {
            decoded = try Self.makeArchiveDecoder().decode(LibraryArchive.self, from: plaintext)
        } catch {
            throw PhotosSortError.archiveCorrupted("不是有效的归序存档文件（\(error.localizedDescription)）")
        }
        guard !decoded.assets.isEmpty else {
            throw PhotosSortError.archiveCorrupted("存档内没有任何照片记录")
        }

        let resolvedImportedName = Self.isValidArchiveName(decoded.name)
            ? decoded.name.trimmingCharacters(in: .whitespacesAndNewlines)
            : defaultArchiveName(for: decoded.createdAt)
        let imported = LibraryArchive(
            schemaVersion: decoded.schemaVersion,
            id: UUID().uuidString,
            name: resolvedImportedName,
            note: decoded.note.isEmpty ? "Imported archive" : decoded.note,
            createdAt: decoded.createdAt,
            trigger: .imported,
            libraryPath: decoded.libraryPath,
            assets: decoded.assets
        )
        return try writeEncryptedArchive(imported)
    }

    public func previewRestore(archiveID: String) throws -> ArchiveDiffSummary {
        let archive = try loadArchive(id: archiveID)
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        defer { pConn.close() }
        let local = try loadActiveAssets(conn: pConn)

        let cache: [String: CloudCacheEntry]
        if FileManager.default.fileExists(atPath: paths.cloudDBURL.path) {
            let guids = Set(local.values.compactMap(\.cloudGUID))
            cache = (try? loadCloudCache(filterGUIDs: guids)) ?? [:]
        } else {
            cache = [:]
        }

        var matched = 0
        var willChange = 0
        var identical = 0
        var missing = 0
        var cloudNeedsSync = 0
        var localAlignedCloudPending = 0
        var nullDateAdded = 0

        for (uuid, archivedRow) in archive.assets {
            guard let cur = local[uuid] else {
                missing += 1
                continue
            }
            matched += 1
            if archivedRow.dateAdded == nil {
                nullDateAdded += 1
            }

            let localMatchesArchive: Bool
            if let a = cur.dateAdded, let b = archivedRow.dateAdded {
                localMatchesArchive = CoreDataTime.datesClose(a, b, tolerance: 1e-9)
            } else {
                localMatchesArchive = (cur.dateAdded == nil && archivedRow.dateAdded == nil)
            }

            if localMatchesArchive {
                identical += 1
            } else {
                willChange += 1
            }

            if let targetDate = archivedRow.dateAdded,
               let guid = cur.cloudGUID,
               let cc = cache[guid] {
                if !CoreDataTime.datesClose(cc.dateAdded, targetDate, tolerance: 0.001) {
                    cloudNeedsSync += 1
                    if localMatchesArchive {
                        localAlignedCloudPending += 1
                    }
                }
            }
        }

        let archiveKeys = Set(archive.assets.keys)
        let newInCurrent = local.keys.reduce(into: 0) { count, uuid in
            if !archiveKeys.contains(uuid) { count += 1 }
        }

        return ArchiveDiffSummary(
            archiveID: archiveID,
            totalInArchive: archive.assets.count,
            matchedInCurrent: matched,
            dateAddedWillChangeCount: willChange,
            alreadyIdenticalCount: identical,
            missingInCurrentCount: missing,
            newInCurrentCount: newInCurrent,
            cloudNeedsSyncCount: cloudNeedsSync,
            localAlignedToArchiveCloudPendingCount: localAlignedCloudPending,
            nullDateAddedCount: nullDateAdded
        )
    }

    private func verifyCloudQueuesEmptyIfPresent() throws {
        guard FileManager.default.fileExists(atPath: paths.cloudDBURL.path) else { return }
        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: true)
        defer { cConn.close() }
        let queues = try readSyncQueues(conn: cConn)
        if queues.total > 0 {
            throw PhotosSortError.syncQueuesNotEmpty(queues.total)
        }
    }

    // MARK: - Guarded SQLite Alignment & Rollback

    /// Aligns ZASSET.ZADDEDDATE = ZDATECREATED inside an atomic transaction.
    /// Caller must verify Photos.app is closed and user confirmed backups.
    public func alignAddedDates(
        targetUUIDs: [String]? = nil,
        dryRun: Bool = true,
        requireEmptyQueues: Bool = true,
        misalignmentTolerance: TimeInterval = 1e-9
    ) throws -> Int {
        let localTolerance = max(1e-9, misalignmentTolerance)
        if !dryRun && requireEmptyQueues {
            try verifyCloudQueuesEmptyIfPresent()
        }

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
                if !row.isLocallyAligned(tolerance: localTolerance) {
                    found.append(row)
                }
            }
            candidates = found
        } else {
            candidates = assets.values.filter { !$0.isLocallyAligned(tolerance: localTolerance) }
        }

        if dryRun || candidates.isEmpty {
            return candidates.count
        }

        let beforeCheck = try conn.quickCheck()
        guard beforeCheck == "ok" else {
            throw PhotosSortError.integrityCheckFailed(beforeCheck)
        }

        try saveBaselineIfMissing(assets)
        let trigger: ArchiveTrigger = (targetUUIDs != nil) ? .autoBeforeSingleAlign : .autoBeforeFullAlign
        let note = (targetUUIDs != nil)
            ? "修改 \(candidates.count) 张试修照片前自动保存的加密排序快照。"
            : "批量修改 \(candidates.count) 张照片前自动保存的加密排序快照。"
        _ = try saveArchive(assets: assets, note: note, trigger: trigger)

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
                _ = try conn.executeStatement(
                    """
                    UPDATE ZASSET
                    SET ZADDEDDATE = ZDATECREATED
                    WHERE ZHIDDEN = 0
                      AND ZTRASHEDSTATE = 0
                      AND ZDATECREATED IS NOT NULL
                      AND (ZADDEDDATE IS NULL OR ABS(ZADDEDDATE - ZDATECREATED) >= ?)
                    """
                ) { stmt in
                    SQLiteConnection.bindDouble(stmt, index: 1, value: localTolerance)
                }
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

    /// Restores ZASSET.ZADDEDDATE from a saved archive inside an atomic transaction.
    /// Automatically creates a pre-restore safety archive before modifying Photos.sqlite.
    public func restoreAddedDates(
        fromArchiveID archiveID: String,
        dryRun: Bool = false,
        requireEmptyQueues: Bool = true
    ) throws -> RestoreLocalResult {
        let archive = try loadArchive(id: archiveID)
        if !dryRun && requireEmptyQueues {
            try verifyCloudQueuesEmptyIfPresent()
        }

        let conn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: dryRun)
        defer { conn.close() }

        guard try checkSchemaCompatibility(conn: conn) else {
            throw PhotosSortError.schemaIncompatible("ZASSET 字段校验失败")
        }

        let currentAssets = try loadActiveAssets(conn: conn)
        var toUpdate: [(uuid: String, targetAddedDate: Double?)] = []
        var unchanged = 0
        var skippedMissing = 0

        for (uuid, archivedRow) in archive.assets {
            guard let cur = currentAssets[uuid] else {
                skippedMissing += 1
                continue
            }
            let same: Bool
            if let a = cur.dateAdded, let b = archivedRow.dateAdded {
                same = CoreDataTime.datesClose(a, b, tolerance: 1e-9)
            } else {
                same = (cur.dateAdded == nil && archivedRow.dateAdded == nil)
            }
            if same {
                unchanged += 1
            } else {
                toUpdate.append((uuid, archivedRow.dateAdded))
            }
        }

        if dryRun || toUpdate.isEmpty {
            return RestoreLocalResult(
                updatedCount: toUpdate.count,
                unchangedCount: unchanged,
                skippedMissingCount: skippedMissing,
                safetyArchive: nil
            )
        }

        let beforeCheck = try conn.quickCheck()
        guard beforeCheck == "ok" else {
            throw PhotosSortError.integrityCheckFailed(beforeCheck)
        }

        let safetyArchive = try saveArchive(
            assets: currentAssets,
            note: "在恢复到「\(archive.name)」之前自动留存的加密快照，防止误点恢复后无法反悔。",
            trigger: .autoBeforeRestore
        )

        try conn.execute("BEGIN IMMEDIATE")
        do {
            for item in toUpdate {
                _ = try conn.executeStatement(
                    """
                    UPDATE ZASSET
                    SET ZADDEDDATE = ?
                    WHERE ZUUID = ?
                      AND ZHIDDEN = 0
                      AND ZTRASHEDSTATE = 0
                    """
                ) { stmt in
                    SQLiteConnection.bindDouble(stmt, index: 1, value: item.targetAddedDate)
                    SQLiteConnection.bindText(stmt, index: 2, value: item.uuid)
                }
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

        return RestoreLocalResult(
            updatedCount: toUpdate.count,
            unchangedCount: unchanged,
            skippedMissingCount: skippedMissing,
            safetyArchive: safetyArchive
        )
    }

    // MARK: - Sync Eligibility Computation

    public func computeSyncTargets(
        mode: SyncTargetMode,
        archiveID: String? = nil,
        restrictTo: Set<String>? = nil,
        misalignmentTolerance: TimeInterval = 1e-9
    ) throws -> [SyncTargetItem] {
        let localTolerance = max(1e-9, misalignmentTolerance)
        let cloudTolerance = max(0.001, misalignmentTolerance)
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        defer { pConn.close() }
        let local = try loadActiveAssets(conn: pConn)

        let guids = Set(local.values.compactMap(\.cloudGUID))
        let cache = try loadCloudCache(filterGUIDs: guids)

        var targets: [SyncTargetItem] = []

        switch mode {
        case .alignToCaptureDate:
            for (uuid, cur) in local {
                if let restrictTo, !restrictTo.contains(uuid) { continue }
                guard let guid = cur.cloudGUID,
                      let cc = cache[guid] else { continue }
                guard CoreDataTime.datesClose(cur.dateAdded, cur.dateCreated, tolerance: localTolerance) else { continue }
                guard cur.favorite == cc.favorite else { continue }
                if !CoreDataTime.datesClose(cc.dateAdded, cur.dateCreated, tolerance: cloudTolerance) {
                    targets.append(
                        SyncTargetItem(
                            uuid: uuid,
                            cloudGUID: guid,
                            currentFavorite: cur.favorite,
                            targetDateAdded: cur.dateCreated
                        )
                    )
                }
            }

        case .restoreFromArchive:
            guard let archiveID else {
                throw PhotosSortError.archiveNotFound("未指定目标存档")
            }
            let archive = try loadArchive(id: archiveID)
            for (uuid, archivedRow) in archive.assets {
                if let restrictTo, !restrictTo.contains(uuid) { continue }
                guard let targetDate = archivedRow.dateAdded,
                      let cur = local[uuid],
                      let guid = cur.cloudGUID,
                      let cc = cache[guid] else { continue }
                guard CoreDataTime.datesClose(cur.dateAdded, targetDate, tolerance: 1e-9) else { continue }
                guard cur.favorite == cc.favorite else { continue }
                if !CoreDataTime.datesClose(cc.dateAdded, targetDate, tolerance: 0.001) {
                    targets.append(
                        SyncTargetItem(
                            uuid: uuid,
                            cloudGUID: guid,
                            currentFavorite: cur.favorite,
                            targetDateAdded: targetDate
                        )
                    )
                }
            }
        }

        return targets.sorted { $0.uuid < $1.uuid }
    }

    public func computeSyncEligibleUUIDs(
        restrictTo: Set<String>? = nil,
        misalignmentTolerance: TimeInterval = 1e-9
    ) throws -> [String] {
        try computeSyncTargets(
            mode: .alignToCaptureDate,
            archiveID: nil,
            restrictTo: restrictTo,
            misalignmentTolerance: misalignmentTolerance
        )
        .map(\.uuid)
    }
}
