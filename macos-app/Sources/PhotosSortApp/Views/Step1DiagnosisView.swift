import PhotosSortCore
import SwiftUI

struct Step1DiagnosisView: View {
    @EnvironmentObject private var vm: AppViewModel

    @State private var inlineFilter: IssueFilterKind = .all
    @State private var inspectingItem: AssetIssueItem?
    @State private var fullSheetFilter: IssueFilterKind?
    @State private var showTolerancePopover = false

    private let inlinePreviewLimit = 8

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report = vm.report {
                if vm.isLibraryAlreadySorted {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(.green)
                        Text(
                            report.ignoredSmallDiffCount > 0
                                ? "已全部对齐并同步（已忽略 \(report.ignoredSmallDiffCount) 张微小偏差）"
                                : "已全部对齐并同步，无需修改"
                        )
                        .font(.callout.weight(.medium))
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.green.opacity(0.24), lineWidth: 1)
                    )
                }

                // Compact tolerance bar
                HStack(spacing: 8) {
                    Text("判定阈值：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(vm.formattedToleranceSummary)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(vm.ignoreSmallMisalignment ? Color.accentColor : .primary)
                    if report.ignoredSmallDiffCount > 0 {
                        Text("· 已忽略 \(report.ignoredSmallDiffCount) 张")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    Button("调整") {
                        showTolerancePopover = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(vm.isRunningSync)
                    .popover(isPresented: $showTolerancePopover, arrowEdge: .bottom) {
                        MisalignmentTolerancePopover()
                            .environmentObject(vm)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                LazyVGrid(columns: gridColumns, spacing: 12) {
                    MetricCard(
                        title: "照片总数",
                        value: "\(report.totalActiveAssets)",
                        subtitle: "活跃资源",
                        tint: .primary
                    )
                    MetricCard(
                        title: "本地错位",
                        value: "\(report.localMisalignedCount)",
                        subtitle: report.localMisalignedCount > 0 ? "查看明细" : "全部对齐",
                        tint: report.localMisalignedCount > 0 ? .orange : .green,
                        action: report.localMisalignedCount > 0 ? { fullSheetFilter = .localMisaligned } : nil
                    )
                    MetricCard(
                        title: "待同步 iCloud",
                        value: "\(report.cloudCacheMismatchedCount)",
                        subtitle: report.cloudCacheMismatchedCount > 0 ? "查看明细" : "全部同步",
                        tint: report.cloudCacheMismatchedCount > 0 ? .blue : .green,
                        action: report.cloudCacheMismatchedCount > 0 ? { fullSheetFilter = .cloudMismatched } : nil
                    )
                    MetricCard(
                        title: "顺序颠倒",
                        value: vm.inversionStats.map { "\($0.inversions)" } ?? "—",
                        subtitle: vm.inversionStats == nil ? "需照片权限" : "相邻倒序",
                        tint: (vm.inversionStats?.inversions ?? 0) > 0 ? .red : .green
                    )
                }

                if !report.issueItems.isEmpty {
                    let filtered = report.issueItems.filter { inlineFilter.matches($0) }
                    GroupBox("异常照片（\(report.issueItems.count)）") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Picker("筛选", selection: $inlineFilter) {
                                    Text("全部（\(report.issueItems.count)）").tag(IssueFilterKind.all)
                                    Text("本地错位（\(report.localMisalignedCount)）").tag(IssueFilterKind.localMisaligned)
                                    Text("待同步（\(report.cloudCacheMismatchedCount)）").tag(IssueFilterKind.cloudMismatched)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(maxWidth: 340)

                                Spacer()

                                Button(filtered.count > inlinePreviewLimit ? "全部 \(filtered.count) 张…" : "搜索") {
                                    fullSheetFilter = inlineFilter
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 6)

                            if filtered.isEmpty {
                                Text("无符合条件的照片")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(10)
                            } else {
                                VStack(spacing: 0) {
                                    let previewSlice = Array(filtered.prefix(inlinePreviewLimit))
                                    ForEach(previewSlice) { item in
                                        AssetIssueRowView(
                                            item: item,
                                            isSelectedProbe: false,
                                            onInspect: { inspectingItem = item },
                                            onSelectProbe: nil
                                        )
                                        if item.id != previewSlice.last?.id {
                                            Divider()
                                        }
                                    }
                                }

                                if filtered.count > inlinePreviewLimit {
                                    Divider()
                                    HStack {
                                        Text("显示前 \(inlinePreviewLimit) / \(filtered.count) 张")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("查看全部…") {
                                            fullSheetFilter = inlineFilter
                                        }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                }
                            }
                        }
                        .padding(.bottom, 4)
                    }
                }

                if !report.topClusters.isEmpty {
                    GroupBox("集中错位日期") {
                        VStack(spacing: 0) {
                            ForEach(report.topClusters) { cluster in
                                HStack {
                                    Text(cluster.importDay)
                                        .font(.callout.monospacedDigit().weight(.medium))
                                    Spacer()
                                    Text("\(cluster.misplacedCount) 张")
                                        .foregroundStyle(.orange)
                                        .font(.callout.monospacedDigit().weight(.medium))
                                    Text("· 最早拍于 \(cluster.earliestCaptureDay)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 7)
                                .padding(.horizontal, 10)
                                if cluster.id != report.topClusters.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }

                // Compact iCloud queue strip
                HStack(spacing: 14) {
                    Text("iCloud 队列")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("上传 \(report.queues.pushRepository)")
                    Text("拉取 \(report.queues.pullQueue)")
                    Text("处理 \(report.queues.recordComputeStatePushQueue)")
                    Text("隔离 \(report.queues.quarantinedRecords)")
                    Spacer()
                    Text("上次同步：\(report.lastSyncLocalString ?? "未知")")
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    Spacer()
                    if vm.isLibraryAlreadySorted {
                        Button("前往确认效果") { vm.selectedStep = .verification }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("下一步：备份确认") { vm.selectedStep = .safetyGate }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ContentUnavailableView(
                    "未读取到图库",
                    systemImage: "lock.shield",
                    description: Text("请先在「权限检查」开启完全磁盘访问权限并刷新。")
                )
            }
        }
        .sheet(item: $inspectingItem) { item in
            AssetDetailSheet(item: item)
                .environmentObject(vm)
        }
        .sheet(item: $fullSheetFilter) { initialFilter in
            if let report = vm.report {
                AssetIssuesFullSheet(items: report.issueItems, initialFilter: initialFilter)
                    .environmentObject(vm)
            }
        }
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color
    var action: (() -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    (action != nil && isHovering) ? tint.opacity(0.45) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )

        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
        } else {
            content
        }
    }
}
