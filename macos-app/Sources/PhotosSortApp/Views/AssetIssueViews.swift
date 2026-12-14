import AppKit
import PhotosSortCore
import SwiftUI

enum IssueFilterKind: String, CaseIterable, Identifiable {
    case all
    case localMisaligned
    case cloudMismatched

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .localMisaligned: return "本地时间错位"
        case .cloudMismatched: return "待同步 iCloud"
        }
    }

    func matches(_ item: AssetIssueItem) -> Bool {
        switch self {
        case .all: return true
        case .localMisaligned: return item.localMisaligned
        case .cloudMismatched: return item.cloudMismatched
        }
    }
}

struct AssetThumbnailView: View {
    let uuid: String
    var size: CGFloat = 52
    var onMetadataLoaded: ((AssetPreviewMetadata) -> Void)? = nil

    @State private var image: NSImage?
    @State private var metadata: AssetPreviewMetadata?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.primary.opacity(0.06)
                        Image(systemName: "photo")
                            .font(.system(size: size * 0.34))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
            )

            if let duration = metadata?.formattedDuration {
                Text(duration)
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
        }
        .task(id: uuid) {
            if let cached = AssetPreviewCache.shared.cachedThumbnail(for: uuid) {
                image = cached
            }
            if let cachedMeta = AssetPreviewCache.shared.cachedMetadata(for: uuid) {
                metadata = cachedMeta
                onMetadataLoaded?(cachedMeta)
            }
            let result = await AssetPreviewCache.shared.loadThumbnailAndMetadata(for: uuid)
            if let loadedImage = result.image {
                image = loadedImage
            }
            if let loadedMeta = result.metadata {
                metadata = loadedMeta
                onMetadataLoaded?(loadedMeta)
            }
        }
    }
}

struct AssetIssueRowView: View {
    let item: AssetIssueItem
    let isSelectedProbe: Bool
    let onInspect: () -> Void
    let onSelectProbe: (() -> Void)?

    @State private var metadata: AssetPreviewMetadata?

    private var displayName: String {
        if let orig = metadata?.originalFilename, !orig.isEmpty {
            return orig
        }
        if let sqlName = item.asset.filename, !sqlName.isEmpty {
            return sqlName
        }
        return "照片 \(item.asset.uuid.prefix(8))…"
    }

    var body: some View {
        HStack(spacing: 12) {
            AssetThumbnailView(uuid: item.asset.uuid, size: 54) { loaded in
                metadata = loaded
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let kind = metadata?.mediaKind, kind != "照片" {
                        Text(kind)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    if item.asset.favorite == 1 {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                            .help("已收藏")
                    }
                }

                HStack(spacing: 10) {
                    Text("拍摄：\(CoreDataTime.formatLocal(item.asset.dateCreated))")
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text("本地添加：\(item.asset.dateAdded == nil ? "空" : CoreDataTime.formatLocal(item.asset.dateAdded))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

                HStack(spacing: 6) {
                    if item.localMisaligned {
                        let gapText = item.asset.dateAdded == nil
                            ? "本地缺少添加时间"
                            : "本地相差 \(item.asset.formattedTimeDifference)"
                        StatusTag(text: gapText, tint: .orange)
                    } else {
                        StatusTag(text: "本地已对齐", tint: .green)
                    }

                    if item.cloudMismatched {
                        let cloudText: String = {
                            if let cloudDate = item.cloudDateAdded {
                                return "iCloud 待同步（记录：\(CoreDataTime.formatLocal(cloudDate))）"
                            }
                            return "iCloud 待同步"
                        }()
                        StatusTag(text: cloudText, tint: .blue)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if let onSelectProbe, item.localMisaligned && item.asset.cloudGUID != nil {
                    Button {
                        onSelectProbe()
                    } label: {
                        if isSelectedProbe {
                            Label("已选试修", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.medium))
                        } else {
                            Text("设为试修")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isSelectedProbe ? .green : nil)
                }

                Button("详情") {
                    onInspect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            onInspect()
        }
    }
}

private struct StatusTag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

struct AssetIssuesFullSheet: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let items: [AssetIssueItem]
    @State private var filter: IssueFilterKind
    @State private var searchText: String = ""
    @State private var inspectingItem: AssetIssueItem?

    init(items: [AssetIssueItem], initialFilter: IssueFilterKind = .all) {
        self.items = items
        _filter = State(initialValue: initialFilter)
    }

    private var filteredItems: [AssetIssueItem] {
        let byKind = items.filter { filter.matches($0) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return byKind }
        return byKind.filter { item in
            if item.asset.uuid.lowercased().contains(query) { return true }
            if let sqlName = item.asset.filename?.lowercased(), sqlName.contains(query) { return true }
            if let origName = AssetPreviewCache.shared.cachedMetadata(for: item.asset.uuid)?.originalFilename?.lowercased(),
               origName.contains(query) {
                return true
            }
            if CoreDataTime.formatLocal(item.asset.dateCreated).lowercased().contains(query) { return true }
            if CoreDataTime.formatLocal(item.asset.dateAdded).lowercased().contains(query) { return true }
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("异常照片明细（\(filteredItems.count)）")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 12) {
                Picker("筛选", selection: $filter) {
                    ForEach(IssueFilterKind.allCases) { kind in
                        let count = items.filter { kind.matches($0) }.count
                        Text("\(kind.title)（\(count)）").tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索文件名、日期或 UUID", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .frame(width: 240)
            }

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    "没有符合条件的照片",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("可以切换上方筛选条件或清空搜索关键词。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredItems) { item in
                            AssetIssueRowView(
                                item: item,
                                isSelectedProbe: false,
                                onInspect: {
                                    inspectingItem = item
                                },
                                onSelectProbe: nil
                            )
                            if item.id != filteredItems.last?.id {
                                Divider()
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
        .padding(20)
        .frame(width: 780, height: 560)
        .sheet(item: $inspectingItem) { item in
            AssetDetailSheet(item: item)
                .environmentObject(vm)
        }
    }
}

struct AssetDetailSheet: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let item: AssetIssueItem

    @State private var previewImage: NSImage?
    @State private var metadata: AssetPreviewMetadata?
    @State private var isLoadingPreview = true
    @State private var copiedLabel: String?

    private var preferredFilename: String? {
        if let orig = metadata?.originalFilename, !orig.isEmpty {
            return orig
        }
        if let sqlName = item.asset.filename, !sqlName.isEmpty {
            return sqlName
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                Text(preferredFilename ?? "照片详情")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.primary.opacity(0.05))
                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .padding(8)
                } else if isLoadingPreview {
                    ProgressView("正在读取照片预览…")
                        .controlSize(.small)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(vm.photosAuth == .authorized
                             ? "暂时无法读取这张照片的预览图"
                             : "授予「照片」完全访问权限后可显示预览图与原始文件名")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 240)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )

            GroupBox("时间与属性核对") {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    if let name = preferredFilename {
                        GridRow {
                            Text("文件名").foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(name)
                                    .font(.callout.weight(.medium))
                                    .textSelection(.enabled)
                                Button {
                                    copyToPasteboard(name, label: "文件名")
                                } label: {
                                    Label(copiedLabel == "文件名" ? "已复制" : "复制", systemImage: copiedLabel == "文件名" ? "checkmark" : "doc.on.doc")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }

                    if let meta = metadata {
                        GridRow {
                            Text("类型与规格").foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(meta.mediaKind)
                                if let dim = meta.dimensionsText {
                                    Text("· \(dim)")
                                        .foregroundStyle(.secondary)
                                }
                                if let dur = meta.formattedDuration {
                                    Text("· 时长 \(dur)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.callout.monospacedDigit())
                        }
                    }

                    GridRow {
                        Text("实际拍摄时间").foregroundStyle(.secondary)
                        Text(CoreDataTime.formatLocal(item.asset.dateCreated))
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }

                    GridRow {
                        Text("Mac 本地添加时间").foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(item.asset.dateAdded == nil ? "空（NULL）" : CoreDataTime.formatLocal(item.asset.dateAdded))
                                .font(.callout.monospacedDigit())
                            if item.localMisaligned {
                                StatusTag(text: "相差 \(item.asset.formattedTimeDifference)", tint: .orange)
                            } else {
                                StatusTag(text: "已对齐", tint: .green)
                            }
                        }
                    }

                    GridRow {
                        Text("iCloud 缓存添加时间").foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            if let cloudDate = item.cloudDateAdded {
                                Text(CoreDataTime.formatLocal(cloudDate))
                                    .font(.callout.monospacedDigit())
                                StatusTag(
                                    text: item.cloudMismatched ? "待同步（相差 \(item.formattedCloudTimeDifference)）" : "已同步",
                                    tint: item.cloudMismatched ? .blue : .green
                                )
                            } else {
                                Text(item.asset.cloudGUID == nil ? "尚未上传 iCloud" : "暂无云端缓存记录")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    GridRow {
                        Text("收藏状态").foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            if item.asset.favorite == 1 {
                                Image(systemName: "heart.fill").foregroundStyle(.pink)
                                Text("已收藏")
                            } else {
                                Text("未收藏").foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                    }

                    GridRow {
                        Text("照片 UUID").foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(item.asset.uuid)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Button {
                                copyToPasteboard(item.asset.uuid, label: "UUID")
                            } label: {
                                Label(copiedLabel == "UUID" ? "已复制" : "复制", systemImage: copiedLabel == "UUID" ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                if let name = preferredFilename {
                    Button {
                        copyToPasteboard(name, label: "搜索名")
                    } label: {
                        Label(copiedLabel == "搜索名" ? "已复制" : "复制文件名", systemImage: copiedLabel == "搜索名" ? "checkmark" : "magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                }

                Button("打开照片") {
                    vm.openPhotosApp()
                }
                .buttonStyle(.bordered)

                Spacer()
            }
        }
        .padding(20)
        .frame(width: 560)
        .task(id: item.asset.uuid) {
            isLoadingPreview = true
            let result = await AssetPreviewCache.shared.loadLargePreview(for: item.asset.uuid)
            previewImage = result.image
            metadata = result.metadata
            isLoadingPreview = false
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedLabel = label
    }
}
