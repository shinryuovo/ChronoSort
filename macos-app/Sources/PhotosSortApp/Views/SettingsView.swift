import AppKit
import PhotosSortCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        Form {
            Section("相册图库位置") {
                HStack {
                    TextField("Photos Library 路径", text: $vm.libraryPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") {
                        chooseLibrary()
                    }
                }
                Button("恢复默认图库位置") {
                    vm.libraryPath = LibraryPaths.defaultLibraryURL.path
                }
                .font(.caption)
            }

            Section("同步节奏") {
                Stepper("每批处理：\(vm.batchSize) 张", value: $vm.batchSize, in: 1...50, step: 5)
                Stepper("每批最长等待：\(vm.syncTimeoutSeconds) 秒", value: $vm.syncTimeoutSeconds, in: 60...900, step: 60)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 250)
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = "选择你的照片图库（Photos Library.photoslibrary）"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            vm.libraryPath = url.path
            Task { await vm.refreshAll() }
        }
    }
}
