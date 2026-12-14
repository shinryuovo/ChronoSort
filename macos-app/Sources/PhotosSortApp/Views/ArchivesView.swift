import PhotosSortCore
import SwiftUI

struct ArchivesView: View {
    @EnvironmentObject private var vm: AppViewModel

    @State private var archivePendingRename: LibraryArchiveSummary?
    @State private var renameDraft = ""

    @State private var archivePendingExport: LibraryArchiveSummary?
    @State private var exportPassphrase = ""
    @State private var exportPassphraseConfirm = ""
    @State private var exportValidationError: String?

    @State private var importPendingURL: URL?
    @State private var importPassphrase = ""

    @State private var archivePendingRestore: LibraryArchiveSummary?
    @State private var archivePendingDelete: LibraryArchiveSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button {
                    Task { await vm.createManualArchive() }
                } label: {
                    Label("新建存档", systemImage: "lock.doc.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.hasFullDiskAccess || vm.isBusy || vm.isRunningSync)

                Button {
                    startImportFlow()
                } label: {
                    Label("导入…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .disabled(vm.isBusy || vm.isRunningSync)

                Spacer()

                Text("共 \(vm.archives.count) 份")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if vm.archives.isEmpty {
                GroupBox {
                    ContentUnavailableView(
                        "暂无存档",
                        systemImage: "lock.shield",
                        description: Text("每次修改前会自动保存本机加密存档，也可手动新建。")
                    )
                    .padding(.vertical, 20)
                }
            } else {
                GroupBox("存档列表") {
                    VStack(spacing: 0) {
                        ForEach(vm.archives) { archive in
                            ArchiveRow(
                                archive: archive,
                                isSelected: vm.selectedArchiveID == archive.id,
                                onSelect: {
                                    Task { await vm.selectArchive(archive.id) }
                                },
                                onRename: {
                                    renameDraft = archive.name
                                    archivePendingRename = archive
                                },
                                onExport: {
                                    exportPassphrase = ""
                                    exportPassphraseConfirm = ""
                                    exportValidationError = nil
                                    archivePendingExport = archive
                                },
                                onDelete: {
                                    archivePendingDelete = archive
                                }
                            )
                            if archive.id != vm.archives.last?.id {
                                Divider()
                            }
                        }
                    }
                }

                if let selected = vm.selectedArchive {
                    GroupBox("恢复：\(selected.name)") {
                        VStack(alignment: .leading, spacing: 12) {
                            if let diff = vm.selectedArchiveDiff, diff.archiveID == selected.id {
                                LazyVGrid(
                                    columns: [
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10)
                                    ],
                                    spacing: 10
                                ) {
                                    ArchiveStatTile(
                                        title: "本地将恢复",
                                        value: "\(diff.dateAddedWillChangeCount)",
                                        subtitle: "已一致 \(diff.alreadyIdenticalCount)",
                                        tint: diff.dateAddedWillChangeCount > 0 ? .orange : .green
                                    )
                                    ArchiveStatTile(
                                        title: "待同步 iCloud",
                                        value: "\(diff.cloudNeedsSyncCount)",
                                        subtitle: "就绪 \(diff.localAlignedToArchiveCloudPendingCount)",
                                        tint: diff.cloudNeedsSyncCount > 0 ? .blue : .green
                                    )
                                    ArchiveStatTile(
                                        title: "存档后新增",
                                        value: "\(diff.newInCurrentCount)",
                                        subtitle: "保持不变",
                                        tint: .secondary
                                    )
                                    ArchiveStatTile(
                                        title: "已删/隐藏",
                                        value: "\(diff.missingInCurrentCount)",
                                        subtitle: "自动跳过",
                                        tint: .secondary
                                    )
                                }

                                if diff.nullDateAddedCount > 0 {
                                    Text("含 \(diff.nullDateAddedCount) 张空添加日期项（本地写回，不参与云端日期校验）。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("比对差异中…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if vm.hasPendingCloudQueues {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock.badge.exclamationmark")
                                        .foregroundStyle(.orange)
                                    Text("iCloud 队列尚有 \(vm.report?.queues.total ?? 0) 项，等待归零后再执行第 1 步。")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }

                            Divider()

                            ArchiveStepRow(
                                number: "1",
                                title: "恢复本地添加日期",
                                subtitle: vm.isPhotosAppRunning ? "需先退出「照片」" : "写入前自动保存防反悔存档",
                                done: (vm.selectedArchiveDiff?.dateAddedWillChangeCount ?? -1) == 0
                            ) {
                                if vm.isPhotosAppRunning && (vm.selectedArchiveDiff?.dateAddedWillChangeCount ?? 1) > 0 {
                                    Button("退出照片") { vm.quitPhotosAppGracefully() }
                                        .controlSize(.small)
                                        .disabled(vm.isRunningSync)
                                } else {
                                    Button("恢复本地") { archivePendingRestore = selected }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .disabled(
                                            vm.isBusy
                                                || vm.isRunningSync
                                                || vm.isPhotosAppRunning
                                                || vm.hasPendingCloudQueues
                                                || !vm.isLibraryMatchingSystemLibrary
                                                || (vm.selectedArchiveDiff?.dateAddedWillChangeCount ?? 0) == 0
                                        )
                                }
                            }

                            let cloudReadyCount = vm.selectedArchiveDiff?.localAlignedToArchiveCloudPendingCount ?? 0
                            ArchiveStepRow(
                                number: "2",
                                title: "同步回 iCloud（每批 \(vm.batchSize) 张）",
                                subtitle: vm.isPhotosAppRunning
                                    ? "就绪 \(cloudReadyCount) 张"
                                    : "需打开「照片」",
                                done: (vm.selectedArchiveDiff?.dateAddedWillChangeCount ?? -1) == 0
                                    && (vm.selectedArchiveDiff?.cloudNeedsSyncCount ?? -1) == 0
                            ) {
                                HStack(spacing: 6) {
                                    if !vm.isPhotosAppRunning {
                                        Button("打开照片") { vm.openPhotosApp() }
                                            .controlSize(.small)
                                            .disabled(vm.isRunningSync)
                                    } else {
                                        Button("试 20 张") {
                                            Task { await vm.syncRestoredArchiveToCloud(archiveID: selected.id, limit: 20) }
                                        }
                                        .controlSize(.small)
                                        .disabled(
                                            vm.isRunningSync
                                                || vm.photosAuth != .authorized
                                                || !vm.isLibraryMatchingSystemLibrary
                                                || cloudReadyCount == 0
                                        )

                                        Button("同步全部") {
                                            Task { await vm.syncRestoredArchiveToCloud(archiveID: selected.id, limit: 0) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .disabled(
                                            vm.isRunningSync
                                                || vm.photosAuth != .authorized
                                                || !vm.isLibraryMatchingSystemLibrary
                                                || cloudReadyCount == 0
                                        )
                                    }

                                    if vm.isRunningSync {
                                        Button(vm.isPauseRequested ? "等待暂停…" : "安全暂停") {
                                            vm.requestSafePause()
                                        }
                                        .tint(.orange)
                                        .controlSize(.small)
                                        .disabled(vm.isPauseRequested)
                                    }
                                }
                            }

                            if let update = vm.liveUpdate, vm.isRunningSync {
                                VStack(alignment: .leading, spacing: 6) {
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
                                            .font(.caption.monospacedDigit())
                                        Spacer()
                                        Text("队列 \(update.pushQueueCount)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(8)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(8)
                    }
                }
            }
        }
        // Rename sheet
        .sheet(item: $archivePendingRename) { archive in
            let isValid = PhotosAuditEngine.isValidArchiveName(renameDraft)
            VStack(alignment: .leading, spacing: 12) {
                Text("重命名存档（仅英文）").font(.headline)
                TextField("例如 ChronoSort-Backup", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                if !renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isValid {
                    Text("仅支持英文、数字、空格及 - _ .，不能包含中文。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消") { archivePendingRename = nil }
                    Button("保存") {
                        let id = archive.id
                        let targetName = renameDraft
                        archivePendingRename = nil
                        Task { await vm.renameArchive(id: id, newName: targetName) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
                }
            }
            .padding(18)
            .frame(width: 380)
        }
        // Export sheet
        .sheet(item: $archivePendingExport) { archive in
            VStack(alignment: .leading, spacing: 12) {
                Text("加密导出：\(archive.name)").font(.headline)
                SecureField("口令（至少 6 位）", text: $exportPassphrase)
                    .textFieldStyle(.roundedBorder)
                SecureField("确认口令", text: $exportPassphraseConfirm)
                    .textFieldStyle(.roundedBorder)
                if let err = exportValidationError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消") { archivePendingExport = nil }
                    Button("导出…") {
                        let trimmed = exportPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.count < SystemArchiveCryptoProvider.minimumPassphraseLength {
                            exportValidationError = "口令至少 \(SystemArchiveCryptoProvider.minimumPassphraseLength) 位。"
                            return
                        }
                        if exportPassphrase != exportPassphraseConfirm {
                            exportValidationError = "两次口令不一致。"
                            return
                        }
                        let id = archive.id
                        archivePendingExport = nil
                        vm.exportArchive(id: id, passphrase: trimmed)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
            .frame(width: 400)
        }
        // Import passphrase sheet
        .sheet(
            isPresented: Binding(
                get: { importPendingURL != nil },
                set: { if !$0 { importPendingURL = nil } }
            )
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text("解密导入").font(.headline)
                Text(importPendingURL?.lastPathComponent ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SecureField("输入口令", text: $importPassphrase)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") {
                        importPendingURL = nil
                        importPassphrase = ""
                    }
                    Button("导入") {
                        guard let url = importPendingURL else { return }
                        let pass = importPassphrase
                        importPendingURL = nil
                        importPassphrase = ""
                        Task { await vm.importArchive(from: url, passphrase: pass) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 380)
        }
        // Confirm restore
        .alert(
            "确认恢复本地添加日期？",
            isPresented: Binding(
                get: { archivePendingRestore != nil },
                set: { if !$0 { archivePendingRestore = nil } }
            ),
            presenting: archivePendingRestore
        ) { archive in
            Button("取消", role: .cancel) { archivePendingRestore = nil }
            Button("确认恢复", role: .destructive) {
                let id = archive.id
                archivePendingRestore = nil
                Task { await vm.restoreLocalFromArchive(id: id) }
            }
        } message: { archive in
            Text("将恢复 \(vm.selectedArchiveDiff?.dateAddedWillChangeCount ?? 0) 张照片至「\(archive.name)」，写入前自动保存防反悔存档。")
        }
        // Confirm delete
        .alert(
            "删除存档「\(archivePendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { archivePendingDelete != nil },
                set: { if !$0 { archivePendingDelete = nil } }
            ),
            presenting: archivePendingDelete
        ) { archive in
            Button("取消", role: .cancel) { archivePendingDelete = nil }
            Button("删除", role: .destructive) {
                let id = archive.id
                archivePendingDelete = nil
                Task { await vm.deleteArchive(id: id) }
            }
        } message: { archive in
            Text(archive.trigger.isAutomaticSafetyPoint ? "这是修改前自动存档，删除后无法撤回到此时间点。" : "删除不影响照片，但无法再恢复到此时间点。")
        }
    }

    private func startImportFlow() {
        guard let picked = vm.pickArchiveFileForImport() else { return }
        switch picked.requirement {
        case .passphraseRequired:
            importPassphrase = ""
            importPendingURL = picked.url
        case .localDeviceEncrypted, .legacyPlaintextJSON:
            Task { await vm.importArchive(from: picked.url, passphrase: nil) }
        }
    }
}

private struct ArchiveRow: View {
    let archive: LibraryArchiveSummary
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        df.timeZone = .current
        return df
    }()

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(archive.name)
                        .font(.callout.weight(.medium))
                    Text(archive.trigger.displayName)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(badgeColor)
                    if archive.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
                HStack(spacing: 8) {
                    Text(Self.dateFormatter.string(from: archive.createdAt))
                    Text("·")
                    Text("\(archive.assetCount) 张（错位 \(archive.misalignedCount)）")
                    Text("·")
                    Text(ByteCountFormatter.string(fromByteCount: archive.fileSizeBytes, countStyle: .file))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button("改名", action: onRename)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("导出…", action: onExport)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var badgeColor: Color {
        switch archive.trigger {
        case .autoBeforeSingleAlign, .autoBeforeFullAlign, .migratedBaseline:
            return .green
        case .autoBeforeRestore:
            return .orange
        case .manual:
            return .accentColor
        case .imported:
            return .purple
        }
    }
}

private struct ArchiveStatTile: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(tint)
            Text(subtitle).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ArchiveStepRow<Action: View>: View {
    let number: String
    let title: String
    let subtitle: String
    let done: Bool
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(done ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.14))
                    .frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Text(number)
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
    }
}
