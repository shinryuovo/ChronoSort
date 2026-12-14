import PhotosSortCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showHelpPopover = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(
                    WizardStep.workflowSteps,
                    selection: Binding<WizardStep?>(
                        get: { vm.selectedStep == .archives ? nil : vm.selectedStep },
                        set: { if let step = $0 { vm.selectedStep = step } }
                    )
                ) { step in
                    HStack(spacing: 10) {
                        Image(systemName: step.systemImage)
                            .foregroundStyle(iconColor(for: step))
                            .frame(width: 18)
                        Text(step.title)
                            .font(.body.weight(.medium))
                        Spacer()
                        statusBadge(for: step)
                    }
                    .padding(.vertical, 4)
                    .tag(step)
                }
                .listStyle(.sidebar)

                Divider()

                Button {
                    vm.selectedStep = .archives
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: WizardStep.archives.systemImage)
                            .foregroundStyle(vm.selectedStep == .archives ? Color.accentColor : iconColor(for: .archives))
                            .frame(width: 18)
                        Text(WizardStep.archives.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        statusBadge(for: .archives)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        vm.selectedStep == .archives
                            ? Color.accentColor.opacity(0.16)
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 235)
        } detail: {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 0)
                            .id("page-top")

                        // Compact title bar with inline ? help popover
                        HStack(alignment: .center, spacing: 12) {
                            HStack(spacing: 6) {
                                Text(vm.selectedStep.title)
                                    .font(.title2.bold())

                                Button {
                                    showHelpPopover.toggle()
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("查看说明与示意图")
                                .popover(isPresented: $showHelpPopover, arrowEdge: .bottom) {
                                    PageHelpPopover(step: vm.selectedStep)
                                        .environmentObject(vm)
                                }
                            }

                            Spacer(minLength: 12)

                            HStack(spacing: 8) {
                                if vm.isBusy || vm.isRunningSync {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                SettingsLink {
                                    Label("设置", systemImage: "gearshape")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    Task { await vm.refreshAll() }
                                } label: {
                                    Label("刷新", systemImage: "arrow.clockwise")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(vm.isRunningSync)
                            }
                        }

                        if let pending = vm.report?.pendingRecoveryCount, pending > 0 {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("有 \(pending) 张照片的收藏状态未还原")
                                    .font(.callout)
                                Spacer()
                                Button("立刻还原") {
                                    Task { await vm.recoverPendingBatch() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .controlSize(.small)
                                .disabled(vm.isRunningSync)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.orange.opacity(0.28), lineWidth: 1)
                            )
                        }

                        if let err = vm.bannerError {
                            InlineBanner(kind: .error, text: err) { vm.bannerError = nil }
                        } else if let ok = vm.bannerSuccess {
                            InlineBanner(kind: .success, text: ok) { vm.bannerSuccess = nil }
                        }

                        switch vm.selectedStep {
                        case .environment:
                            Step0EnvironmentView()
                        case .diagnosis:
                            Step1DiagnosisView()
                        case .safetyGate:
                            Step2SafetyGateView()
                        case .execution:
                            Step3ExecutionView()
                        case .verification:
                            Step4VerificationView()
                        case .archives:
                            ArchivesView()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .onChange(of: vm.selectedStep) { _, _ in
                    showHelpPopover = false
                    proxy.scrollTo("page-top", anchor: .top)
                }
                .onChange(of: vm.scrollTarget) { _, target in
                    guard let target else { return }
                    let anchor: UnitPoint = target.id == "page-top" ? .top : .center
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(target.id, anchor: anchor)
                    }
                }
            }
        }
    }

    private func iconColor(for step: WizardStep) -> Color {
        switch step {
        case .environment:
            return (vm.isEnvironmentReadyForRead && vm.photosAuth == .authorized) ? .green : .accentColor
        case .diagnosis:
            return vm.isLibraryAlreadySorted ? .green : (vm.report != nil ? .accentColor : .secondary)
        case .safetyGate:
            return vm.isSafetyGatePassed ? .green : .orange
        case .execution:
            return vm.isRunningSync ? .accentColor : (vm.canUnlockFullBatch ? .green : .secondary)
        case .verification:
            return vm.isAllVerificationConfirmed ? .green : (vm.isMacAutoVerificationPassed ? .accentColor : .secondary)
        case .archives:
            return vm.archives.isEmpty ? .secondary : .accentColor
        }
    }

    @ViewBuilder
    private func statusBadge(for step: WizardStep) -> some View {
        switch step {
        case .environment:
            if vm.isEnvironmentReadyForRead && vm.photosAuth == .authorized {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .diagnosis:
            if vm.isLibraryAlreadySorted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .safetyGate:
            if vm.isSafetyGatePassed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .execution:
            if vm.isRunningSync {
                ProgressView().controlSize(.mini)
            }
        case .verification:
            if vm.isAllVerificationConfirmed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .archives:
            if !vm.archives.isEmpty {
                Text("\(vm.archives.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}

struct InlineBanner: View {
    enum Kind { case error, success }
    let kind: Kind
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: kind == .error ? "xmark.octagon.fill" : "checkmark.circle.fill")
                .foregroundStyle(kind == .error ? .red : .green)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background((kind == .error ? Color.red : Color.green).opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke((kind == .error ? Color.red : Color.green).opacity(0.24), lineWidth: 1)
        )
    }
}
