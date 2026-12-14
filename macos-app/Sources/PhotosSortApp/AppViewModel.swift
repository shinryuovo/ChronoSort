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

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .environment: return "准备与权限"
        case .diagnosis: return "检查乱序"
        case .safetyGate: return "备份确认"
        case .execution: return "开始修复"
        case .verification: return "确认效果"
        }
    }

    var systemImage: String {
        switch self {
        case .environment: return "checkmark.shield"
        case .diagnosis: return "photo.stack"
        case .safetyGate: return "externaldrive.badge.checkmark"
        case .execution: return "clock.arrow.circlepath"
        case .verification: return "iphone.and.arrow.forward"
        }
    }

    var subtitle: String {
        switch self {
        case .environment: return "打开权限并检查图库"
        case .diagnosis: return "看看哪些照片排乱了"
        case .safetyGate: return "先备份，再动手"
        case .execution: return "先试 1 张，再批量修"
        case .verification: return "核对手机和微信、抖音"
        }
    }

    var pageDescription: String {
        switch self {
        case .environment:
            return "所有操作都在你自己的 Mac 上完成，不会把任何照片传给第三方。开工前，先确认下面几项都准备好了。"
        case .diagnosis:
            return "这一步只看不改，不会动你的任何照片。先看看相册里到底有多少张照片排乱了，再挑 1 张最明显的老照片用来试修。"
        case .safetyGate:
            return "调整相册的添加日期要改到系统底层的照片数据库，这不是苹果官方提供的功能。动手前请先确认下面 3 件事。"
        case .execution:
            return "为了稳妥，按顺序分两步来：先拿 1 张老照片试通并去手机上确认归位，再一口气把剩下的分批修完。"
        case .verification:
            return "Mac 显示传完了不代表手机已经刷新，建议把下面 4 个地方都看一眼，确认全都没问题就算大功告成。"
        }
    }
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

    // MARK: - Navigation & Status
    @Published var selectedStep: WizardStep = .environment {
        didSet {
            // Clear stale transient banners when switching pages
            if oldValue != selectedStep {
                bannerError = nil
                bannerSuccess = nil
            }
        }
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

    // Step 4 Verification checklist
    @Published var verifiedMacQueuesZero: Bool = false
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

    var isEnvironmentReadyForRead: Bool {
        hasFullDiskAccess && hasCloudDB && (report?.schemaCompatible ?? false)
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

    var selectedProbeAsset: AssetRow? {
        if let active = activeProbeAsset {
            return active
        }
        guard let uuid = selectedProbeUUID else { return report?.probeCandidates.first }
        return report?.probeCandidates.first(where: { $0.uuid == uuid }) ?? report?.probeCandidates.first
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

        let currentEngine = engine
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try currentEngine.inspect()
            }.value
            report = result
            hasFullDiskAccess = true

            // Keep activeProbeAsset intact if user is mid-probe; otherwise default to top candidate.
            if activeProbeAsset == nil {
                if selectedProbeUUID == nil || !(result.probeCandidates.contains { $0.uuid == selectedProbeUUID }) {
                    selectedProbeUUID = result.probeCandidates.first?.uuid
                }
            }

            if result.pendingRecoveryCount > 0 {
                appendLog("上次中途停下时还有 \(result.pendingRecoveryCount) 张照片的收藏红心没还原，请先点上方按钮恢复。", level: .warning)
            } else if result.localMisalignedCount == 0 && result.cloudCacheMismatchedCount == 0 {
                appendLog("检查完成：共 \(result.totalActiveAssets) 张照片，顺序都已经对齐且同步完毕。", level: .success)
            } else {
                appendLog(
                    "检查完成：共 \(result.totalActiveAssets) 张照片，其中 \(result.localMisalignedCount) 张本地时间错位，\(result.cloudCacheMismatchedCount) 张待同步到 iCloud。",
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

    func alignSelectedProbe() async {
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
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try currentEngine.alignAddedDates(targetUUIDs: [probe.uuid], dryRun: false)
            }.value
            activeProbeAsset = probe
            probeAligned = true
            bannerSuccess = "这张照片的本地时间已改好（共更新 \(updated) 张）。接下来点「打开照片 App」，再点第 3 步让它传上 iCloud。"
            appendLog("已修改 1 张试修照片的本地添加时间。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("修改本地时间失败：\(error.localizedDescription)", level: .error)
        }
    }

    func syncSelectedProbe() async {
        guard let probe = selectedProbeAsset else {
            bannerError = "当前没有选中的试修照片。"
            return
        }
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先点第 2 步打开「照片」App，等几秒后再触发同步。"
            return
        }
        await runSyncFlow(limit: 1, batch: 1, restrictTo: [probe.uuid], markProbeSynced: true)
    }

    // MARK: - Phase B: Full Align & Batch Sync

    func alignAllRemaining() async {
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
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try currentEngine.alignAddedDates(targetUUIDs: nil, dryRun: false)
            }.value
            bannerSuccess = "剩下 \(updated) 张照片的本地时间已全部改好。现在打开「照片」App，再按批次同步上 iCloud 就行。"
            appendLog("全部剩余 \(updated) 张照片的本地添加时间已修改完成。", level: .success)
            await refreshAll()
        } catch {
            bannerError = error.localizedDescription
            appendLog("批量修改本地时间失败：\(error.localizedDescription)", level: .error)
        }
    }

    func runPilotBatch() async {
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先打开 Mac 上的「照片」App，再开始同步。"
            return
        }
        await runSyncFlow(limit: 20, batch: min(20, max(1, batchSize)), restrictTo: nil, markProbeSynced: false)
    }

    func runAllRemainingSync() async {
        checkPhotosRunning()
        guard isPhotosAppRunning else {
            bannerError = "请先打开 Mac 上的「照片」App，再开始同步。"
            return
        }
        await runSyncFlow(limit: 0, batch: max(1, batchSize), restrictTo: nil, markProbeSynced: false)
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

        defer {
            isRunningSync = false
            isPauseRequested = false
            orchestrator = nil
        }

        do {
            let count = try await orch.runSync(
                limit: limit,
                batchSize: batch,
                restrictTo: restrictTo,
                timeoutSeconds: timeout
            ) { update in
                Task { @MainActor [weak self] in
                    self?.liveUpdate = update
                }
            }
            if markProbeSynced {
                probeSyncedOnMac = true
                bannerSuccess = "这张试修照片已经传上 iCloud 且红心已还原。现在可以去 iPhone 上看看它有没有归位！"
            } else {
                bannerSuccess = "本轮已完成并还原 \(count) 张照片。可以切到「确认效果」看看状态。"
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
                bannerSuccess = "已导出排查记录，里面只含统计数字和系统版本，不含你的照片、路径或个人标识。"
            } catch {
                bannerError = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func cleanTemporaryBaseline() {
        do {
            try engine.clearTemporaryState()
            activeProbeAsset = nil
            bannerSuccess = "本地临时记录已清理干净。"
            Task { await refreshAll() }
        } catch {
            bannerError = "清理失败：\(error.localizedDescription)"
        }
    }
}
