import AppKit
import PhotosSortCore
import SwiftUI

// MARK: - Date Formatters

func formatYearMonth(_ coreDataSeconds: Double?) -> String {
    guard let coreDataSeconds else { return "未知日期" }
    let df = DateFormatter()
    df.dateFormat = "yyyy年M月"
    df.timeZone = .current
    return df.string(from: Date(timeIntervalSinceReferenceDate: coreDataSeconds))
}

func formatShortDay(_ coreDataSeconds: Double?) -> String {
    guard let coreDataSeconds else { return "—" }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd"
    df.timeZone = .current
    return df.string(from: Date(timeIntervalSinceReferenceDate: coreDataSeconds))
}

func resolveDisplayFilename(asset: AssetRow, metadata: AssetPreviewMetadata?) -> String {
    if let orig = metadata?.originalFilename, !orig.isEmpty {
        return orig
    }
    if let sqlName = asset.filename, !sqlName.isEmpty {
        return sqlName
    }
    return "照片 \(asset.uuid.prefix(8))…"
}

// MARK: - Title "?" Help Popover (Houses diagrams & concise rules)

struct PageHelpPopover: View {
    @EnvironmentObject private var vm: AppViewModel
    let step: WizardStep

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(step.title)
                .font(.headline)

            switch step {
            case .environment:
                HelpBulletList(items: [
                    "所有读写仅在本机完成，不上传任何数据。",
                    "修改本地库前需退出「照片」并等待 iCloud 队列归零。",
                    "同步期间切勿强退本应用或开关 iCloud 照片。"
                ])

            case .diagnosis:
                BeforeAfterVisualPreview(
                    asset: vm.selectedProbeAsset,
                    wrongAddedDate: vm.selectedProbeAsset.flatMap { vm.displayWrongAddedDate(for: $0) },
                    photosAuth: vm.photosAuth
                )
                HelpBulletList(items: [
                    "本页只读检测，不会修改图库。",
                    "本地错位：添加日期与拍摄日期不一致。",
                    "待同步：Mac 本地已改，iCloud 缓存尚未更新。"
                ])

            case .safetyGate:
                HelpBulletList(items: [
                    "内置存档仅记录添加日期与收藏，不含原图，不能替代整库备份。",
                    "修改本地时间前需彻底退出 Mac「照片」(⌘Q) 并等队列归零。",
                    "同步期间如需中断，请点击「安全暂停」，勿强退或开关 iCloud。"
                ])

            case .execution:
                BeforeAfterVisualPreview(
                    asset: vm.selectedProbeAsset,
                    wrongAddedDate: vm.selectedProbeAsset.flatMap { vm.displayWrongAddedDate(for: $0) },
                    photosAuth: vm.photosAuth
                )
                HelpBulletList(items: [
                    "流程：单张试修 → 手机确认归位 → 批量修复。",
                    "同步原理：短暂切换并自动还原收藏状态以触发 iCloud 上传。",
                    "每次修改前自动存档，随时可在「存档恢复」撤回；中断请点「安全暂停」。"
                ])

            case .verification:
                HelpBulletList(items: [
                    "确认 Mac 队列归零且收藏已全部还原。",
                    "等待手机相册显示已同步后，后台划掉重启手机「照片」。",
                    "「清理临时记录」仅清断点状态，不影响历史存档。"
                ])

            case .archives:
                HelpBulletList(items: [
                    "修改前自动创建 AES-256 本机加密存档，仅记录日期与收藏（不含原图）。",
                    "恢复前需退出 Mac「照片」并等待 iCloud 队列归零，写入前会自动再留一份防反悔存档。",
                    "导出文件强制设置至少 6 位口令，遗忘无法解密。"
                ])
            }
        }
        .padding(16)
        .frame(width: (step == .execution || step == .diagnosis) ? 540 : 340, alignment: .leading)
    }
}

private struct HelpBulletList: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { text in
                HStack(alignment: .top, spacing: 6) {
                    Text("•")
                        .foregroundStyle(.secondary)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Real Photo Thumbnail View

struct PhotoThumbnailView: View {
    let uuid: String
    let photosAuth: PhotoKitAuthState
    var size: CGSize = CGSize(width: 72, height: 72)
    var cornerRadius: CGFloat = 10
    var isFavorite: Bool = false
    var showFavoriteBadge: Bool = true
    var highlightBorderColor: Color? = nil
    var onMetadataLoaded: ((AssetPreviewMetadata) -> Void)? = nil
    var onTap: (() -> Void)? = nil

    @State private var image: NSImage?
    @State private var metadata: AssetPreviewMetadata?
    @State private var isLoading: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.06))

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: photosAuth == .authorized ? "photo" : "photo.badge.exclamationmark")
                    .font(size.width >= 60 ? .title3 : .caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if showFavoriteBadge && isFavorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: max(8, size.width * 0.14)))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Color.pink.opacity(0.9), in: Circle())
                    .padding(3)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let dur = metadata?.formattedDuration {
                HStack(spacing: 2) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 7))
                    Text(dur)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.68), in: Capsule())
                .padding(3)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    highlightBorderColor ?? Color.primary.opacity(0.12),
                    lineWidth: highlightBorderColor != nil ? 1.5 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onTapGesture {
            onTap?()
        }
        .task(id: "\(uuid)-\(photosAuth.rawValue)") {
            if let cached = AssetPreviewCache.shared.cachedThumbnail(for: uuid) {
                image = cached
            }
            if let cachedMeta = AssetPreviewCache.shared.cachedMetadata(for: uuid) {
                metadata = cachedMeta
                onMetadataLoaded?(cachedMeta)
            }
            guard photosAuth == .authorized || photosAuth == .limited else {
                image = nil
                return
            }
            if image == nil {
                isLoading = true
            }
            let result = await AssetPreviewCache.shared.loadThumbnailAndMetadata(for: uuid)
            if let loaded = result.image {
                image = loaded
            }
            if let loadedMeta = result.metadata {
                metadata = loadedMeta
                onMetadataLoaded?(loadedMeta)
            }
            isLoading = false
        }
    }
}

// MARK: - Before vs After Schematic (Shown inside title ? popover)

struct BeforeAfterVisualPreview: View {
    let asset: AssetRow?
    let wrongAddedDate: Double?
    let photosAuth: PhotoKitAuthState

    private var wrongMonthLabel: String {
        asset == nil ? "近期导入" : formatYearMonth(wrongAddedDate)
    }

    private var targetMonthLabel: String {
        asset == nil ? "原拍摄月份" : formatYearMonth(asset?.dateCreated)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                // BEFORE
                VStack(alignment: .leading, spacing: 8) {
                    Label("修复前", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(wrongMonthLabel)（添加日期）")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            MiniAlbumPlaceholderTile(label: "新照", tint: .secondary)
                            VStack(spacing: 2) {
                                subjectThumbnail(borderColor: .orange)
                                Text("错位")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange, in: Capsule())
                            }
                            MiniAlbumPlaceholderTile(label: "新照", tint: .secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.22), lineWidth: 1))

                Image(systemName: "arrow.right")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)

                // AFTER
                VStack(alignment: .leading, spacing: 8) {
                    Label("修复后", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(targetMonthLabel)（拍摄时间）")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.green)
                        HStack(spacing: 6) {
                            MiniAlbumPlaceholderTile(label: "同期", tint: .green)
                            VStack(spacing: 2) {
                                subjectThumbnail(borderColor: .green)
                                Text("归位")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.green, in: Capsule())
                            }
                            MiniAlbumPlaceholderTile(label: "同期", tint: .green)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.22), lineWidth: 1))
            }

            HStack(spacing: 6) {
                ReassurancePill(text: "原图不变")
                ReassurancePill(text: "拍摄时间不变")
                ReassurancePill(text: "收藏自动还原")
                ReassurancePill(text: "自动存档可撤回")
            }
        }
    }

    @ViewBuilder
    private func subjectThumbnail(borderColor: Color) -> some View {
        if let asset {
            PhotoThumbnailView(
                uuid: asset.uuid,
                photosAuth: photosAuth,
                size: CGSize(width: 44, height: 44),
                cornerRadius: 7,
                isFavorite: asset.favorite == 1,
                showFavoriteBadge: false,
                highlightBorderColor: borderColor
            )
        } else {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(borderColor.opacity(0.16))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "photo.fill")
                        .font(.callout)
                        .foregroundStyle(borderColor)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(borderColor, lineWidth: 1.5)
                }
        }
    }
}

private struct MiniAlbumPlaceholderTile: View {
    let label: String
    let tint: Color

    var body: some View {
        VStack(spacing: 2) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(0.10))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(tint.opacity(0.55))
                }
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ReassurancePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.green.opacity(0.09), in: Capsule())
    }
}

// MARK: - Compact Live Sync Pipeline

struct LiveSyncPipelineView: View {
    let update: SyncBatchUpdate
    let isRunning: Bool
    let isPauseRequested: Bool
    let photosAuth: PhotoKitAuthState
    let onPause: () -> Void

    private var activeStageIndex: Int {
        switch update.stage {
        case "触发上传", "恢复同步": return 0
        case "等待上传确认": return 1
        case "恢复原收藏", "还原确认": return 2
        case "批次完成": return 3
        default: return isRunning ? 1 : 3
        }
    }

    private let stages: [String] = [
        "1. 切换红心",
        "2. 等待上传",
        "3. 还原红心",
        "4. 本批完成"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Text(isRunning ? "同步中（请勿退出应用或照片）" : "同步完成")
                    .font(.callout.weight(.semibold))
                Spacer()
                if isRunning {
                    Button(isPauseRequested ? "等待本批还原…" : "安全暂停", action: onPause)
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(isPauseRequested)
                }
            }

            HStack(spacing: 6) {
                ForEach(0..<stages.count, id: \.self) { idx in
                    let isDone = idx < activeStageIndex || (!isRunning && activeStageIndex == 3)
                    let isCurrent = idx == activeStageIndex && isRunning
                    Text(stages[idx])
                        .font(.caption2.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : (isDone ? .green : .secondary))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isCurrent ? Color.accentColor.opacity(0.12) : (isDone ? Color.green.opacity(0.08) : Color.primary.opacity(0.04)),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
            }

            if !update.currentBatchUUIDs.isEmpty {
                HStack(spacing: 5) {
                    ForEach(Array(update.currentBatchUUIDs.prefix(10)), id: \.self) { uuid in
                        PhotoThumbnailView(
                            uuid: uuid,
                            photosAuth: photosAuth,
                            size: CGSize(width: 34, height: 34),
                            cornerRadius: 6,
                            showFavoriteBadge: false,
                            highlightBorderColor: activeStageIndex == 3 ? .green : Color.accentColor
                        )
                    }
                    if update.currentBatchUUIDs.count > 10 {
                        Text("+\(update.currentBatchUUIDs.count - 10)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            if update.totalTarget > 0 {
                ProgressView(
                    value: Double(min(update.totalProcessed, update.totalTarget)),
                    total: Double(update.totalTarget)
                )
            } else {
                ProgressView()
            }

            HStack {
                Text(update.message)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                Spacer()
                Text("\(update.totalProcessed)/\(update.totalTarget) · 队列 \(update.pushQueueCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }
}

// MARK: - Visual Photo Picker Sheet

struct ProbePhotoPickerSheet: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.adaptive(minimum: 185, maximum: 220), spacing: 12)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选择试修照片")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if vm.photosAuth != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.orange)
                    Text("授权照片权限后可显示缩略图")
                        .font(.caption)
                    Spacer()
                    Button("允许访问") {
                        Task { await vm.requestPhotosAuthorization() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            let candidates = vm.probeCandidatesForPicker
            if candidates.isEmpty {
                ContentUnavailableView("无可选照片", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(candidates) { asset in
                            ProbePickerGridCard(
                                asset: asset,
                                wrongAddedDate: vm.displayWrongAddedDate(for: asset),
                                isSelected: vm.selectedProbeAsset?.uuid == asset.uuid,
                                photosAuth: vm.photosAuth
                            ) {
                                vm.selectProbe(asset)
                                dismiss()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(18)
        .frame(width: 660, height: 500)
    }
}

private struct ProbePickerGridCard: View {
    let asset: AssetRow
    let wrongAddedDate: Double?
    let isSelected: Bool
    let photosAuth: PhotoKitAuthState
    let onSelect: () -> Void

    @State private var metadata: AssetPreviewMetadata?

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    PhotoThumbnailView(
                        uuid: asset.uuid,
                        photosAuth: photosAuth,
                        size: CGSize(width: 184, height: 118),
                        cornerRadius: 8,
                        isFavorite: asset.favorite == 1,
                        highlightBorderColor: isSelected ? Color.accentColor : nil,
                        onMetadataLoaded: { metadata = $0 }
                    )
                    Text("差 \(asset.formattedTimeDifference)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.9), in: Capsule())
                        .padding(6)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(resolveDisplayFilename(asset: asset, metadata: metadata))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Text("实拍 \(formatShortDay(asset.dateCreated)) · 错排 \(formatShortDay(wrongAddedDate))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .background(
                isSelected ? Color.accentColor.opacity(0.09) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Large Photo Quick Preview Sheet

struct PhotoQuickPreviewSheet: View {
    let asset: AssetRow
    let wrongAddedDate: Double?
    let photosAuth: PhotoKitAuthState
    @Environment(\.dismiss) private var dismiss

    @State private var fullImage: NSImage?
    @State private var metadata: AssetPreviewMetadata?
    @State private var isLoading: Bool = true
    @State private var copiedFilename: Bool = false

    private var displayFilename: String {
        resolveDisplayFilename(asset: asset, metadata: metadata)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayFilename)
                        .font(.headline)
                    if let meta = metadata {
                        let parts = [
                            meta.mediaKind,
                            meta.dimensionsText,
                            meta.formattedDuration,
                            asset.favorite == 1 ? "已收藏" : nil
                        ].compactMap { $0 }
                        Text(parts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayFilename, forType: .string)
                    copiedFilename = true
                } label: {
                    Label(copiedFilename ? "已复制" : "复制文件名", systemImage: copiedFilename ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.06))
                if let fullImage {
                    Image(nsImage: fullImage)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(8)
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "无预览图",
                        systemImage: "photo",
                        description: Text(photosAuth == .authorized ? "可能正在下载缩略图" : "需授予照片权限")
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 300)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("原添加时间").font(.caption2).foregroundStyle(.orange)
                    Text(CoreDataTime.formatLocal(wrongAddedDate))
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("目标（拍摄时间）").font(.caption2).foregroundStyle(.green)
                    Text(CoreDataTime.formatLocal(asset.dateCreated))
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(18)
        .frame(width: 580, height: 470)
        .task(id: asset.uuid) {
            isLoading = true
            let result = await AssetPreviewCache.shared.loadLargePreview(for: asset.uuid)
            fullImage = result.image
            metadata = result.metadata
            isLoading = false
        }
    }
}
