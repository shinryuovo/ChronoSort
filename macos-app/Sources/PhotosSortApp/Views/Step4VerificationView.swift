import SwiftUI

struct Step4VerificationView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let report = vm.report {
                GroupBox("Mac 当前状态") {
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                        GridRow {
                            Text("本地已对齐 / 总数").foregroundStyle(.secondary)
                            Text("\(report.localAlignedCount) / \(report.totalActiveAssets)")
                                .font(.body.monospacedDigit().weight(.semibold))
                        }
                        GridRow {
                            Text("已同步到 iCloud 缓存").foregroundStyle(.secondary)
                            Text("\(report.cloudCacheMatchedCount) / \(report.cloudCacheTotal)")
                                .font(.body.monospacedDigit().weight(.semibold))
                        }
                        GridRow {
                            Text("未完成的同步队列").foregroundStyle(.secondary)
                            Text(report.queues.total == 0
                                 ? "全部归零（0）"
                                 : "还有 \(report.queues.total) 项（待上传 \(report.queues.pushRepository)、待拉取 \(report.queues.pullQueue)、待处理 \(report.queues.recordComputeStatePushQueue)、隔离 \(report.queues.quarantinedRecords)）")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(report.queues.total == 0 ? .green : .orange)
                        }
                        if let base = report.baselineSummary {
                            GridRow {
                                Text("原始记录核对").foregroundStyle(.secondary)
                                Text("原拍摄日期变动 \(base.captureChangedCount) 张｜原收藏红心还原 \(base.cacheFavoriteMatchedCount)/\(base.totalRecorded)")
                                    .font(.body.monospacedDigit())
                            }
                        }
                    }
                    .padding(10)
                }
            }

            GroupBox("逐项打勾验收") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("1. Mac 端：全部照片都已对齐、原收藏红心都还原了，同步队列全部为 0", isOn: $vm.verifiedMacQueuesZero)
                    Divider()
                    Toggle("2. iPhone 系统图库：同步完重启照片 App 后，排序选「添加日期」，原本乱成一团的那几天已经跟「拍摄日期」顺序一致", isOn: $vm.verifiedIPhoneDateAdded)
                    Divider()
                    Toggle("3. 微信选图：直接点开默认「最近项目」（不切相簿、不清微信），照片已经按真实拍摄时间排好", isOn: $vm.verifiedWeChatRecents)
                    Divider()
                    Toggle("4. 抖音选图：直接点开默认「最近项目 → 全部」，顺序跟系统相册一致", isOn: $vm.verifiedDouyinRecents)
                }
                .padding(12)
            }

            HStack(spacing: 12) {
                Button {
                    vm.exportRedactedDiagnosticReport()
                } label: {
                    Label("导出脱敏排查记录…", systemImage: "square.and.arrow.up")
                }
                .disabled(vm.report == nil)

                Button(role: .destructive) {
                    vm.cleanTemporaryBaseline()
                } label: {
                    Label("清理本地临时记录", systemImage: "trash")
                }
                .disabled(vm.isRunningSync || (vm.report?.pendingRecoveryCount ?? 0) > 0)

                Spacer()
            }
        }
    }
}
