// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers

struct DeckFontPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var working = false
    @State private var result: String?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Noto Sans CJK SC", systemImage: "character.book.closed")
                        .font(.headline)
                    Text("中文菜单和安装向导").font(.title2)
                    Text("GLaDiOS 启动 Windows 时自动检查常用中文字形。若仍显示方块，请在 Windows 关闭后修复。")
                        .foregroundStyle(.secondary)
                    Button { run() } label: {
                        Label("安装中文字体并修复 Wine 字体", systemImage: "wrench.and.screwdriver")
                    }.accessibilityIdentifier("fonts.repair")
                } header: { Text("内置字体") }
                Section {
                    Button { importing = true } label: {
                        Label("导入自有字体", systemImage: "square.and.arrow.down")
                    }
                } footer: {
                    Text("支持 TTF、OTF 和 TTC，每个文件最多 64 MB。请仅选择可信且有权使用的字体。字体供同一 Windows 环境内的游戏共用，保留已有字体、系统语言和代码页。")
                }
                if working {
                    ProgressView("正在检查字体")
                } else if let result {
                    Label(result, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(failed ? Color.orange : Color.green)
                }
            }
            .disabled(working)
            .navigationTitle("Windows 字体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(working) }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.font, .data]) { input in
                switch input {
                case .success(let url): run(url)
                case .failure: failed = true; result = "未读取到字体文件。"
                }
            }
        }
        .interactiveDismissDisabled(working)
    }

    private func run(_ url: URL? = nil) {
        guard !working else { return }
        do { try DeckFontBridge.checkIdle() }
        catch { result = DeckFileError.text(error); failed = true; return }
        working = true
        Task {
            let task = Task.detached(priority: .userInitiated) { try DeckFontBridge.repair(importing: url) }
            do { result = try await task.value; failed = false }
            catch { result = DeckFileError.text(error); failed = true }
            working = false
        }
    }
}
