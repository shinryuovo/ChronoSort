import PhotosSortCore
import SwiftUI

struct Step3ExecutionView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var confirmAllAlignAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if vm.isLibraryAlreadySorted && vm.activeProbeAsset == nil {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("所有照片都已经整理好了")
                            .font(.headline)
                        Text("本地添加时间和 iCloud 同步记录目前都已跟拍摄时间一致，不需要重复执行修复。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("去确认效果") {
                        vm.selectedStep = .verification
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
                .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.green.opacity(0.24), lineWidth: 1)
                )
            } else {
                // Phase A: Single-Photo Trial
                GroupBox("第一步：先拿 1 张老照片试一试") {
                    VStack(alignment: .leading, spacing: 14) {
                        if let probe = vm.selectedProbeAsset {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("试修照片：实际拍于 \(CoreDataTime.formatLocal(probe.dateCreated))")
                                        .font(.callout.monospacedDigit().weight(.semibold))
                                    Text("原本错排在 \(CoreDataTime.formatLocal(probe.dateAdded))（差了约 \(probe.dayDifference) 天）")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !vm.probeAligned {
                                    Button("换一张") { vm.selectedStep = .diagnosis }
                                        .disabled(vm.isRunningSync)
                                } else {
                                    Label("本地已改好", systemImage: "checkmark.circle.fill")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.green)
                                }
                            }
                        } else {
                            Text("当前没有待试修的错位照片。")
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        StepActionRow(
                            number: "1",
                            title: "改好这张照片在 Mac 上的添加时间",
                            subtitle: vm.isPhotosAppRunning
                                ? "需要先关掉 Mac 上的「照片」App 才能修改"
                                : "「照片」App 已关闭，可以直接点右边修改",
                            done: vm.probeAligned
                        ) {
                            if vm.isPhotosAppRunning && !vm.probeAligned {
                                Button("先退出照片 App") { vm.quitPhotosAppGracefully() }
                                    .disabled(vm.isRunningSync)
                            } else {
                                Button(vm.probeAligned ? "已修改" : "修改这张照片") {
                                    Task { await vm.alignSelectedProbe() }
                                }
                                .disabled(!vm.isSafetyGatePassed || vm.isRunningSync || vm.selectedProbeAsset == nil || vm.probeAligned)
                            }
                        }

                        StepActionRow(
                            number: "2",
                            title: "重新打开 Mac 上的「照片」App",
                            subtitle: vm.isPhotosAppRunning
                                ? "「照片」App 已打开，可以继续第 3 步"
                                : "需要让「照片」App 运行着，才能把改动同步到 iCloud",
                            done: vm.probeAligned && vm.isPhotosAppRunning
                        ) {
                            Button(vm.isPhotosAppRunning ? "已打开" : "打开照片 App") {
                                vm.openPhotosApp()
                            }
                            .disabled(vm.isPhotosAppRunning || vm.isRunningSync)
                        }

                        StepActionRow(
                            number: "3",
                            title: "把这张照片的新时间推上 iCloud（会自动还原红心）",
                            subtitle: "临时切换一次收藏红心让系统触发上传，确认传上去了再自动恢复原样",
                            done: vm.probeSyncedOnMac
                        ) {
                            Button(vm.probeSyncedOnMac ? "已同步" : "同步这张照片") {
                                Task { await vm.syncSelectedProbe() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                !vm.isSafetyGatePassed
                                    || vm.isRunningSync
                                    || vm.selectedProbeAsset == nil
                                    || !vm.probeAligned
                                    || !vm.isPhotosAppRunning
                                    || vm.photosAuth != .authorized
                            )
                        }

                        // Crucial iPhone refresh tip
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .foregroundStyle(Color.accentColor)
                                .font(.title3)
                            Text("去 iPhone 看效果的小技巧：手机刚显示「刚刚已同步」那几分钟，照片 App 里可能还停在旧画面。别急，等两三分钟后把手机上的「照片」App 从后台划掉再重新打开，排序切到「添加日期」就能看到它归位了。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                        Toggle(isOn: $vm.probeVerifiedOnIPhone) {
                            Text("我已经在 iPhone「添加日期」里看到这张照片回到正确日期了，解锁批量修复")
                                .font(.callout.weight(.medium))
                        }
                        .disabled(!vm.isSafetyGatePassed)
                    }
                    .padding(10)
                }

                // Phase B: Batch Fix
                GroupBox("第二步：批量修完剩下的照片") {
                    VStack(alignment: .leading, spacing: 14) {
                        StepActionRow(
                            number: "1",
                            title: "改好剩下所有错位照片的本地时间（当前还剩 \(vm.report?.localMisalignedCount ?? 0) 张）",
                            subtitle: vm.isPhotosAppRunning
                                ? "这一步同样需要先关掉 Mac 上的「照片」App"
                                : "「照片」App 已关闭，点右边即可一次改完本地时间",
                            done: (vm.report?.localMisalignedCount ?? 0) == 0
                        ) {
                            if vm.isPhotosAppRunning && (vm.report?.localMisalignedCount ?? 0) > 0 {
                                Button("退出照片 App") { vm.quitPhotosAppGracefully() }
                                    .disabled(!vm.canUnlockFullBatch || vm.isRunningSync)
                            } else {
                                Button("修改全部剩余照片") {
                                    confirmAllAlignAlert = true
                                }
                                .disabled(!vm.canUnlockFullBatch || vm.isRunningSync || (vm.report?.localMisalignedCount ?? 0) == 0)
                            }
                        }

                        StepActionRow(
                            number: "2",
                            title: "分批同步到 iCloud（每批 \(vm.batchSize) 张，逐批还原红心）",
                            subtitle: vm.isPhotosAppRunning
                                ? "建议先试 20 张看速度，稳定后再点「同步全部剩余」"
                                : "请先打开 Mac 上的「照片」App 再开始同步",
                            done: (vm.report?.cloudCacheMismatchedCount ?? 0) == 0
                        ) {
                            HStack(spacing: 8) {
                                if !vm.isPhotosAppRunning {
                                    Button("打开照片 App") { vm.openPhotosApp() }
                                        .disabled(!vm.canUnlockFullBatch || vm.isRunningSync)
                                } else {
                                    Button("先试 20 张") {
                                        Task { await vm.runPilotBatch() }
                                    }
                                    .disabled(!vm.canUnlockFullBatch || vm.isRunningSync || (vm.report?.cloudCacheMismatchedCount ?? 0) == 0)

                                    Button("同步全部剩余") {
                                        Task { await vm.runAllRemainingSync() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!vm.canUnlockFullBatch || vm.isRunningSync || (vm.report?.cloudCacheMismatchedCount ?? 0) == 0)
                                }

                                if vm.isRunningSync {
                                    Button(vm.isPauseRequested ? "等本批还原后停下…" : "安全暂停") {
                                        vm.requestSafePause()
                                    }
                                    .tint(.orange)
                                    .disabled(vm.isPauseRequested)
                                }
                            }
                        }

                        if let update = vm.liveUpdate {
                            VStack(alignment: .leading, spacing: 8) {
                                if update.totalTarget > 0 {
                                    ProgressView(
                                        value: Double(update.totalProcessed),
                                        total: Double(update.totalTarget)
                                    )
                                } else {
                                    ProgressView()
                                }
                                HStack {
                                    Text(update.message)
                                        .font(.callout.monospacedDigit())
                                    Spacer()
                                    Text("待上传队列：\(update.pushQueueCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(10)
                }
                .opacity(vm.canUnlockFullBatch ? 1.0 : 0.6)
            }

            GroupBox("运行记录") {
                if vm.logs.isEmpty {
                    Text("还没有操作记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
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
                    .frame(height: 130)
                }
            }

            HStack {
                Spacer()
                Button("下一步：确认效果") {
                    vm.selectedStep = .verification
                }
            }
        }
        .alert("确认修改剩下全部照片的本地时间？", isPresented: $confirmAllAlignAlert) {
            Button("取消", role: .cancel) {}
            Button("确认修改", role: .destructive) {
                Task { await vm.alignAllRemaining() }
            }
        } message: {
            Text("这会把剩下的 \(vm.report?.localMisalignedCount ?? 0) 张错位照片的本地添加日期改成它们的实际拍摄时间。请确认 Mac「照片」App 已经关掉，且备份都在。")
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

private struct StepActionRow<Action: View>: View {
    let number: String
    let title: String
    let subtitle: String
    let done: Bool
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.14))
                    .frame(width: 26, height: 26)
                if done {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                } else {
                    Text(number)
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
    }
}
