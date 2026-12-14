import SwiftUI

struct Step2SafetyGateView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text("动手前一定要知道的风险")
                        .font(.headline)
                    Text("虽然「归序」绝不会改写 iCloud 同步缓存，也会先记下你原本的收藏红心方便还原，但改底层数据库本身仍有出岔子的可能。请一定先备份好所有照片，并且先拿 1 张老照片试成功了，再修剩下的。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.red.opacity(0.24), lineWidth: 1)
            )

            GroupBox("确认以下 3 项后，解锁修复按钮") {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle(isOn: $vm.confirmedOfflineBackup) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我已经用时间机器或移动硬盘备份好了整个照片图库")
                                .font(.body.weight(.medium))
                            Text("万一遇到意外，手头有完整的照片原件可以恢复。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()

                    Toggle(isOn: $vm.confirmedNotJustSQLite) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我知道只复制数据库文件不算备份，也不能直接拿来回滚 iCloud")
                                .font(.body.weight(.medium))
                            Text("工具本地记录的原始信息只用来核对时间、帮你还原原本的收藏红心。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()

                    Toggle(isOn: $vm.confirmedUnofficialRisk) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我了解这不是苹果官方功能，同意先试 1 张并在 iPhone 上看到效果后再批量修")
                                .font(.body.weight(.medium))
                            Text("操作中途不要反复开关 iCloud、不要强行关掉工具，也不用清理微信。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
            }

            HStack {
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
