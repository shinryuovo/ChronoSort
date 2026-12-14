import SwiftUI

struct Step2SafetyGateView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text("底层数据库写入存在风险，请先备份整库原件，并先试修 1 张验证。")
                    .font(.callout)
                Spacer()
            }
            .padding(12)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.red.opacity(0.22), lineWidth: 1)
            )

            GroupBox("勾选全部 3 项解锁修复") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("已通过时间机器或外接硬盘备份完整照片图库", isOn: $vm.confirmedOfflineBackup)
                    Divider()
                    Toggle("了解内置排序存档不含原图，不能替代整库备份", isOn: $vm.confirmedNotJustSQLite)
                    Divider()
                    Toggle("了解非官方机制风险，同意先试修 1 张并在 iPhone 验证后再批量修复", isOn: $vm.confirmedUnofficialRisk)
                }
                .padding(10)
            }

            HStack {
                Button("存档管理") {
                    vm.selectedStep = .archives
                }
                Spacer()
                Button("下一步：开始修复") {
                    vm.selectedStep = .execution
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.isSafetyGatePassed)
            }
        }
    }
}
