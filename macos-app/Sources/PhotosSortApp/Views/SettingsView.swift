import AppKit
import PhotosSortCore
import SwiftUI

enum TolerancePreset: String, CaseIterable, Identifiable {
    case ms10
    case ms50
    case ms100
    case ms500
    case sec1
    case min1
    case hour1
    case day1
    case custom

    var id: String { rawValue }

    var seconds: Double? {
        switch self {
        case .ms10: return 0.01
        case .ms50: return 0.05
        case .ms100: return 0.1
        case .ms500: return 0.5
        case .sec1: return 1.0
        case .min1: return 60.0
        case .hour1: return 3600.0
        case .day1: return 86_400.0
        case .custom: return nil
        }
    }

    var label: String {
        switch self {
        case .ms10: return "10 毫秒"
        case .ms50: return "50 毫秒"
        case .ms100: return "100 毫秒（推荐）"
        case .ms500: return "500 毫秒"
        case .sec1: return "1 秒"
        case .min1: return "1 分钟"
        case .hour1: return "1 小时"
        case .day1: return "1 天"
        case .custom: return "自定义…"
        }
    }

    static func matching(seconds: Double) -> TolerancePreset {
        for preset in Self.allCases {
            if let value = preset.seconds, abs(value - seconds) < 1e-6 {
                return preset
            }
        }
        return .custom
    }
}

enum ToleranceUnit: String, CaseIterable, Identifiable {
    case milliseconds
    case seconds
    case minutes
    case hours
    case days

    var id: String { rawValue }

    var label: String {
        switch self {
        case .milliseconds: return "毫秒"
        case .seconds: return "秒"
        case .minutes: return "分钟"
        case .hours: return "小时"
        case .days: return "天"
        }
    }

    var multiplierToSeconds: Double {
        switch self {
        case .milliseconds: return 0.001
        case .seconds: return 1.0
        case .minutes: return 60.0
        case .hours: return 3600.0
        case .days: return 86_400.0
        }
    }

    static func decompose(_ seconds: Double) -> (valueText: String, unit: ToleranceUnit) {
        let s = max(0.001, seconds)
        let unit: ToleranceUnit
        let raw: Double
        if s < 1 {
            unit = .milliseconds
            raw = s * 1000
        } else if s < 60 || s.truncatingRemainder(dividingBy: 60) != 0 {
            unit = .seconds
            raw = s
        } else if s < 3600 || s.truncatingRemainder(dividingBy: 3600) != 0 {
            unit = .minutes
            raw = s / 60
        } else if s < 86_400 || s.truncatingRemainder(dividingBy: 86_400) != 0 {
            unit = .hours
            raw = s / 3600
        } else {
            unit = .days
            raw = s / 86_400
        }
        let text: String
        if abs(raw.rounded() - raw) < 1e-6 {
            text = "\(Int(raw.rounded()))"
        } else {
            text = String(format: "%.2f", raw)
        }
        return (text, unit)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        Form {
            Section("图库路径") {
                HStack {
                    TextField("Photos Library", text: $vm.libraryPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") { chooseLibrary() }
                }
                HStack {
                    Text("须与 macOS 系统照片图库一致")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认") {
                        vm.libraryPath = LibraryPaths.defaultLibraryURL.path
                    }
                    .font(.caption)
                }
            }

            Section("错位判定阈值") {
                MisalignmentToleranceEditor()
            }

            Section("同步参数") {
                Stepper("每批数量：\(vm.batchSize) 张", value: $vm.batchSize, in: 1...50, step: 5)
                Stepper("单批超时：\(vm.syncTimeoutSeconds) 秒", value: $vm.syncTimeoutSeconds, in: 60...900, step: 60)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 390)
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = "选择照片图库"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            vm.libraryPath = url.path
            Task { await vm.refreshAll() }
        }
    }
}

struct MisalignmentToleranceEditor: View {
    @EnvironmentObject private var vm: AppViewModel

    @State private var selectedPreset: TolerancePreset = .ms100
    @State private var customValueText: String = "100"
    @State private var customUnit: ToleranceUnit = .milliseconds
    @State private var validationHint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("忽略微小时间差", isOn: $vm.ignoreSmallMisalignment)
                .disabled(vm.isRunningSync)
                .onChange(of: vm.ignoreSmallMisalignment) { _, _ in
                    Task { await vm.refreshAll() }
                }

            if vm.ignoreSmallMisalignment {
                Picker("阈值", selection: $selectedPreset) {
                    ForEach(TolerancePreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .disabled(vm.isRunningSync)
                .onChange(of: selectedPreset) { _, newPreset in
                    validationHint = nil
                    if let secs = newPreset.seconds {
                        vm.misalignmentToleranceSeconds = secs
                        let parts = ToleranceUnit.decompose(secs)
                        customValueText = parts.valueText
                        customUnit = parts.unit
                        Task { await vm.refreshAll() }
                    }
                }

                if selectedPreset == .custom {
                    HStack(spacing: 8) {
                        Text("小于").font(.callout).foregroundStyle(.secondary)
                        TextField("数值", text: $customValueText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                            .onSubmit { applyCustomValue() }
                        Picker("单位", selection: $customUnit) {
                            ForEach(ToleranceUnit.allCases) { unit in
                                Text(unit.label).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                        Button("应用") { applyCustomValue() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isRunningSync)
                    }
                    if let validationHint {
                        Text(validationHint).font(.caption).foregroundStyle(.red)
                    }
                }
            }

            Text(
                vm.ignoreSmallMisalignment
                    ? "相差小于 \(CoreDataTime.formatThreshold(vm.effectiveMisalignmentTolerance)) 将自动跳过。"
                    : "严格模式：检测所有时间差。"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .onAppear { syncLocalControlsFromVM() }
        .onChange(of: vm.misalignmentToleranceSeconds) { _, _ in syncLocalControlsFromVM() }
    }

    private func syncLocalControlsFromVM() {
        let matched = TolerancePreset.matching(seconds: vm.misalignmentToleranceSeconds)
        if selectedPreset != .custom || matched != .custom {
            selectedPreset = matched
        }
        let parts = ToleranceUnit.decompose(vm.misalignmentToleranceSeconds)
        customValueText = parts.valueText
        customUnit = parts.unit
    }

    private func applyCustomValue() {
        let trimmed = customValueText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Double(trimmed), num > 0 else {
            validationHint = "请输入大于 0 的数字。"
            return
        }
        let seconds = num * customUnit.multiplierToSeconds
        guard seconds >= 0.0001 else {
            validationHint = "最小 0.1 毫秒。"
            return
        }
        validationHint = nil
        vm.misalignmentToleranceSeconds = seconds
        Task { await vm.refreshAll() }
    }
}

struct MisalignmentTolerancePopover: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("错位判定阈值").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            MisalignmentToleranceEditor()
        }
        .padding(14)
        .frame(width: 360)
    }
}
