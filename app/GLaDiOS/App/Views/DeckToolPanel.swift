// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Deliberately separate selection, preparation and confirmation. Neither an
/// imported URL nor an extracted filename is a launch instruction.
struct DeckToolPanel: View {
    @ObservedObject var files: DeckFileModel
    let item: DeckFileItem
    let submit: (DeckToolRun) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var directory = DeckToolRun.Directory.program
    @State private var graphics = DeckToolRun.Graphics.inherit
    @State private var arguments = ""
    @State private var bits: Int?
    @State private var problem: String?
    @State private var request: DeckToolRun?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(item.name, systemImage: "app.badge")
                        .font(.headline).textSelection(.enabled)
                    if let bits {
                        LabeledContent("程序类型", value: bits == 32 ? "Windows x86（32 位）" : "Windows x64（64 位）")
                    }
                    LabeledContent("使用环境", value: files.game.title)
                    Text(files.root?.windowsPath(item.path) ?? "").font(.footnote.monospaced())
                        .textSelection(.enabled).foregroundStyle(.secondary)
                }
                Section {
                    Picker("工作目录", selection: $directory) {
                        ForEach(DeckToolRun.Directory.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                    }
                    Text(files.root?.windowsPath(directory == .program ? item.path.parent : .root) ?? "")
                        .font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    TextField("命令行参数（可选）", text: $arguments, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .lineLimit(1...4)
                        .privacySensitive()
                } footer: {
                    Text("请勿填写密码、登录令牌或密钥。程序和子进程可能自行保存参数。")
                }
                Section {
                    DisclosureGroup("图形兼容性") {
                        Picker("OpenGL", selection: $graphics) {
                            ForEach(DeckToolRun.Graphics.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                        }
                        Text("自动模式优先沿用游戏设置，再检查所选 EXE。若提示无法创建窗口，可试用桌面 OpenGL。选择只对本次运行生效。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    #if !IDECK_PREVIEW
                    if bits == 32, !EntitlementStatus.check().extendedVA && !EntitlementStatus.check().increasedMemory {
                        Label("此签名的虚拟地址空间有限，32 位程序可能无法启动。可尝试直接解压或应用差分补丁。", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    #endif
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Button { prepare() } label: {
                        Label("在当前游戏环境中运行", systemImage: "play.fill")
                    }
                    .accessibilityIdentifier("game.files.run").disabled(bits == nil)
                } footer: {
                    Text("只运行这一次。原有游戏入口和启动参数会保留。安装结束后请完全退出并重新打开 GLaDiOS，再启动游戏。")
                }
            }
            .navigationTitle("运行其他 EXE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
            .task {
                do {
                    let root = try files.available(), file = item
                    bits = try await Task.detached { try DeckToolRun.check(root, file) }.value
                } catch { problem = DeckFileError.text(error) }
            }
            .alert("确认运行可信程序？", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                   presenting: request) { run in
                Button("取消", role: .cancel) {}
                Button("仅运行这一次") {
                    #if IDECK_PREVIEW
                    problem = "模拟器只预览操作流程，无法运行 Wine。"
                    #else
                    submit(run)
                    #endif
                }
            } message: { run in
                Text("\(run.program.name) 将在共享的 Windows 环境中运行，可能修改其他游戏、存档和注册表。请核对来源并先备份存档。文件管理器的撤销无法恢复程序自行写入的内容。")
            }
        }
    }

    private func prepare() {
        do {
            let root = try files.available()
            request = try DeckToolRun(gameID: files.game.id, root: root, program: item,
                                      directory: directory, arguments: arguments, graphics: graphics)
        } catch { problem = DeckFileError.text(error) }
    }
}
