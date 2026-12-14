import PhotosSortCore
import SwiftUI

struct Step0EnvironmentView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox {
                VStack(spacing: 0) {
                    CheckRow(
                        title: "完全磁盘访问权限",
                        detail: vm.hasFullDiskAccess
                            ? "已开启，可以读取系统相册数据"
                            : "用来查看相册里的日期记录。打开系统设置后，把「归序」勾选上再点右上角刷新",
                        ok: vm.hasFullDiskAccess
                    ) {
                        if !vm.hasFullDiskAccess {
                            Button("打开系统设置") { vm.openSystemSettingsFullDiskAccess() }
                        }
                    }
                    Divider()

                    CheckRow(
                        title: "「照片」访问权限",
                        detail: photosAuthDescription,
                        ok: vm.photosAuth == .authorized
                    ) {
                        if vm.photosAuth == .notDetermined {
                            Button("允许访问") {
                                Task { await vm.requestPhotosAuthorization() }
                            }
                            .buttonStyle(.borderedProminent)
                        } else if vm.photosAuth != .authorized {
                            Button("打开系统设置") { vm.openSystemSettingsPhotos() }
                        }
                    }
                    Divider()

                    CheckRow(
                        title: "Mac 已开启 iCloud 照片",
                        detail: vm.hasCloudDB
                            ? "已检测到 iCloud 照片同步记录（本工具只查看，绝不改写同步缓存）"
                            : "没找到 iCloud 同步记录，请先在 Mac「照片 → 设置 → iCloud」里打开 iCloud 照片",
                        ok: vm.hasCloudDB
                    )
                    Divider()

                    CheckRow(
                        title: "相册数据库状态",
                        detail: schemaAndIntegrityDetail,
                        ok: (vm.report?.schemaCompatible ?? false) && vm.report?.quickCheckResult == "ok"
                    )
                    Divider()

                    CheckRow(
                        title: "Mac「照片」App 状态",
                        detail: vm.isPhotosAppRunning
                            ? "现在开着。改本地日期前需要先关掉它；开始同步到 iCloud 时再打开"
                            : "现在是关闭状态，可以安全修改本地日期",
                        ok: true,
                        neutral: true
                    ) {
                        if vm.isPhotosAppRunning {
                            Button("退出照片 App") { vm.quitPhotosAppGracefully() }
                        } else {
                            Button("打开照片 App") { vm.openPhotosApp() }
                        }
                    }
                }
            }

            HStack {
                Text("图库位置：\(vm.libraryPath)")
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
        case .authorized: return "已开启完整访问，可以替你安全切换并还原收藏"
        case .limited: return "现在只开了部分访问，请在系统设置里改成「完全访问」"
        case .notDetermined: return "用来触发 iCloud 同步，点右边按钮弹出系统授权框"
        case .denied, .restricted: return "之前被拒绝了，请去系统设置里重新打开"
        }
    }

    private var schemaAndIntegrityDetail: String {
        guard let report = vm.report else { return "开启磁盘权限后会自动检查" }
        if report.schemaCompatible && report.quickCheckResult == "ok" {
            return "数据库完整且兼容当前 macOS 版本"
        }
        return "检测结果：\(report.schemaCompatible ? "结构兼容" : "版本结构不兼容")（自检：\(report.quickCheckResult)）"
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
        HStack(spacing: 12) {
            Image(systemName: neutral ? "info.circle.fill" : (ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
                .font(.title3)
                .foregroundStyle(neutral ? Color.accentColor : (ok ? Color.green : Color.orange))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
        .padding(14)
    }
}
