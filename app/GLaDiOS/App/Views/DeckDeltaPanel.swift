// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct DeckDeltaSelection: Identifiable {
    let id = UUID()
    let single: DeckFileItem?
}

struct DeckDeltaPanel: View {
    @ObservedObject var files: DeckFileModel
    let selection: DeckDeltaSelection
    let submit: (DeckDeltaPackage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var problem: String?
    @State private var package: DeckDeltaPackage?
    @State private var target: DeckDeltaPackage.Mapping?
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView("正在检查补丁并匹配原文件")
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let plan = package {
                    Section {
                        Text(verbatim: files.game.title).font(.headline)
                        Text("只自动匹配 SHA-256 唯一一致的原文件。请核对游戏版本和每个目标。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(plan.mappings.indices, id: \.self) { i in
                        row(plan.mappings[i], index: i)
                    }
                    if !plan.assets.isEmpty {
                        Section {
                            Toggle("同时安装附加资源", isOn: Binding(get: { package?.includeAssets == true },
                                                              set: { package?.includeAssets = $0 }))
                            DisclosureGroup("预览 \(plan.assets.count) 个目标文件") {
                                ForEach(plan.assets) { asset in
                                    Text(verbatim: asset.destination.string).font(.footnote.monospaced())
                                }
                            }
                        } footer: {
                            Text("勾选后将按补丁文件夹的相对路径写入游戏根目录。仅对专门解压出的补丁文件夹使用。")
                        }
                    }
                    if plan.ignored > 0 {
                        Text("跳过了 \(plan.ignored) 个特殊文件、程序、存档或备份等项目。").font(.footnote)
                    }
                    Section {
                        Button { confirm = true } label: {
                            Label("校验并准备安装", systemImage: "checkmark.shield")
                        }.disabled(!plan.ready)
                    } footer: {
                        Text("完成校验后将列出全部冲突文件，确认覆盖前不会改动原件。若任一补丁报错，整批取消。")
                    }
                }
            }
            .navigationTitle(selection.single == nil ? "批量应用差分补丁" : "应用差分补丁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
            .task { await read() }
            .sheet(item: $target) { row in
                if let root = package?.root {
                    DeckPatchPicker(root: root) { selected in
                        guard let index = package?.mappings.firstIndex(where: { $0.id == row.id }) else { return }
                        package?.mappings[index].target = selected
                        target = nil
                    }
                }
            }
            .alert("使用这些文件作为目标？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("继续校验") { if let package { submit(package) } }
            } message: {
                Text("请仅使用可信补丁。若补丁未提供原件哈希，请核对发布者提供的校验值。")
            }
        }
    }

    private func row(_ mapping: DeckDeltaPackage.Mapping, index: Int) -> some View {
        Section {
            Button { target = mapping } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: mapping.patch.path.string).font(.subheadline).foregroundStyle(.primary)
                        Label(mapping.target?.path.string ?? "选择游戏原文件", systemImage: "arrow.turn.down.right")
                            .font(.subheadline)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
            }
            if let expected = mapping.header.original {
                DisclosureGroup("补丁指定的原件 SHA-256") {
                    Text(verbatim: expected).font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                TextField("可粘贴原件 SHA-256", text: Binding(get: { package?.mappings[index].expected ?? "" },
                                                       set: { package?.mappings[index].expected = $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("未提供原件校验值时，必须通过补丁的输出校验。").font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    private func read() async {
        defer { loading = false }
        do {
            let root = try files.available(), path = files.path, single = selection.single
            let task = Task.detached(priority: .userInitiated) { try DeckDeltaPackage.scan(root, folder: path, single: single) }
            package = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        } catch { problem = DeckFileError.text(error) }
    }
}

private struct DeckPatchPicker: View {
    let root: DeckFileRoot
    let select: (DeckFileItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = DeckFilePath.root
    @State private var items: [DeckFileItem] = []
    @State private var query = ""
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            List {
                Text(verbatim: root.windowsPath(path)).font(.footnote.monospaced())
                if !path.isRoot { Button("上一级") { path = path.parent } }
                if let problem { Text(problem).foregroundStyle(.orange) }
                ForEach(items.filter { !$0.patch && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }) { item in
                    Button {
                        if item.folder { path = item.path }
                        else { select(item) }
                    } label: {
                        Label(item.name, systemImage: item.folder ? "folder" : "doc")
                    }
                }
            }
            .navigationTitle("选择原文件").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "筛选当前目录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task(id: path) {
                let folder = path, location = root
                query = ""
                items = []
                problem = nil
                do {
                    let data = try await Task.detached { try location.list(folder) }.value
                    if !Task.isCancelled { items = data.items }
                } catch { if !Task.isCancelled { problem = DeckFileError.text(error) } }
            }
        }
    }
}
