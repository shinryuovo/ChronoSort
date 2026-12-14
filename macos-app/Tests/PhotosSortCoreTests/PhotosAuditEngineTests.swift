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
    }
}
