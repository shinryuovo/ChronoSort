import SwiftUI

@main
struct PhotosSortFixApp: App {
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("归序 · ChronoSort") {
            ContentView()
                .environmentObject(vm)
                .frame(minWidth: 940, minHeight: 660)
                .task {
                    await vm.refreshAll()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("相册") {
                Button("重新检查图库") {
                    Task { await vm.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(vm.isRunningSync)

                Divider()

                Button("导出脱敏排查记录…") {
                    vm.exportRedactedDiagnosticReport()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(vm.report == nil)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(vm)
        }
    }
}
