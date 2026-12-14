import PhotosSortCore
import SwiftUI

struct Step0EnvironmentView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(spacing: 0) {
                    CheckRow(
                        title: "完全磁盘访问权限",
                        detail: vm.hasFullDiskAccess ? "已开启" : "需在系统设置中勾选「归序」后刷新",
                        ok: vm.hasFullDiskAccess
                    ) {
                        if !vm.hasFullDiskAccess {
                            Button("打开设置") { vm.openSystemSettingsFullDiskAccess() }
                                .controlSize(.small)
                        }
                    }
                    Divider()

                    CheckRow(
                        title: "「照片」完全访问",
                        detail: photosAuthDescription,
                        ok: vm.photosAuth == .authorized
                    ) {
                        if vm.photosAuth == .notDetermined {
                            Button("允许访问") {
                                Task { await vm.requestPhotosAuthorization() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else if vm.photosAuth != .authorized {
                            Button("打开设置") { vm.openSystemSettingsPhotos() }
                                .controlSize(.small)
                        }
                    }
                    Divider()

                    CheckRow(
                        title: "iCloud 照片",
                        detail: vm.hasCloudDB ? "已检测到云端同步记录" : "需在「照片 → 设置 → iCloud」开启",
                        ok: vm.hasCloudDB
                    )
                    Divider()

                    CheckRow(
                        title: "图库数据库",
                        detail: schemaAndIntegrityDetail,
                        ok: (vm.report?.schemaCompatible ?? false) && vm.report?.quickCheckResult == "ok"
                    )
                    Divider()

                    CheckRow(
                        title: "系统照片图库一致",
                        detail: vm.isLibraryMatchingSystemLibrary
                            ? "一致"
                            : "与系统照片图库不一致，请在设置（⌘,）中更改",
                        ok: vm.isLibraryMatchingSystemLibrary
                    )
                    Divider()

                    CheckRow(
                        title: "Mac「照片」App",
                        detail: vm.isPhotosAppRunning ? "运行中（改本地前需退出）" : "已关闭（可改本地）",
                        ok: true,
                        neutral: true
                    ) {
                        if vm.isPhotosAppRunning {
                            Button("退出照片") { vm.quitPhotosAppGracefully() }
                                .controlSize(.small)
                        } else {
                            Button("打开照片") { vm.openPhotosApp() }
                                .controlSize(.small)
                        }
                    }
                }
            }

            HStack {
                Text(vm.libraryPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("下一步：检查乱序") {
                    vm.selectedStep = .diagnosis
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.isEnvironmentReadyForRead)
            }
        }
    }

    private var photosAuthDescription: String {
        switch vm.photosAuth {
        case .authorized: return "已授权"
        case .limited: return "当前为部分访问，请改为「完全访问」"
        case .notDetermined: return "未授权"
        case .denied, .restricted: return "已拒绝，请在系统设置开启"
        }
    }

    private var schemaAndIntegrityDetail: String {
        guard let report = vm.report else { return "等待磁盘权限" }
        if report.schemaCompatible && report.quickCheckResult == "ok" {
            return "结构兼容 · 完整"
        }
        return "\(report.schemaCompatible ? "兼容" : "不兼容") · 自检：\(report.quickCheckResult)"
    }
}

private struct CheckRow<Action: View>: View {
    let title: String
    let detail: String
    let ok: Bool
    var neutral: Bool = false
    @ViewBuilder var action: () -> Action

    init(
        title: String,
        detail: String,
        ok: Bool,
        neutral: Bool = false,
        @ViewBuilder action: @escaping () -> Action = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.ok = ok
        self.neutral = neutral
        self.action = action
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: neutral ? "info.circle.fill" : (ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
                .foregroundStyle(neutral ? Color.accentColor : (ok ? Color.green : Color.orange))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
