import Foundation
import XCTest
@testable import PhotosSortCore

final class PhotosAuditEngineTests: XCTestCase {
    private func makeMockLibrary() throws -> (tempDir: URL, paths: LibraryPaths) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotosSortFixTests-\(UUID().uuidString)", isDirectory: true)
        let lib = tempDir.appendingPathComponent("Mock.photoslibrary", isDirectory: true)
        let state = tempDir.appendingPathComponent("state", isDirectory: true)
        let paths = LibraryPaths(libraryURL: lib, stateDirectoryURL: state)

        try FileManager.default.createDirectory(
            at: paths.photosSQLiteURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: paths.cloudDBURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // Create mock Photos.sqlite
        FileManager.default.createFile(atPath: paths.photosSQLiteURL.path, contents: nil)
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: false)
        try pConn.execute(
            """
            CREATE TABLE ZASSET (
                Z_PK INTEGER PRIMARY KEY,
                ZUUID TEXT,
                ZCLOUDASSETGUID TEXT,
                ZFAVORITE INTEGER,
                ZDATECREATED REAL,
                ZADDEDDATE REAL,
                ZHIDDEN INTEGER,
                ZTRASHEDSTATE INTEGER
            );
            INSERT INTO ZASSET VALUES (1, 'UUID-1', 'GUID-1', 0, 700000000.0, 780000000.0, 0, 0);
            INSERT INTO ZASSET VALUES (2, 'UUID-2', 'GUID-2', 1, 710000000.0, 780000000.0, 0, 0);
            INSERT INTO ZASSET VALUES (3, 'UUID-3', 'GUID-3', 0, 750000000.0, 750000000.0, 0, 0);
            INSERT INTO ZASSET VALUES (4, 'UUID-4', 'GUID-4', 0, 690000000.0, 780000000.0, 1, 0);
            INSERT INTO ZASSET VALUES (5, 'UUID-5', 'GUID-5', 0, 680000000.0, 780000000.0, 0, 1);
            """
        )
        pConn.close()

        // Create mock store.cloudphotodb
        FileManager.default.createFile(atPath: paths.cloudDBURL.path, contents: nil)
        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: false)
        try cConn.execute(
            """
            CREATE TABLE cloudCache (
                identifier TEXT PRIMARY KEY,
                class TEXT,
                confirmed INTEGER,
                serializedRecord BLOB
            );
            CREATE TABLE pushRepository (id INTEGER PRIMARY KEY);
            CREATE TABLE pullQueue (id INTEGER PRIMARY KEY);
            CREATE TABLE recordComputeStatePushQueue (id INTEGER PRIMARY KEY);
            CREATE TABLE quarantinedRecords (id INTEGER PRIMARY KEY);
            """
        )
        let records: [(String, Bool, Double, Double)] = [
            ("GUID-1", false, 780_000_000.0, 700_000_000.0),
            ("GUID-2", true, 780_000_000.0, 710_000_000.0),
            ("GUID-3", false, 750_000_000.0004, 750_000_000.0)
        ]
        for (guid, fav, add, asdt) in records {
            let plistObj: [String: Any] = ["p": ["fav": fav, "add": add, "asdt": asdt]]
            let blob = try PropertyListSerialization.data(fromPropertyList: plistObj, format: .binary, options: 0)
            let hex = blob.map { String(format: "%02x", $0) }.joined()
            try cConn.execute(
                "INSERT INTO cloudCache VALUES ('\(guid)', 'CPLAssetChange', 1, X'\(hex)');"
            )
        }
        cConn.close()

        // Create mock syncstatus.plist
        let statusObj: [String: Any] = ["lastSyncDate": Date(timeIntervalSince1970: 1_736_942_400)]
        let statusData = try PropertyListSerialization.data(fromPropertyList: statusObj, format: .binary, options: 0)
        try statusData.write(to: paths.syncStatusPlistURL)

        return (tempDir, paths)
    }

    func testInspectAndClusterDetection() throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = PhotosAuditEngine(paths: paths)
        let report = try engine.inspect()

        XCTAssertTrue(report.schemaCompatible)
        XCTAssertEqual(report.quickCheckResult, "ok")
        XCTAssertEqual(report.totalActiveAssets, 3)
        XCTAssertEqual(report.localAlignedCount, 1)
        XCTAssertEqual(report.localMisalignedCount, 2)
        XCTAssertEqual(report.cloudCacheMatchedCount, 1)
        XCTAssertEqual(report.cloudCacheMismatchedCount, 2)
        XCTAssertEqual(report.queues.total, 0)
        XCTAssertEqual(report.topClusters.count, 1)
        XCTAssertEqual(report.topClusters.first?.misplacedCount, 2)
        XCTAssertEqual(report.probeCandidates.count, 2)
        XCTAssertEqual(report.issueItems.count, 2)
        XCTAssertEqual(report.issueItems.first?.asset.uuid, "UUID-1")
        XCTAssertEqual(report.issueItems.first?.localMisaligned, true)
        XCTAssertEqual(report.issueItems.first?.cloudMismatched, true)

        XCTAssertEqual(CoreDataTime.formatDuration(nil), "缺少添加时间")
        XCTAssertEqual(CoreDataTime.formatDuration(0.25), "约 250 毫秒")
        XCTAssertEqual(CoreDataTime.formatDuration(12), "约 12 秒")
        XCTAssertEqual(CoreDataTime.formatDuration(125), "约 2 分 5 秒")
        XCTAssertEqual(CoreDataTime.formatDuration(7_500), "约 2 小时 5 分钟")
        XCTAssertEqual(CoreDataTime.formatDuration(172_800), "约 2 天")

        let redacted = report.redactedDiagnosticText(macOSVersion: "TestOS", appVersion: "1.0")
        XCTAssertFalse(redacted.contains("UUID-1"))
        XCTAssertFalse(redacted.contains("Mock.photoslibrary"))
        XCTAssertTrue(redacted.contains("Active Assets: 3"))
    }

    func testAlignDryRunAndSingleProbe() throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = PhotosAuditEngine(paths: paths)

        // Dry run must leave DB untouched
        let dryCount = try engine.alignAddedDates(targetUUIDs: nil, dryRun: true)
        XCTAssertEqual(dryCount, 2)
        XCTAssertEqual(try engine.inspect().localMisalignedCount, 2)

        // Single probe align
        let probeUpdated = try engine.alignAddedDates(targetUUIDs: ["UUID-1"], dryRun: false)
        XCTAssertEqual(probeUpdated, 1)

        let afterReport = try engine.inspect()
        XCTAssertEqual(afterReport.localAlignedCount, 2)
        XCTAssertEqual(afterReport.localMisalignedCount, 1)
        XCTAssertEqual(afterReport.baselineSummary?.totalRecorded, 3)
        XCTAssertEqual(afterReport.baselineSummary?.captureChangedCount, 0)

        // Only UUID-1 should be eligible for sync trigger right now
        let eligible = try engine.computeSyncEligibleUUIDs()
        XCTAssertEqual(eligible, ["UUID-1"])

        // Align must have auto-created an encrypted archive named with app name + timestamp
        let archives = try engine.listArchives()
        XCTAssertEqual(archives.count, 1)
        XCTAssertEqual(archives.first?.trigger, .autoBeforeSingleAlign)
        XCTAssertTrue(archives.first?.name.hasPrefix("ChronoSort-") ?? false)
        XCTAssertTrue(PhotosAuditEngine.isValidArchiveName(archives.first?.name ?? ""))
        XCTAssertTrue(archives.first?.isEncrypted ?? false)
    }

    func testArchivePreviewRestoreAndNullDateAddedRoundTrip() throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Add an asset with NULL ZADDEDDATE to verify NULL preservation on restore
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: false)
        try pConn.execute("INSERT INTO ZASSET VALUES (6, 'UUID-6', 'GUID-6', 0, 720000000.0, NULL, 0, 0);")
        pConn.close()

        let deviceACrypto = SystemArchiveCryptoProvider(useKeychain: false, overrideHardwareUUID: "MAC-DEVICE-A")
        let engine = PhotosAuditEngine(paths: paths, crypto: deviceACrypto)
        let manualArchive = try engine.createArchive(note: "测试备注", trigger: .manual)
        XCTAssertEqual(manualArchive.assetCount, 4)
        XCTAssertTrue(manualArchive.isEncrypted)
        XCTAssertTrue(manualArchive.name.hasPrefix("ChronoSort-"))
        XCTAssertTrue(PhotosAuditEngine.isValidArchiveName(manualArchive.name))

        // Verify raw file on disk is encrypted (deviceHardware by default, no Keychain prompt) and contains no plaintext UUID/GUID/path
        let rawArchiveData = try Data(contentsOf: paths.archiveFileURL(id: manualArchive.id))
        XCTAssertEqual(deviceACrypto.inspectEnvelope(rawArchiveData)?.keyMode, .deviceHardware)
        let rawArchiveFile = try String(contentsOf: paths.archiveFileURL(id: manualArchive.id), encoding: .utf8)
        XCTAssertTrue(rawArchiveFile.contains(EncryptedArchiveEnvelope.expectedMagic))
        XCTAssertFalse(rawArchiveFile.contains("UUID-1"))
        XCTAssertFalse(rawArchiveFile.contains("GUID-1"))
        XCTAssertFalse(rawArchiveFile.contains("Mock.photoslibrary"))

        // Rename archive afterwards & reject blank / Chinese name
        XCTAssertThrowsError(try engine.renameArchive(id: manualArchive.id, newName: "   ")) { error in
            guard case PhotosSortError.invalidArchiveName = error else {
                return XCTFail("Expected invalidArchiveName, got \(error)")
            }
        }
        XCTAssertThrowsError(try engine.renameArchive(id: manualArchive.id, newName: "换机整理前备份")) { error in
            guard case PhotosSortError.invalidArchiveName = error else {
                return XCTFail("Expected invalidArchiveName, got \(error)")
            }
        }
        let renamed = try engine.renameArchive(id: manualArchive.id, newName: "Before-Migration-Backup")
        XCTAssertEqual(renamed.name, "Before-Migration-Backup")
        XCTAssertEqual(try engine.loadArchive(id: manualArchive.id).name, "Before-Migration-Backup")

        // Verify another device cannot decrypt local device-bound archive directly
        let deviceBCrypto = SystemArchiveCryptoProvider(useKeychain: false, overrideHardwareUUID: "MAC-DEVICE-B")
        let otherDeviceEngine = PhotosAuditEngine(paths: paths, crypto: deviceBCrypto)
        XCTAssertThrowsError(try otherDeviceEngine.loadArchive(id: manualArchive.id)) { error in
            guard case PhotosSortError.archiveBoundToAnotherDevice = error else {
                return XCTFail("Expected archiveBoundToAnotherDevice, got \(error)")
            }
        }

        // Export with passphrase encryption (short passphrase rejected)
        let exportURL = tempDir.appendingPathComponent("exported.csarchive")
        XCTAssertThrowsError(try engine.exportArchive(id: manualArchive.id, to: exportURL, passphrase: "123")) { error in
            guard case PhotosSortError.archivePassphraseTooShort = error else {
                return XCTFail("Expected archivePassphraseTooShort, got \(error)")
            }
        }
        try engine.exportArchive(id: manualArchive.id, to: exportURL, passphrase: "secret-pass-2026")
        let exportedRaw = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertFalse(exportedRaw.contains("UUID-1"))
        XCTAssertEqual(try engine.inspectImportRequirement(at: exportURL), .passphraseRequired)

        // Wrong passphrase must fail decryption
        XCTAssertThrowsError(try otherDeviceEngine.importArchive(from: exportURL, passphrase: "wrong-pass")) { error in
            guard case PhotosSortError.archiveDecryptionFailed = error else {
                return XCTFail("Expected archiveDecryptionFailed, got \(error)")
            }
        }

        // Correct passphrase decrypts and re-encrypts cleanly under target device
        let imported = try engine.importArchive(from: exportURL, passphrase: "secret-pass-2026")
        XCTAssertEqual(imported.trigger, .imported)
        XCTAssertEqual(imported.assetCount, 4)
        XCTAssertEqual(imported.name, "Before-Migration-Backup")

        // Align all misaligned photos (UUID-1, UUID-2, UUID-6)
        let aligned = try engine.alignAddedDates(targetUUIDs: nil, dryRun: false)
        XCTAssertEqual(aligned, 3)

        // Preview restore against original manualArchive
        let diffBeforeRestore = try engine.previewRestore(archiveID: manualArchive.id)
        XCTAssertEqual(diffBeforeRestore.dateAddedWillChangeCount, 3)
        XCTAssertEqual(diffBeforeRestore.alreadyIdenticalCount, 1)
        XCTAssertEqual(diffBeforeRestore.nullDateAddedCount, 1)

        // Restore local SQLite from archive
        let restoreResult = try engine.restoreAddedDates(fromArchiveID: manualArchive.id, dryRun: false)
        XCTAssertEqual(restoreResult.updatedCount, 3)
        XCTAssertEqual(restoreResult.unchangedCount, 1)
        XCTAssertEqual(restoreResult.skippedMissingCount, 0)
        XCTAssertEqual(restoreResult.safetyArchive?.trigger, .autoBeforeRestore)
        XCTAssertTrue(restoreResult.safetyArchive?.name.hasPrefix("ChronoSort-") ?? false)

        // Verify ZADDEDDATE restored accurately (including NULL for UUID-6)
        let verifyConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        let afterRows = try engine.loadActiveAssets(conn: verifyConn)
        verifyConn.close()
        XCTAssertEqual(afterRows["UUID-1"]?.dateAdded, 780_000_000.0)
        XCTAssertEqual(afterRows["UUID-2"]?.dateAdded, 780_000_000.0)
        XCTAssertNil(afterRows["UUID-6"]?.dateAdded)

        // Clear temporary state must preserve all archives
        let countBeforeClear = try engine.listArchives().count
        try engine.clearTemporaryState()
        let countAfterClear = try engine.listArchives().count
        XCTAssertGreaterThanOrEqual(countAfterClear, countBeforeClear)
    }

    func testNonEmptyCloudQueuesBlockLocalWrites() throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let crypto = SystemArchiveCryptoProvider(useKeychain: false, overrideHardwareUUID: "MAC-TEST-Q")
        let engine = PhotosAuditEngine(paths: paths, crypto: crypto)
        let archive = try engine.createArchive(trigger: .manual)

        // Simulate active pushRepository queue
        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: false)
        try cConn.execute("INSERT INTO pushRepository VALUES (1);")
        cConn.close()

        XCTAssertThrowsError(try engine.alignAddedDates(targetUUIDs: ["UUID-1"], dryRun: false)) { error in
            guard case PhotosSortError.syncQueuesNotEmpty(1) = error else {
                return XCTFail("Expected syncQueuesNotEmpty(1), got \(error)")
            }
        }

        XCTAssertThrowsError(try engine.restoreAddedDates(fromArchiveID: archive.id, dryRun: false)) { error in
            guard case PhotosSortError.syncQueuesNotEmpty(1) = error else {
                return XCTFail("Expected syncQueuesNotEmpty(1), got \(error)")
            }
        }
    }

    func testRestoreSyncTargetsAndRecoveryWithMissingAsset() async throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let crypto = SystemArchiveCryptoProvider(useKeychain: false, overrideHardwareUUID: "MAC-TEST-R")
        let engine = PhotosAuditEngine(paths: paths, crypto: crypto)
        let originalArchive = try engine.createArchive(trigger: .manual)

        // Simulate UUID-1 was aligned and synced to cloudCache (700_000_000.0), then locally restored to 780_000_000.0
        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: false)
        let alignedPlist: [String: Any] = ["p": ["fav": false, "add": 700_000_000.0, "asdt": 700_000_000.0]]
        let alignedBlob = try PropertyListSerialization.data(fromPropertyList: alignedPlist, format: .binary, options: 0)
        let hex = alignedBlob.map { String(format: "%02x", $0) }.joined()
        try cConn.execute("UPDATE cloudCache SET serializedRecord = X'\(hex)' WHERE identifier = 'GUID-1';")
        cConn.close()

        let restoreTargets = try engine.computeSyncTargets(mode: .restoreFromArchive, archiveID: originalArchive.id)
        XCTAssertEqual(restoreTargets.map(\.uuid), ["UUID-1"])
        XCTAssertEqual(restoreTargets.first?.targetDateAdded, 780_000_000.0)

        // Verify pending recovery tolerates 1 missing/deleted photo without blocking the remaining photo
        try engine.savePendingBatch(
            PendingBatchState(
                uuids: ["UUID-1", "UUID-DELETED"],
                originalFavorite: 0,
                targetAddedDates: ["UUID-1": 780_000_000.0],
                mode: .restoreFromArchive
            )
        )

        // Flip UUID-1 local favorite to 1 to simulate interrupted toggle
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: false)
        try pConn.execute("UPDATE ZASSET SET ZFAVORITE = 1 WHERE ZUUID = 'UUID-1';")
        pConn.close()

        let mockPhotoKit = MockPhotoKitController(paths: paths)
        let orchestrator = SyncOrchestrator(engine: engine, photoKit: mockPhotoKit)
        try await orchestrator.recoverPendingIfNeeded(timeoutSeconds: 10) { _ in }

        XCTAssertEqual(try engine.loadPendingUUIDs(), [])
        let checkConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        let localAfter = try engine.loadActiveAssets(conn: checkConn)
        checkConn.close()
        XCTAssertEqual(localAfter["UUID-1"]?.favorite, 0)
    }

    func testMisalignmentToleranceIgnoresMillisecondDiffs() throws {
        let (tempDir, paths) = try makeMockLibrary()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Add UUID-7 with a 5ms difference (0.005s) in both local SQLite and cloudCache
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: false)
        try pConn.execute("INSERT INTO ZASSET VALUES (7, 'UUID-7', 'GUID-7', 0, 760000000.000, 760000000.005, 0, 0);")
        pConn.close()

        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: false)
        let plist: [String: Any] = ["p": ["fav": false, "add": 760_000_000.005, "asdt": 760_000_000.000]]
        let blob = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let hex = blob.map { String(format: "%02x", $0) }.joined()
        try cConn.execute("INSERT INTO cloudCache VALUES ('GUID-7', 'CPLAssetChange', 1, X'\(hex)');")
        cConn.close()

        let crypto = SystemArchiveCryptoProvider(useKeychain: false, overrideHardwareUUID: "MAC-TEST-TOL")
        let engine = PhotosAuditEngine(paths: paths, crypto: crypto)

        // Strict mode (default): UUID-7 counts as misaligned locally and in cloudCache
        let strictReport = try engine.inspect()
        XCTAssertEqual(strictReport.localMisalignedCount, 3)
        XCTAssertEqual(strictReport.cloudCacheMismatchedCount, 3)
        XCTAssertEqual(strictReport.ignoredSmallDiffCount, 0)
        XCTAssertTrue(strictReport.issueItems.contains { $0.asset.uuid == "UUID-7" })

        // With 100ms tolerance: UUID-7 is ignored locally and in cloudCache
        let tolerantReport = try engine.inspect(misalignmentTolerance: 0.1)
        XCTAssertEqual(tolerantReport.localMisalignedCount, 2)
        XCTAssertEqual(tolerantReport.cloudCacheMismatchedCount, 2)
        XCTAssertEqual(tolerantReport.ignoredSmallDiffCount, 1)
        XCTAssertFalse(tolerantReport.issueItems.contains { $0.asset.uuid == "UUID-7" })

        // Batch align with 100ms tolerance must only modify UUID-1 & UUID-2, leaving UUID-7 untouched
        let updated = try engine.alignAddedDates(targetUUIDs: nil, dryRun: false, misalignmentTolerance: 0.1)
        XCTAssertEqual(updated, 2)

        let verifyConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: true)
        let afterRows = try engine.loadActiveAssets(conn: verifyConn)
        verifyConn.close()
        XCTAssertEqual(afterRows["UUID-7"]?.dateAdded, 760_000_000.005)

        // Sync targets with 100ms tolerance must not include UUID-7
        let syncTargets = try engine.computeSyncEligibleUUIDs(misalignmentTolerance: 0.1)
        XCTAssertFalse(syncTargets.contains("UUID-7"))
        XCTAssertEqual(Set(syncTargets), Set(["UUID-1", "UUID-2"]))

        XCTAssertEqual(CoreDataTime.formatThreshold(0.01), "10 毫秒")
        XCTAssertEqual(CoreDataTime.formatThreshold(0.1), "100 毫秒")
        XCTAssertEqual(CoreDataTime.formatThreshold(1.0), "1 秒")
        XCTAssertEqual(CoreDataTime.formatThreshold(60.0), "1 分钟")
        XCTAssertEqual(CoreDataTime.formatThreshold(86_400.0), "1 天")
    }
}

private struct MockPhotoKitController: PhotoKitControlling {
    let paths: LibraryPaths

    func authorizationState() -> PhotoKitAuthState { .authorized }
    func requestReadWriteAuthorization() async -> PhotoKitAuthState { .authorized }
    func countUserLibraryInversions() throws -> (total: Int, inversions: Int) { (0, 0) }

    func filterEditableUUIDs(_ uuids: [String]) throws -> Set<String> {
        Set(uuids)
    }

    func setFavorites(uuids: [String], targetFavorite: Bool, allowMissing: Bool) async throws -> Int {
        let pConn = try SQLiteConnection(path: paths.photosSQLiteURL, readOnly: false)
        defer { pConn.close() }
        let cConn = try SQLiteConnection(path: paths.cloudDBURL, readOnly: false)
        defer { cConn.close() }

        let engine = PhotosAuditEngine(paths: paths)
        let local = try engine.loadActiveAssets(conn: pConn)
        var changed = 0

        for uuid in uuids {
            guard let row = local[uuid] else {
                if !allowMissing {
                    throw PhotosSortError.assetNotFound(uuid)
                }
                continue
            }
            let favInt = targetFavorite ? 1 : 0
            _ = try pConn.executeStatement("UPDATE ZASSET SET ZFAVORITE = ? WHERE ZUUID = ?") { stmt in
                SQLiteConnection.bindDouble(stmt, index: 1, value: Double(favInt))
                SQLiteConnection.bindText(stmt, index: 2, value: uuid)
            }
            if let guid = row.cloudGUID {
                let plist: [String: Any] = [
                    "p": [
                        "fav": targetFavorite,
                        "add": row.dateAdded ?? row.dateCreated,
                        "asdt": row.dateCreated
                    ]
                ]
                let blob = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                let hex = blob.map { String(format: "%02x", $0) }.joined()
                try cConn.execute("UPDATE cloudCache SET serializedRecord = X'\(hex)' WHERE identifier = '\(guid)';")
            }
            changed += 1
        }
        return changed
    }
}
