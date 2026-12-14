import PhotosSortCore
import SwiftUI

private enum ExecutionStage: Equatable {
    case needsEnvironment
    case needsPhotosAuth
    case needsLibraryMatch
    case needsSafetyGate
    case alreadySorted
    case syncing
    case waitingCloudQueuesForLocalWrite
    case phaseA_NoProbe
    case phaseA_QuitPhotos
    case phaseA_AlignProbe
    case phaseA_OpenPhotos
    case phaseA_SyncProbe
    case phaseA_VerifyOnIPhone
    case phaseB_QuitPhotos
    case phaseB_AlignAll
    case phaseB_OpenPhotos
    case phaseB_SyncRemaining
    case completed

    var scrollAnchorID: String {
        switch self {
        case .syncing:
            return "exec-sync"
        case .waitingCloudQueuesForLocalWrite:
            return "exec-queue"
        case .phaseA_NoProbe:
            return "exec-phase-a"
        case .phaseA_QuitPhotos, .phaseA_AlignProbe:
            return "exec-a-1"
        case .phaseA_OpenPhotos:
            return "exec-a-2"
        case .phaseA_SyncProbe:
            return "exec-a-3"
        case .phaseA_VerifyOnIPhone:
            return "exec-a-4"
        case .phaseB_QuitPhotos, .phaseB_AlignAll:
            return "exec-b-1"
        case .phaseB_OpenPhotos, .phaseB_SyncRemaining:
            return "exec-b-2"
        default:
            return "page-top"
        }
    }
}

struct Step3ExecutionView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var confirmAllAlignAlert = false
    @State private var showPhotoPicker = false
    @State private var previewAsset: AssetRow?
    @State private var probeMetadata: AssetPreviewMetadata?
    @State private var expandDonePhaseA = false
    @State private var showLogs = false

    private var currentStage: ExecutionStage {
        if vm.isRunningSync { return .syncing }
        if !vm.isEnvironmentReadyForRead { return .needsEnvironment }
        if vm.photosAuth != .authorized { return .needsPhotosAuth }
        if !vm.isLibraryMatchingSystemLibrary { return .needsLibraryMatch }
        if vm.isLibraryAlreadySorted && vm.activeProbeAsset == nil { return .alreadySorted }
        if !vm.isSafetyGatePassed { return .needsSafetyGate }

        if !vm.probeVerifiedOnIPhone {
            guard vm.selectedProbeAsset != nil else { return .phaseA_NoProbe }
            if !vm.isSelectedProbeLocallyAligned {
                if vm.hasPendingCloudQueues { return .waitingCloudQueuesForLocalWrite }
                return vm.isPhotosAppRunning ? .phaseA_QuitPhotos : .phaseA_AlignProbe
            }
            if !vm.isSelectedProbeCloudSynced {
                return vm.isPhotosAppRunning ? .phaseA_SyncProbe : .phaseA_OpenPhotos
            }
            return .phaseA_VerifyOnIPhone
        }

        let localRemaining = vm.report?.localMisalignedCount ?? 0
        let cloudRemaining = vm.report?.cloudCacheMismatchedCount ?? 0
        if localRemaining > 0 {
            if vm.hasPendingCloudQueues { return .waitingCloudQueuesForLocalWrite }
            return vm.isPhotosAppRunning ? .phaseB_QuitPhotos : .phaseB_AlignAll
        }
        if cloudRemaining > 0 {
            return vm.isPhotosAppRunning ? .phaseB_SyncRemaining : .phaseB_OpenPhotos
        }
        return .completed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let blocker = blockingContent {
                blocker
            } else {
                if vm.hasPendingCloudQueues && !vm.isRunningSync {
                    queueWaitBar
                        .id("exec-queue")
                }

                if vm.isRunningSync {
                    if let update = vm.liveUpdate {
                        LiveSyncPipelineView(
                            update: update,
                            isRunning: true,
                            isPauseRequested: vm.isPauseRequested,
                            photosAuth: vm.photosAuth,
                            onPause: { vm.requestSafePause() }
                        )
                        .id("exec-sync")
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在准备同步…").font(.callout)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .id("exec-sync")
                    }
                }

                phaseACard
                    .id("exec-phase-a")

                phaseBCard
                    .id("exec-phase-b")

                logsDisclosure
            }
        }
        .onAppear {
            let anchor = currentStage.scrollAnchorID
            if anchor != "page-top" {
                vm.scrollTo(anchor)
            }
        }
        .onChange(of: currentStage) { _, newStage in
            vm.scrollTo(newStage.scrollAnchorID)
        }
        .sheet(isPresented: $showPhotoPicker) {
            ProbePhotoPickerSheet()
                .environmentObject(vm)
        }
        .sheet(item: $previewAsset) { asset in
            PhotoQuickPreviewSheet(
                asset: asset,
                wrongAddedDate: vm.displayWrongAddedDate(for: asset),
                photosAuth: vm.photosAuth
            )
        }
        .alert("修改剩余 \(vm.report?.localMisalignedCount ?? 0) 张本地时间？", isPresented: $confirmAllAlignAlert) {
            Button("取消", role: .cancel) {}
            Button("确认修改", role: .destructive) {
                Task { await vm.alignAllRemaining() }
            }
        } message: {
            Text("修改前将自动存档，可在「存档恢复」撤回。请确认「照片」已退出且队列归零。")
        }
    }

    // MARK: - Blocking / Completed States

    private var blockingContent: AnyView? {
        switch currentStage {
        case .needsEnvironment:
            return AnyView(
                StatusActionCard(
                    icon: "lock.shield",
                    color: .orange,
                    title: "未完成权限检查",
                    subtitle: "需先授予完全磁盘访问权限并检测到 iCloud 照片"
                ) {
                    Button("前往权限检查") { vm.selectedStep = .environment }
                        .buttonStyle(.borderedProminent)
                }
            )

        case .needsPhotosAuth:
            return AnyView(
                StatusActionCard(
                    icon: "photo.badge.exclamationmark",
                    color: .orange,
                    title: "需要「照片」完全访问权限",
                    subtitle: "用于读取缩略图及触发 iCloud 同步"
                ) {
                    if vm.photosAuth == .notDetermined {
                        Button("允许访问") { Task { await vm.requestPhotosAuthorization() } }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("打开系统设置") { vm.openSystemSettingsPhotos() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            )

        case .needsLibraryMatch:
            return AnyView(
                StatusActionCard(
                    icon: "externaldrive.badge.exclamationmark",
                    color: .red,
                    title: "图库与系统照片图库不一致",
                    subtitle: "请在设置（⌘,）中切回系统照片图库"
                ) {
                    Button("查看权限检查") { vm.selectedStep = .environment }
                        .buttonStyle(.borderedProminent)
                }
            )

        case .needsSafetyGate:
            let checked = [vm.confirmedOfflineBackup, vm.confirmedNotJustSQLite, vm.confirmedUnofficialRisk].filter { $0 }.count
            return AnyView(
                StatusActionCard(
                    icon: "checklist",
                    color: .orange,
                    title: "请先完成备份确认（\(checked)/3）",
                    subtitle: "勾选全部 3 项后解锁修复"
                ) {
                    Button("前往备份确认") { vm.selectedStep = .safetyGate }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                }
            )

        case .alreadySorted, .completed:
            return AnyView(
                StatusActionCard(
                    icon: "checkmark.seal.fill",
                    color: .green,
                    title: "全部照片已对齐并同步",
                    subtitle: "可在手机「照片」、微信、抖音中核对效果"
                ) {
                    Button("前往确认效果") { vm.selectedStep = .verification }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                }
            )

        default:
            return nil
        }
    }

    // MARK: - Queue Wait Bar

    private var queueWaitBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(.orange)
            Text("iCloud 队列尚有 \(vm.report?.queues.total ?? 0) 项，等待归零后再改本地时间")
                .font(.callout)
            Spacer()
            if !vm.isPhotosAppRunning {
                Button("打开照片") { vm.openPhotosApp() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Button("刷新") { Task { await vm.refreshAll() } }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Phase 1: Single-Photo Trial

    private var phaseACard: some View {
        let step1Done = vm.isSelectedProbeLocallyAligned
        let step2Done = step1Done && (vm.isPhotosAppRunning || vm.isSelectedProbeCloudSynced)
        let step3Done = vm.isSelectedProbeCloudSynced
        let step4Done = vm.probeVerifiedOnIPhone

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: step4Done ? "checkmark.circle.fill" : "1.circle.fill")
                        .foregroundStyle(step4Done ? .green : Color.accentColor)
                    Text("单张试修")
                        .font(.headline)
                    if step4Done {
                        Text("已确认归位")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    if step4Done {
                        Button(expandDonePhaseA ? "收起" : "展开") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                expandDonePhaseA.toggle()
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if !step4Done || expandDonePhaseA {
                    if let probe = vm.selectedProbeAsset {
                        compactProbeBar(probe: probe)
                    } else {
                        HStack {
                            Text("未选择试修照片")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("选择照片") { showPhotoPicker = true }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                        .padding(8)
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    }

                    let a1Active = currentStage == .phaseA_QuitPhotos || currentStage == .phaseA_AlignProbe
                    ExecStepRow(
                        number: "1",
                        title: "修改本地时间",
                        subtitle: step1Done ? "已对齐（已自动存档）" : (vm.isPhotosAppRunning ? "需先退出「照片」" : "「照片」已关闭"),
                        state: step1Done ? .done : (a1Active ? .active : .upcoming)
                    ) {
                        if step1Done {
                            DoneTag("已完成")
                        } else if vm.isPhotosAppRunning {
                            actionButton("退出照片 App", prominent: a1Active) {
                                vm.quitPhotosAppGracefully()
                            }
                            .disabled(vm.isRunningSync)
                        } else {
                            actionButton("修改此照片", prominent: a1Active) {
                                Task { await vm.alignSelectedProbe() }
                            }
                            .disabled(
                                vm.isBusy
                                    || vm.isRunningSync
                                    || vm.selectedProbeAsset == nil
                                    || vm.hasPendingCloudQueues
                                    || !vm.isLibraryMatchingSystemLibrary
                            )
                        }
                    }
                    .id("exec-a-1")

                    let a2Active = currentStage == .phaseA_OpenPhotos
                    ExecStepRow(
                        number: "2",
                        title: "打开「照片」App",
                        subtitle: step2Done ? "运行中" : "需打开以触发 iCloud 同步",
                        state: step2Done ? .done : (a2Active ? .active : .upcoming)
                    ) {
                        if step2Done {
                            DoneTag("已打开")
                        } else {
                            actionButton("打开照片 App", prominent: a2Active) {
                                vm.openPhotosApp()
                            }
                            .disabled(vm.isPhotosAppRunning || vm.isRunningSync)
                        }
                    }
                    .id("exec-a-2")

                    let a3Active = currentStage == .phaseA_SyncProbe || (currentStage == .syncing && !vm.canUnlockFullBatch)
                    ExecStepRow(
                        number: "3",
                        title: "同步到 iCloud",
                        subtitle: step3Done ? "已同步并还原收藏" : "切换并自动还原收藏以推送",
                        state: step3Done ? .done : (a3Active ? .active : .upcoming)
                    ) {
                        if step3Done {
                            DoneTag("已同步")
                        } else {
                            actionButton("同步此照片", prominent: a3Active) {
                                Task { await vm.syncSelectedProbe() }
                            }
                            .disabled(
                                vm.isBusy
                                    || vm.isRunningSync
                                    || vm.selectedProbeAsset == nil
                                    || !step1Done
                                    || !vm.isPhotosAppRunning
                                    || vm.photosAuth != .authorized
                            )
                        }
                    }
                    .id("exec-a-3")

                    let a4Active = currentStage == .phaseA_VerifyOnIPhone
                    let targetMonth = formatYearMonth(vm.selectedProbeAsset?.dateCreated)
                    ExecStepRow(
                        number: "4",
                        title: "手机确认归位",
                        subtitle: "重启手机「照片」→ 按「添加日期」核对 \(targetMonth)",
                        state: step4Done ? .done : (a4Active ? .active : .upcoming)
                    ) {
                        if a4Active && !step4Done {
                            Button("确认已归位") {
                                vm.probeVerifiedOnIPhone = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                        } else {
                            Toggle("已确认", isOn: $vm.probeVerifiedOnIPhone)
                                .toggleStyle(.checkbox)
                                .disabled(!vm.isSafetyGatePassed)
                        }
                    }
                    .id("exec-a-4")
                }
            }
            .padding(6)
        }
    }

    private func compactProbeBar(probe: AssetRow) -> some View {
        let wrongAdded = vm.displayWrongAddedDate(for: probe)
        return HStack(spacing: 10) {
            PhotoThumbnailView(
                uuid: probe.uuid,
                photosAuth: vm.photosAuth,
                size: CGSize(width: 48, height: 48),
                cornerRadius: 8,
                isFavorite: probe.favorite == 1,
                onMetadataLoaded: { probeMetadata = $0 },
                onTap: { previewAsset = probe }
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(resolveDisplayFilename(asset: probe, metadata: probeMetadata))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    Text(formatShortDay(wrongAdded))
                        .foregroundStyle(.orange)
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(formatShortDay(probe.dateCreated))
                        .foregroundStyle(.green)
                    Text("· 差 \(probe.formattedTimeDifference)")
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button("大图") { previewAsset = probe }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                if !vm.isSelectedProbeLocallyAligned {
                    Button("换一张") { showPhotoPicker = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(vm.isRunningSync)
                }
            }
        }
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Phase 2: Batch Fix

    private var phaseBCard: some View {
        let localRemaining = vm.report?.localMisalignedCount ?? 0
        let cloudRemaining = vm.report?.cloudCacheMismatchedCount ?? 0
        let unlocked = vm.canUnlockFullBatch
        let step1Done = localRemaining == 0
        let step2Done = localRemaining == 0 && cloudRemaining == 0

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: step2Done ? "checkmark.circle.fill" : (unlocked ? "2.circle.fill" : "lock.fill"))
                        .foregroundStyle(step2Done ? .green : (unlocked ? Color.accentColor : .secondary))
                    Text("批量修复")
                        .font(.headline)
                        .foregroundStyle(unlocked ? .primary : .secondary)
                    Spacer()
                    if !unlocked {
                        Text("完成单张试修后解锁")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("本地待改 \(localRemaining) · 待同步 \(cloudRemaining)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if unlocked {
                    let upcoming = vm.upcomingBatchIssueItems
                    if !upcoming.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(upcoming) { item in
                                    PhotoThumbnailView(
                                        uuid: item.asset.uuid,
                                        photosAuth: vm.photosAuth,
                                        size: CGSize(width: 44, height: 44),
                                        cornerRadius: 6,
                                        isFavorite: item.asset.favorite == 1,
                                        highlightBorderColor: item.localMisaligned ? .orange.opacity(0.7) : .blue.opacity(0.7),
                                        onTap: { previewAsset = item.asset }
                                    )
                                }
                            }
                        }
                    }

                    let b1Active = currentStage == .phaseB_QuitPhotos || currentStage == .phaseB_AlignAll
                    ExecStepRow(
                        number: "1",
                        title: "修改剩余本地时间（\(localRemaining) 张）",
                        subtitle: step1Done ? "全部已对齐" : (vm.isPhotosAppRunning ? "需先退出「照片」" : "修改前自动存档"),
                        state: step1Done ? .done : (b1Active ? .active : .upcoming)
                    ) {
                        if step1Done {
                            DoneTag("已完成")
                        } else if vm.isPhotosAppRunning {
                            actionButton("退出照片 App", prominent: b1Active) {
                                vm.quitPhotosAppGracefully()
                            }
                            .disabled(vm.isRunningSync)
                        } else {
                            actionButton("修改全部（\(localRemaining)）", prominent: b1Active) {
                                confirmAllAlignAlert = true
                            }
                            .disabled(vm.isBusy || vm.isRunningSync || vm.hasPendingCloudQueues || !vm.isLibraryMatchingSystemLibrary)
                        }
                    }
                    .id("exec-b-1")

                    let b2Active = currentStage == .phaseB_OpenPhotos || currentStage == .phaseB_SyncRemaining || (currentStage == .syncing && unlocked)
                    ExecStepRow(
                        number: "2",
                        title: "分批同步 iCloud（\(cloudRemaining) 张，每批 \(vm.batchSize) 张）",
                        subtitle: step2Done ? "全部已同步" : (vm.isPhotosAppRunning ? "可随时点安全暂停" : "需先打开「照片」"),
                        state: step2Done ? .done : (b2Active ? .active : .upcoming)
                    ) {
                        if step2Done {
                            DoneTag("已同步")
                        } else if !vm.isPhotosAppRunning {
                            actionButton("打开照片 App", prominent: b2Active) {
                                vm.openPhotosApp()
                            }
                            .disabled(vm.isRunningSync)
                        } else {
                            HStack(spacing: 6) {
                                if cloudRemaining > 20 {
                                    Button("试 20 张") {
                                        Task { await vm.runPilotBatch() }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(vm.isRunningSync || cloudRemaining == 0)
                                }
                                actionButton("同步全部", prominent: b2Active) {
                                    Task { await vm.runAllRemainingSync() }
                                }
                                .disabled(vm.isRunningSync || cloudRemaining == 0)
                            }
                        }
                    }
                    .id("exec-b-2")
                }
            }
            .padding(6)
        }
    }

    // MARK: - Logs

    private var logsDisclosure: some View {
        DisclosureGroup(isExpanded: $showLogs) {
            if vm.logs.isEmpty {
                Text("暂无记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(vm.logs.reversed()) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(line.timestamp)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(line.text)
                                    .font(.caption)
                                    .foregroundStyle(color(for: line.level))
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(height: 120)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .padding(.top, 6)
            }
        } label: {
            Text("运行日志（\(vm.logs.count)）")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Helpers

    @ViewBuilder
    private func actionButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func color(for level: LogLine.Level) -> Color {
        switch level {
        case .info: return .primary
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

// MARK: - Compact Subviews

private struct StatusActionCard<Action: View>: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }

            Spacer()
            action()
        }
        .padding(14)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(color.opacity(0.28), lineWidth: 1)
        )
    }
}

private enum ExecRowState {
    case done, active, upcoming
}

private struct ExecStepRow<Action: View>: View {
    let number: String
    let title: String
    let subtitle: String
    let state: ExecRowState
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(circleFill)
                    .frame(width: 22, height: 22)
                if state == .done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text(number)
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(state == .active ? .white : .secondary)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(state == .active ? .semibold : .regular))
                    .foregroundStyle(state == .upcoming ? .secondary : .primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(rowFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(state == .active ? Color.accentColor.opacity(0.4) : Color.clear, lineWidth: 1)
        )
    }

    private var circleFill: Color {
        switch state {
        case .done: return .green
        case .active: return .accentColor
        case .upcoming: return Color.primary.opacity(0.10)
        }
    }

    private var rowFill: Color {
        switch state {
        case .done: return Color.green.opacity(0.04)
        case .active: return Color.accentColor.opacity(0.07)
        case .upcoming: return Color.clear
        }
    }
}

private struct DoneTag: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.green.opacity(0.10), in: Capsule())
    }
}
