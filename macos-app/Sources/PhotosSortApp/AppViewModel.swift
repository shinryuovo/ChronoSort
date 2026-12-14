import AppKit
import Combine
import Foundation
import PhotosSortCore
import SwiftUI
import UniformTypeIdentifiers

enum WizardStep: Int, CaseIterable, Identifiable, Hashable {
    case environment = 0
    case diagnosis = 1
    case safetyGate = 2
    case execution = 3
    case verification = 4
    case archives = 5

    var id: Int { rawValue }

    static let workflowSteps: [WizardStep] = [
        .environment,
        .diagnosis,
        .safetyGate,
        .execution,
        .verification
    ]

    var title: String {
        switch self {
        case .environment: return "权限检查"
        case .diagnosis: return "检查乱序"
        case .safetyGate: return "备份确认"
        case .execution: return "开始修复"
        case .verification: return "确认效果"
        case .archives: return "存档恢复"
        }
    }

    var systemImage: String {
        switch self {
        case .environment: return "checkmark.shield"
        case .diagnosis: return "photo.stack"
        case .safetyGate: return "externaldrive.badge.checkmark"
        case .execution: return "clock.arrow.circlepath"
        case .verification: return "iphone.and.arrow.forward"
        case .archives: return "archivebox"
        }
    }
}

struct ScrollTarget: Equatable {
    let id: String
    let token = UUID()
}

struct LogLine: Identifiable, Sendable {
    let id = UUID()
    let timestamp: String
    let level: Level
    let text: String

    enum Level: Sendable {
        case info, success, warning, error
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    // MARK: - Settings
    @AppStorage("libraryPath") var libraryPath: String = LibraryPaths.defaultLibraryURL.path
    @AppStorage("batchSize") var batchSize: Int = 20
    @AppStorage("syncTimeoutSeconds") var syncTimeoutSeconds: Int = 360
    @AppStorage("ignoreSmallMisalignment") var ignoreSmallMisalignment: Bool = false
    @AppStorage("misalignmentToleranceSeconds") var misalignmentToleranceSeconds: Double = 0.1

    // MARK: - Navigation & Status
    @Published var selectedStep: WizardStep = .environment {
        didSet {
            if oldValue != selectedStep {
                bannerError = nil
                bannerSuccess = nil
                scrollTarget = ScrollTarget(id: "page-top")
            }
        }
    }
    @Published var scrollTarget: ScrollTarget?

    func scrollTo(_ id: String) {
        scrollTarget = ScrollTarget(id: id)
    }
    @Published var hasFullDiskAccess: Bool = false
    @Published var photosAuth: PhotoKitAuthState = .notDetermined
    @Published var isPhotosAppRunning: Bool = false
    @Published var hasCloudDB: Bool = false

    @Published var report: InspectionReport?
    @Published var inversionStats: (total: Int, inversions: Int)?
    @Published var selectedProbeUUID: String?
    /// Persists the chosen probe photo across refreshAll() after its local date is aligned.
    @Published var activeProbeAsset: AssetRow?

    // Safety Gate checkboxes
    @Published var confirmedOfflineBackup: Bool = false
    @Published var confirmedNotJustSQLite: Bool = false
    @Published var confirmedUnofficialRisk: Bool = false

    // Phase A -> Phase B gate
    @Published var probeAligned: Bool = false
    @Published var probeSyncedOnMac: Bool = false
    @Published var probeVerifiedOnIPhone: Bool = false

    // Step 4 Verification checklist (phone / 3rd-party manual checks only)
    @Published var verifiedIPhoneDateAdded: Bool = false
    @Published var verifiedWeChatRecents: Bool = false
    @Published var verifiedDouyinRecents: Bool = false

    // Runtime state
    @Published var isBusy: Bool = false
    @Published var isRunningSync: Bool = false
    @Published var isPauseRequested: Bool = false
    @Published var liveUpdate: SyncBatchUpdate?
    @Published var bannerError: String?
    @Published var bannerSuccess: String?
    @Published var logs: [LogLine] = []

    // Archives & System library verification
    @Published var archives: [LibraryArchiveSummary] = []
    @Published var selectedArchiveID: String?
    @Published var selectedArchiveDiff: ArchiveDiffSummary?
    @Published var detectedSystemLibraryPath: String?

    private let photoKit: PhotoKitControlling = NativePhotoKitBridge()
    private var orchestrator: SyncOrchestrator?
    private var workspaceCancellables: Set<AnyCancellable> = []

    init() {
        setupPhotosAppObservers()
        checkPhotosRunning()
    }

    private func setupPhotosAppObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: nc.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.checkPhotosRunning()
            }
            .store(in: &workspaceCancellables)
    }

    var paths: LibraryPaths {
        LibraryPaths(
            libraryURL: URL(fileURLWithPath: (libraryPath as NSString).expandingTildeInPath),
            stateDirectoryURL: LibraryPaths.defaultStateDirectoryURL
        )
    }

    var engine: PhotosAuditEngine {
        PhotosAuditEngine(paths: paths)
    }

    var effectiveMisalignmentTolerance: TimeInterval {
        guard ignoreSmallMisalignment else { return 1e-9 }
        return max(1e-9, misalignmentToleranceSeconds)
    }

    var formattedToleranceSummary: String {
        guard ignoreSmallMisalignment else { return "严格模式（不忽略）" }
        return "忽略 < \(CoreDataTime.formatThreshold(effectiveMisalignmentTolerance))"
    }

    var isEnvironmentReadyForRead: Bool {
        hasFullDiskAccess && hasCloudDB && (report?.schemaCompatible ?? false)
    }

    var isLibraryMatchingSystemLibrary: Bool {
        guard let sysPath = detectedSystemLibraryPath else { return true }
        let selected = paths.libraryURL.standardizedFileURL.path
        return selected == sysPath
    }

    var hasPendingCloudQueues: Bool {
        (report?.queues.total ?? 0) > 0
    }

    var selectedArchive: LibraryArchiveSummary? {
        guard let id = selectedArchiveID else { return archives.first }
        return archives.first(where: { $0.id == id }) ?? archives.first
    }

    var isSafetyGatePassed: Bool {
        confirmedOfflineBackup && confirmedNotJustSQLite && confirmedUnofficialRisk
    }

    var canUnlockFullBatch: Bool {
        isSafetyGatePassed && probeVerifiedOnIPhone
    }

    var isLibraryAlreadySorted: Bool {
        guard let report else { return false }
        return report.localMisalignedCount == 0
            && report.cloudCacheMismatchedCount == 0
            && report.pendingRecoveryCount == 0
    }

    var isRepairFlowCompleted: Bool {
        guard let report, !isRunningSync else { return false }
        return isEnvironmentReadyForRead
            && photosAuth == .authorized
            && isLibraryMatchingSystemLibrary
            && report.localMisalignedCount == 0
            && report.cloudCacheMismatchedCount == 0
            && report.pendingRecoveryCount == 0
            && report.queues.total == 0
    }

    var isMacAutoVerificationPassed: Bool {
        guard let report, isRepairFlowCompleted else { return false }
        if let base = report.baselineSummary {
            return base.captureChangedCount == 0 && base.localFavoriteDiffCount == 0
        }
        return true
    }

    var isAllVerificationConfirmed: Bool {
        isMacAutoVerificationPassed
            && verifiedIPhoneDateAdded
            && verifiedWeChatRecents
            && verifiedDouyinRecents
    }

    var selectedProbeAsset: AssetRow? {
        if let active = activeProbeAsset {
            return active
        }
        if let uuid = selectedProbeUUID {
            if let found = report?.probeCandidates.first(where: { $0.uuid == uuid }) {
                return found
            }
            if let found = report?.issueItems.first(where: { $0.asset.uuid == uuid }) {
                return found.asset
            }
        }
        return report?.probeCandidates.first
            ?? report?.issueItems.first(where: { $0.localMisaligned && $0.asset.cloudGUID != nil })?.asset
            ?? report?.issueItems.first(where: { $0.cloudMismatched && $0.asset.cloudGUID != nil })?.asset
    }

    /// True if the selected probe photo's local added date is already aligned with its capture date
    /// (either during this session or from a previous session before restart).
    var isSelectedProbeLocallyAligned: Bool {
        if probeAligned { return true }
        guard let probe = selectedProbeAsset else { return false }
        return probe.isLocallyAligned(tolerance: effectiveMisalignmentTolerance)
    }

    /// True if the selected probe photo's cloud date is already confirmed aligned in cloudCache.
    var isSelectedProbeCloudSynced: Bool {
        if probeSyncedOnMac { return true }
        guard let probe = selectedProbeAsset, isSelectedProbeLocallyAligned else { return false }
        if let issue = report?.issueItems.first(where: { $0.asset.uuid == probe.uuid }) {
            return !issue.cloudMismatched
        }
        return report != nil
    }

    /// Returns the original wrong added date for the probe (even after local SQLite alignment,
    /// falling back to cloudDateAdded from issueItems if available).
    func displayWrongAddedDate(for asset: AssetRow) -> Double? {
        if !asset.isLocallyAligned(tolerance: effectiveMisalignmentTolerance), let added = asset.dateAdded {
            return added
        }
        if let issue = report?.issueItems.first(where: { $0.asset.uuid == asset.uuid }),
           let cloudAdded = issue.cloudDateAdded {
            return cloudAdded
        }
        return asset.dateAdded
    }

    /// Candidate list for the visual probe photo picker (cross-year candidates first, then remaining misaligned items).
    var probeCandidatesForPicker: [AssetRow] {
        guard let report else { return [] }
        var seen: Set<String> = []
        var list: [AssetRow] = []
        for item in report.probeCandidates {
            if seen.insert(item.uuid).inserted {
                list.append(item)
            }
        }
        for issue in report.issueItems where issue.localMisaligned && issue.asset.cloudGUID != nil {
            if seen.insert(issue.asset.uuid).inserted {
                list.append(issue.asset)
            }
            if list.count >= 40 { break }
        }
        if list.isEmpty {
            for issue in report.issueItems where issue.cloudMismatched && issue.asset.cloudGUID != nil {
                if seen.insert(issue.asset.uuid).inserted {
                    list.append(issue.asset)
                }
                if list.count >= 24 { break }
            }
        }
        return list
    }

    /// Next photos waiting for batch alignment or cloud sync, shown as a visual preview strip.
    var upcomingBatchIssueItems: [AssetIssueItem] {
        guard let report else { return [] }
        let localFirst = report.issueItems.filter { $0.localMisaligned }
        if !localFirst.isEmpty {
            return Array(localFirst.prefix(24))
        }
        return Array(report.issueItems.filter { $0.cloudMismatched }.prefix(24))
    }

    func assetRow(for uuid: String) -> AssetRow? {
        if let active = activeProbeAsset, active.uuid == uuid {
            return active
        }
        if let found = report?.issueItems.first(where: { $0.asset.uuid == uuid })?.asset {
            return found
        }
        return report?.probeCandidates.first(where: { $0.uuid == uuid })
    }

    // MARK: - Logging

    func appendLog(_ text: String, level: LogLine.Level = .info) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        logs.append(LogLine(timestamp: df.string(from: Date()), level: level, text: text))
        if logs.count > 200 {
            logs.removeFirst(logs.count - 200)
        }
    }

    // MARK: - Environment & Inspection

    func checkPhotosRunning() {
        isPhotosAppRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.Photos"
        }
    }

    func refreshAll() async {
        isBusy = true
        bannerError = nil
        defer { isBusy = false }

        checkPhotosRunning()
        photosAuth = photoKit.authorizationState()
        hasCloudDB = FileManager.default.fileExists(atPath: paths.cloudDBURL.path)
        detectedSystemLibraryPath = LibraryPaths.detectSystemPhotoLibraryURL()?.path

        let currentEngine = engine
        let tolerance = effectiveMisalignmentTolerance
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try currentEngine.inspect(misalignmentTolerance: tolerance)
            }.value
            report = result
            hasFullDiskAccess = true

            // Keep activeProbeAsset intact if user is mid-probe; otherwise default to top candidate.
            if activeProbeAsset == nil {
                let validSelection = selectedProbeUUID.map { uuid in
                    result.probeCandidates.contains { $0.uuid == uuid }
                        || result.issueItems.contains { $0.asset.uuid == uuid && $0.localMisaligned }
                } ?? false
                if !validSelection {
                    selectedProbeUUID = result.probeCandidates.first?.uuid
                        ?? result.issueItems.first(where: { $0.localMisaligned && $0.asset.cloudGUID != nil })?.asset.uuid
                }
            }

            let ignoredNote = result.ignoredSmallDiffCount > 0
                ? "（已按阈值忽略 \(result.ignoredSmallDiffCount) 张微小偏差）"
                : ""
            if result.pendingRecoveryCount > 0 {
                appendLog("上次中途停下时还有 \(result.pendingRecoveryCount) 张照片的收藏红心没还原，请先点上方按钮恢复。", level: .warning)
            } else if result.localMisalignedCount == 0 && result.cloudCacheMismatchedCount == 0 {
                appendLog("检查完成：共 \(result.totalActiveAssets) 张照片，顺序都已经对齐且同步完毕\(ignoredNote)。", level: .success)
            } else {
                appendLog(
                    "检查完成：共 \(result.totalActiveAssets) 张照片，其中 \(result.localMisalignedCount) 张本地时间错位，\(result.cloudCacheMismatchedCount) 张待同步到 iCloud\(ignoredNote)。",
                    level: .success
                )
            }
        } catch {
            hasFullDiskAccess = false
            report = nil
            bannerError = error.localizedDescription
            appendLog("暂时没读到图库：\(error.localizedDescription)", level: .warning)
        }

        if photosAuth == .authorized {
            let pk = photoKit
            if let stats = try? await Task.detached(priority: .userInitiated, operation: {
                try pk.countUserLibraryInversions()
            }).value {
                inversionStats = stats
            }
        }

            await refreshArchives()
        if !isRepairFlowCompleted {
            verifiedIPhoneDateAdded = false
            verifiedWeChatRecents = false
            verifiedDouyinRecents = false
        }
    }

    func selectProbe(_ asset: AssetRow) {
        selectedProbeUUID = asset.uuid
        activeProbeAsset = nil
        probeAligned = false
        probeSyncedOnMac = false
    }

    func requestPhotosAuthorization() async {
        photosAuth = await photoKit.requestReadWriteAuthorization()
        if photosAuth == .authorized {
            appendLog("已经拿到系统「照片」访问权限。", level: .success)
            await refreshAll()
        } else {
            bannerError = PhotosSortError.photosAuthorizationDenied.localizedDescription
        }
    }

    func openSystemSettingsFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSystemSettingsPhotos() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    func openPhotosApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func quitPhotosAppGracefully() {
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.Photos" {
            app.terminate()
        }
    }

    // MARK: - Phase A: Single-Photo Trial

    private func verifySystemLibraryMatch() -> Bool {
        if let sysPath = detectedSystemLibraryPath {
            let selected = paths.libraryURL.standardizedFileURL.path
            if selected != sysPath {
                bannerError = PhotosSortError.libraryPathMismatch(selected: selected, system: sysPath).localizedDescription
                return false
            }
        }
        return true
    }

    func alignSelectedProbe() async {
        guard verifySystemLibraryMatch() else { return }
        guard isSafetyGatePassed else {
            bannerError = "请先在左侧「备份确认」页面勾完 3 项提醒。"
            return
        }
        checkPhotosRunning()
        guard !isPhotosAppRunning else {
            bannerError = PhotosSortError.photosAppRunning.localizedDescription
            return
        }
        guard let probe = selectedProbeAsset else {
            bannerError = "当前图库里没有需要试修的错位照片。"
            return
        }

        isBusy = true
        bannerError = nil
        bannerSuccess = nil
        defer { isBusy = false }

        let currentEngine = engine
        let tolerance = effectiveMisalignmentTolerance
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try currentEngine.alignAddedDates(
                    targetUUIDs: [probe.uuid],
                    dryRun: false,
                    misalignmentTolerance: tolerance
                )
            }.value
            activeProbeAsset = probe
            probeAligned = true
            bannerSuccess = "已自动存档并更新 \(updated) 张本地时间，请打开「照片」后同步 iCloud。"
            appendLog("已存档并修改 1 张试修照片的本地时间。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("修改本地时间失败：\(error.localizedDescription)", level: .error)
        }
    }

    func syncSelectedProbe() async {
        guard verifySystemLibraryMatch() else { return }
        guard let probe = selectedProbeAsset else {
            bannerError = "当前没有选中的试修照片。"
            return
        }
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先点第 2 步打开「照片」App，等几秒后再触发同步。"
            return
        }
        await runSyncFlow(
            mode: .alignToCaptureDate,
            archiveID: nil,
            limit: 1,
            batch: 1,
            restrictTo: [probe.uuid],
            markProbeSynced: true
        )
    }

    // MARK: - Phase B: Full Align & Batch Sync

    func alignAllRemaining() async {
        guard verifySystemLibraryMatch() else { return }
        guard canUnlockFullBatch else {
            bannerError = "请先用 1 张照片试通，并在 iPhone 上确认归位后再批量修。"
            return
        }
        checkPhotosRunning()
        guard !isPhotosAppRunning else {
            bannerError = PhotosSortError.photosAppRunning.localizedDescription
            return
        }

        isBusy = true
        bannerError = nil
        bannerSuccess = nil
        defer { isBusy = false }

        let currentEngine = engine
        let tolerance = effectiveMisalignmentTolerance
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try currentEngine.alignAddedDates(
                    targetUUIDs: nil,
                    dryRun: false,
                    misalignmentTolerance: tolerance
                )
            }.value
            bannerSuccess = "已自动存档并更新剩余 \(updated) 张本地时间，请打开「照片」分批同步。"
            appendLog("已存档并修改剩余 \(updated) 张本地时间。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("批量修改本地时间失败：\(error.localizedDescription)", level: .error)
        }
    }

    func runPilotBatch() async {
        guard verifySystemLibraryMatch() else { return }
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先打开 Mac 上的「照片」App，再开始同步。"
            return
        }
        await runSyncFlow(
            mode: .alignToCaptureDate,
            archiveID: nil,
            limit: 20,
            batch: min(20, max(1, batchSize)),
            restrictTo: nil,
            markProbeSynced: false
        )
    }

    func runAllRemainingSync() async {
        guard verifySystemLibraryMatch() else { return }
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先打开 Mac 上的「照片」App，再开始同步。"
            return
        }
        await runSyncFlow(
            mode: .alignToCaptureDate,
            archiveID: nil,
            limit: 0,
            batch: max(1, batchSize),
            restrictTo: nil,
            markProbeSynced: false
        )
    }

    // MARK: - Built-in Archives & Rollback

    func refreshArchives() async {
        let currentEngine = engine
        let list = (try? await Task.detached(priority: .utility) {
            try currentEngine.listArchives()
        }.value) ?? []
        archives = list

        if let currentID = selectedArchiveID, list.contains(where: { $0.id == currentID }) {
            await loadArchiveDiff(for: currentID)
        } else if let firstID = list.first?.id {
            selectedArchiveID = firstID
            await loadArchiveDiff(for: firstID)
        } else {
            selectedArchiveID = nil
            selectedArchiveDiff = nil
        }
    }

    func selectArchive(_ id: String?) async {
        selectedArchiveID = id
        selectedArchiveDiff = nil
        if let id {
            await loadArchiveDiff(for: id)
        }
    }

    private func loadArchiveDiff(for archiveID: String) async {
        guard hasFullDiskAccess else {
            selectedArchiveDiff = nil
            return
        }
        let currentEngine = engine
        let diff = try? await Task.detached(priority: .userInitiated) {
            try currentEngine.previewRestore(archiveID: archiveID)
        }.value
        if selectedArchiveID == archiveID {
            selectedArchiveDiff = diff
        }
    }

    func createManualArchive() async {
        isBusy = true
        bannerError = nil
        bannerSuccess = nil
        defer { isBusy = false }

        let currentEngine = engine
        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try currentEngine.createArchive(
                    note: "手动新建的本机加密排序存档（可在列表右侧随时修改名称）。",
                    trigger: .manual
                )
            }.value
            selectedArchiveID = summary.id
            bannerSuccess = "已加密保存「\(summary.name)」（\(summary.assetCount) 张）。"
            appendLog("新建存档「\(summary.name)」（\(summary.assetCount) 张）。", level: .success)
            await refreshArchives()
        } catch {
            bannerError = "创建存档失败：\(error.localizedDescription)"
            appendLog("创建存档失败：\(error.localizedDescription)", level: .error)
        }
    }

    func renameArchive(id: String, newName: String) async {
        bannerError = nil
        bannerSuccess = nil
        let currentEngine = engine
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try currentEngine.renameArchive(id: id, newName: newName)
            }.value
            bannerSuccess = "存档名称已修改为「\(updated.name)」。"
            appendLog("已将存档重命名为「\(updated.name)」。", level: .info)
            await refreshArchives()
        } catch {
            bannerError = "修改存档名失败：\(error.localizedDescription)"
        }
    }

    func deleteArchive(id: String) async {
        bannerError = nil
        bannerSuccess = nil
        let currentEngine = engine
        do {
            try await Task.detached(priority: .userInitiated) {
                try currentEngine.deleteArchive(id: id)
            }.value
            if selectedArchiveID == id {
                selectedArchiveID = nil
                selectedArchiveDiff = nil
            }
            bannerSuccess = "已删除所选存档。"
            await refreshArchives()
        } catch {
            bannerError = "删除存档失败：\(error.localizedDescription)"
        }
    }

    func exportArchive(id: String, passphrase: String) {
        guard let summary = archives.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.title = "导出加密存档（.csarchive）"
        let baseName = PhotosAuditEngine.isValidArchiveName(summary.name)
            ? summary.name
            : engine.defaultArchiveName(for: summary.createdAt)
        let safeFileName = baseName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        panel.nameFieldStringValue = "\(safeFileName).csarchive"
        if let customType = UTType(filenameExtension: "csarchive") {
            panel.allowedContentTypes = [customType]
        } else {
            panel.allowedContentTypes = [.data]
        }
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try engine.exportArchive(id: id, to: url, passphrase: passphrase)
                bannerSuccess = "已加密导出到 \(url.lastPathComponent)，请牢记口令。"
                appendLog("导出存档「\(url.lastPathComponent)」。", level: .success)
            } catch {
                bannerError = "导出存档失败：\(error.localizedDescription)"
            }
        }
    }

    func pickArchiveFileForImport() -> (url: URL, requirement: ArchiveImportRequirement)? {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的归序加密存档（.csarchive）"
        var types: [UTType] = [.json, .data]
        if let customType = UTType(filenameExtension: "csarchive") {
            types.insert(customType, at: 0)
        }
        panel.allowedContentTypes = types
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let requirement = try engine.inspectImportRequirement(at: url)
            return (url, requirement)
        } catch {
            bannerError = "无法读取所选文件：\(error.localizedDescription)"
            return nil
        }
    }

    func importArchive(from url: URL, passphrase: String?) async {
        isBusy = true
        bannerError = nil
        bannerSuccess = nil
        defer { isBusy = false }

        let currentEngine = engine
        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try currentEngine.importArchive(from: url, passphrase: passphrase)
            }.value
            selectedArchiveID = summary.id
            bannerSuccess = "已导入「\(summary.name)」（\(summary.assetCount) 张）。"
            appendLog("导入存档「\(summary.name)」。", level: .success)
            await refreshArchives()
        } catch {
            bannerError = "导入存档失败：\(error.localizedDescription)"
        }
    }

    func restoreLocalFromArchive(id: String) async {
        guard verifySystemLibraryMatch() else { return }
        checkPhotosRunning()
        guard !isPhotosAppRunning else {
            bannerError = PhotosSortError.photosAppRunning.localizedDescription
            return
        }

        isBusy = true
        bannerError = nil
        bannerSuccess = nil
        defer { isBusy = false }

        let currentEngine = engine
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try currentEngine.restoreAddedDates(fromArchiveID: id, dryRun: false, requireEmptyQueues: true)
            }.value
            guard result.updatedCount > 0 else {
                bannerSuccess = PhotosSortError.noRestorableAssets.localizedDescription
                await refreshAll()
                return
            }
            bannerSuccess = "已自动存档并恢复 \(result.updatedCount) 张本地时间（跳过 \(result.skippedMissingCount) 张），请打开「照片」同步回 iCloud。"
            appendLog("从存档恢复 \(result.updatedCount) 张本地时间。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("恢复本地添加日期失败：\(error.localizedDescription)", level: .error)
        }
    }

    func syncRestoredArchiveToCloud(archiveID: String, limit: Int) async {
        guard verifySystemLibraryMatch() else { return }
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先打开 Mac 上的「照片」App，再把恢复结果同步回 iCloud。"
            return
        }
        let batch = limit > 0 ? min(limit, max(1, batchSize)) : max(1, batchSize)
        await runSyncFlow(
            mode: .restoreFromArchive,
            archiveID: archiveID,
            limit: limit,
            batch: batch,
            restrictTo: nil,
            markProbeSynced: false
        )
    }

    func recoverPendingBatch() async {
        guard photosAuth == .authorized else {
            bannerError = PhotosSortError.photosAuthorizationDenied.localizedDescription
            return
        }
        isRunningSync = true
        bannerError = nil
        bannerSuccess = nil
        let orch = SyncOrchestrator(engine: engine, photoKit: photoKit)
        orchestrator = orch
        let timeout = TimeInterval(syncTimeoutSeconds)
        defer {
            isRunningSync = false
            orchestrator = nil
        }

        do {
            try await orch.recoverPendingIfNeeded(timeoutSeconds: timeout) { update in
                Task { @MainActor [weak self] in
                    self?.liveUpdate = update
                }
            }
            bannerSuccess = "上次未恢复的收藏红心已经全部还原了。"
            appendLog("断点恢复完成，原收藏状态全部复原。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("恢复收藏失败：\(error.localizedDescription)", level: .error)
        }
    }

    func requestSafePause() {
        isPauseRequested = true
        appendLog("收到暂停请求：等当前这一批的收藏红心还原完就会停下。", level: .warning)
        Task {
            await orchestrator?.requestSafePause()
        }
    }

    private func runSyncFlow(
        mode: SyncTargetMode,
        archiveID: String?,
        limit: Int,
        batch: Int,
        restrictTo: Set<String>?,
        markProbeSynced: Bool
    ) async {
        guard photosAuth == .authorized else {
            bannerError = PhotosSortError.photosAuthorizationDenied.localizedDescription
            return
        }

        isRunningSync = true
        isPauseRequested = false
        bannerError = nil
        bannerSuccess = nil
        let orch = SyncOrchestrator(engine: engine, photoKit: photoKit)
        orchestrator = orch
        let timeout = TimeInterval(syncTimeoutSeconds)
        let tolerance = effectiveMisalignmentTolerance

        defer {
            isRunningSync = false
            isPauseRequested = false
            orchestrator = nil
        }

        do {
            let count = try await orch.runSync(
                mode: mode,
                archiveID: archiveID,
                limit: limit,
                batchSize: batch,
                restrictTo: restrictTo,
                timeoutSeconds: timeout,
                misalignmentTolerance: tolerance
            ) { update in
                Task { @MainActor [weak self] in
                    self?.liveUpdate = update
                }
            }
            if mode == .restoreFromArchive {
                bannerSuccess = "已同步回 iCloud（\(count) 张），重启手机「照片」查看。"
            } else if markProbeSynced {
                probeSyncedOnMac = true
                bannerSuccess = "试修照片已同步上 iCloud，请到 iPhone 确认归位。"
            } else {
                bannerSuccess = "本轮已同步 \(count) 张。"
            }
            appendLog("本轮同步完成，共处理并还原 \(count) 张照片。", level: .success)
            await refreshAll()
        } catch PhotosSortError.cancelled {
            bannerSuccess = "已经安全停下来，当前这一批的收藏红心都已还原。"
            appendLog("已安全暂停。", level: .warning)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("同步过程遇到问题：\(error.localizedDescription)", level: .error)
            await refreshAll()
        }
    }

    // MARK: - Export Redacted Diagnostic Report

    func exportRedactedDiagnosticReport() {
        guard let report else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let text = report.redactedDiagnosticText(macOSVersion: osVer, appVersion: version)

        let panel = NSSavePanel()
        panel.title = "导出脱敏排查记录"
        panel.nameFieldStringValue = "ChronoSort-report.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                bannerSuccess = "已导出脱敏排查记录。"
            } catch {
                bannerError = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func cleanTemporaryBaseline() {
        do {
            try engine.clearTemporaryState()
            activeProbeAsset = nil
            bannerSuccess = "已清理临时断点记录（历史存档不受影响）。"
            Task { await refreshAll() }
        } catch {
            bannerError = "清理失败：\(error.localizedDescription)"
        }
    }
}
