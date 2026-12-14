import SwiftUI

struct Step4VerificationView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        let macPassed = vm.isMacAutoVerificationPassed
        let allDone = vm.isAllVerificationConfirmed

        VStack(alignment: .leading, spacing: 14) {
            if let report = vm.report {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: macPassed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(macPassed ? Color.green : Color.orange)
                            Text(macPassed ? "Mac 端自动校验通过" : "Mac 端自动校验未通过（尚未全部完成）")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(macPassed ? Color.green : Color.orange)
                            Spacer()
                            if !macPassed {
                                Button("前往修复") {
                                    vm.selectedStep = .execution
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Divider()

                        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                            GridRow {
                                Text("本地已对齐").foregroundStyle(.secondary)
                                Text("\(report.localAlignedCount) / \(report.totalActiveAssets)")
                                    .font(.callout.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(report.localMisalignedCount == 0 ? Color.green : Color.orange)
                            }
                            GridRow {
                                Text("iCloud 已同步").foregroundStyle(.secondary)
                                Text("\(report.cloudCacheMatchedCount) / \(report.cloudCacheTotal)")
                                    .font(.callout.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(report.cloudCacheMismatchedCount == 0 ? Color.green : Color.orange)
                            }
                            GridRow {
                                Text("同步队列").foregroundStyle(.secondary)
                                Text(report.queues.total == 0
                                     ? "0（空闲）"
                                     : "\(report.queues.total) 项（上传 \(report.queues.pushRepository) · 拉取 \(report.queues.pullQueue) · 处理 \(report.queues.recordComputeStatePushQueue) · 隔离 \(report.queues.quarantinedRecords)）")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(report.queues.total == 0 ? Color.green : Color.orange)
                            }
                            if let base = report.baselineSummary {
                                GridRow {
                                    Text("基线核对").foregroundStyle(.secondary)
                                    Text("拍摄时间变动 \(base.captureChangedCount) · 收藏差异 \(base.localFavoriteDiffCount)")
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(
                                            (base.captureChangedCount == 0 && base.localFavoriteDiffCount == 0)
                                                ? Color.green : Color.orange
                                        )
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(8)
                } label: {
                    Text("Mac 端自动校验")
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: macPassed ? "hand.tap.fill" : "lock.fill")
                            .foregroundStyle(macPassed ? Color.secondary : Color.orange)
                        Text(
                            macPassed
                                ? "以下项无法机器自动检测，仅支持本地人工核对后手动勾选。"
                                : "需先通过上方 Mac 端自动校验后才可勾选（以下项无法机器自动检测，仅支持本地人工核对）。"
                        )
                        .font(.caption)
                        .foregroundStyle(macPassed ? Color.secondary : Color.orange)
                        Spacer()
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("iPhone「照片」重启后，按「添加日期」排序正常", isOn: $vm.verifiedIPhoneDateAdded)
                        Divider()
                        Toggle("微信「最近项目」选图顺序正常", isOn: $vm.verifiedWeChatRecents)
                        Divider()
                        Toggle("抖音「最近项目」选图顺序正常", isOn: $vm.verifiedDouyinRecents)
                    }
                    .disabled(!macPassed)
                    .opacity(macPassed ? 1 : 0.5)
                }
                .padding(10)
            } label: {
                Text("手机端人工验收")
            }

            // Final verdict banner
            HStack(spacing: 10) {
                Image(systemName: allDone ? "checkmark.seal.fill" : (macPassed ? "clock.fill" : "xmark.circle.fill"))
                    .font(.title3)
                    .foregroundStyle(allDone ? Color.green : (macPassed ? Color.accentColor : Color.orange))
                Text(
                    allDone
                        ? "全部验收成功：Mac 端校验与手机端核对均已完成。"
                        : (macPassed
                            ? "Mac 端修复成功，请完成上方 3 项手机端人工核对。"
                            : "尚未完成修复流程，暂未验收成功。")
                )
                .font(.callout.weight(.medium))
                Spacer()
            }
            .padding(12)
            .background(
                (allDone ? Color.green : (macPassed ? Color.accentColor : Color.orange)).opacity(0.09),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke((allDone ? Color.green : (macPassed ? Color.accentColor : Color.orange)).opacity(0.26), lineWidth: 1)
            )

            HStack(spacing: 10) {
                Button {
                    vm.exportRedactedDiagnosticReport()
                } label: {
                    Label("导出排查记录…", systemImage: "square.and.arrow.up")
                }
                .disabled(vm.report == nil)

                Button(role: .destructive) {
                    vm.cleanTemporaryBaseline()
                } label: {
                    Label("清理临时记录", systemImage: "trash")
                }
                .disabled(vm.isRunningSync || (vm.report?.pendingRecoveryCount ?? 0) > 0)

                Spacer()
            }
        }
    }
}
