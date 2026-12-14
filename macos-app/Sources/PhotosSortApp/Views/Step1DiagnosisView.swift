import PhotosSortCore
import SwiftUI

struct Step1DiagnosisView: View {
    @EnvironmentObject private var vm: AppViewModel

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let report = vm.report {
                if vm.isLibraryAlreadySorted {
                    HStack(spacing: 14) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("你的相册顺序已经很整齐了")
                                .font(.headline)
                            Text("共 \(report.totalActiveAssets) 张照片，本地添加时间和 iCloud 同步记录都已经跟拍摄时间对上了，目前不需要做任何修改。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(16)
                    .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.green.opacity(0.25), lineWidth: 1)
                    )
                }

                LazyVGrid(columns: gridColumns, spacing: 14) {
                    MetricCard(
                        title: "图库照片总数",
                        value: "\(report.totalActiveAssets)",
                        subtitle: "不含隐藏和最近删除",
                        tint: .primary
                    )
                    MetricCard(
                        title: "时间错位的照片",
                        value: "\(report.localMisalignedCount)",
                        subtitle: "已对齐 \(report.localAlignedCount) 张",
                        tint: report.localMisalignedCount > 0 ? .orange : .green
                    )
                    MetricCard(
                        title: "待同步到 iCloud",
                        value: "\(report.cloudCacheMismatchedCount)",
                        subtitle: "已同步 \(report.cloudCacheMatchedCount) 张",
                        tint: report.cloudCacheMismatchedCount > 0 ? .blue : .green
                    )
                    MetricCard(
                        title: "顺序颠倒处",
                        value: vm.inversionStats.map { "\($0.inversions)" } ?? "—",
                        subtitle: vm.inversionStats == nil ? "授予照片权限后显示" : "默认图库相邻颠倒",
                        tint: (vm.inversionStats?.inversions ?? 0) > 0 ? .red : .green
                    )
                }

                GroupBox("这几天导入时混进了最多老照片") {
                    if report.topClusters.isEmpty {
                        Text("没有发现老照片扎堆挤在同一天导入的情况。")
                            .foregroundStyle(.secondary)
                            .padding(12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(report.topClusters) { cluster in
                                HStack {
                                    Text(cluster.importDay)
                                        .font(.body.monospacedDigit().weight(.semibold))
                                    Spacer()
                                    Text("混进了 \(cluster.misplacedCount) 张老照片")
                                        .foregroundStyle(.orange)
                                        .font(.callout.weight(.medium))
                                    Text("· 最早拍于 \(cluster.earliestCaptureDay)")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 12)
                                if cluster.id != report.topClusters.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }

                if !report.probeCandidates.isEmpty {
                    GroupBox("先挑 1 张跨年错位的老照片，用来试修") {
                        VStack(spacing: 0) {
                            ForEach(report.probeCandidates.prefix(6)) { item in
                                let isSelected = vm.selectedProbeAsset?.uuid == item.uuid
                                HStack(spacing: 12) {
                                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("实际拍摄于 \(CoreDataTime.formatLocal(item.dateCreated))")
                                            .font(.callout.monospacedDigit().weight(.medium))
                                        Text("现在被排在 \(CoreDataTime.formatLocal(item.dateAdded))（差了约 \(item.dayDifference) 天）")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if item.favorite == 1 {
                                        Label("原已收藏", systemImage: "heart.fill")
                                            .font(.caption)
                                            .foregroundStyle(.pink)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.selectProbe(item)
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 12)
                                if item.id != report.probeCandidates.prefix(6).last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                }

                GroupBox("Mac 当前的 iCloud 同步队列") {
                    HStack {
                        Text("待上传：\(report.queues.pushRepository)")
                        Spacer()
                        Text("待拉取：\(report.queues.pullQueue)")
                        Spacer()
                        Text("待处理：\(report.queues.recordComputeStatePushQueue)")
                        Spacer()
                        Text("异常隔离：\(report.queues.quarantinedRecords)")
                        Spacer()
                        Text("上次同步：\(report.lastSyncLocalString ?? "未知")")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout.monospacedDigit())
                    .padding(12)
                }

                HStack {
                    Spacer()
                    if vm.isLibraryAlreadySorted {
                        Button("去「确认效果」核对手机") {
                            vm.selectedStep = .verification
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("下一步：备份确认") {
                            vm.selectedStep = .safetyGate
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ContentUnavailableView(
                    "还没有读到相册数据",
                    systemImage: "lock.shield",
                    description: Text("请先回到「准备与权限」，给「归序」开启完全磁盘访问权限，再点右上角刷新。")
                )
            }
        }
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title.bold().monospacedDigit())
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
