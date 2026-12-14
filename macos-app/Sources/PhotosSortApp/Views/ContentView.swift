import PhotosSortCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        NavigationSplitView {
            List(WizardStep.allCases, selection: $vm.selectedStep) { step in
                HStack(spacing: 10) {
                    Image(systemName: step.systemImage)
                        .foregroundStyle(iconColor(for: step))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.body.weight(.medium))
                        Text(step.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusBadge(for: step)
                }
                .padding(.vertical, 4)
                .tag(step)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 225, ideal: 250, max: 290)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Unified body header (replaces macOS toolbar title bar cleanly)
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(vm.selectedStep.title)
                                .font(.title.bold())
                            Text(vm.selectedStep.pageDescription)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 16)
                        HStack(spacing: 10) {
                            if vm.isBusy || vm.isRunningSync {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Button {
                                Task { await vm.refreshAll() }
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .disabled(vm.isRunningSync)
                        }
                        .padding(.top, 4)
                    }

                    if let pending = vm.report?.pendingRecoveryCount, pending > 0 {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.title3)
                            Text("上次中途停下时，还有 \(pending) 张照片的「收藏」红心没来得及还原，点右边按钮先帮你恢复原样。")
                                .font(.callout)
                            Spacer()
                            Button("立刻还原") {
                                Task { await vm.recoverPendingBatch() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .disabled(vm.isRunningSync)
                        }
                        .padding(14)
                        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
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
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 26)
                .padding(.bottom, 32)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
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
            return (vm.verifiedMacQueuesZero && vm.verifiedIPhoneDateAdded && vm.verifiedWeChatRecents && vm.verifiedDouyinRecents) ? .green : .secondary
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
            if vm.verifiedMacQueuesZero && vm.verifiedIPhoneDateAdded && vm.verifiedWeChatRecents && vm.verifiedDouyinRecents {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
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
                .font(.title3)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background((kind == .error ? Color.red : Color.green).opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke((kind == .error ? Color.red : Color.green).opacity(0.24), lineWidth: 1)
        )
    }
}
