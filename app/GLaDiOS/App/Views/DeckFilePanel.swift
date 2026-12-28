// SPDX-License-Identifier: GPL-3.0-only
// Modified 2026-12-28 for GLaDiOS. Show file history in local time without creating a date formatter.
import SwiftUI
import UniformTypeIdentifiers

struct DeckFilePanel: View {
    @StateObject private var files: DeckFileModel
    @StateObject private var download = DeckLinkModel()
    @ObservedObject private var inbox = DeckFileInbox.shared
    private let submit: (DeckToolRun) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize
    private var compact: Bool { vertical == .compact && !typeSize.isAccessibilitySize }
    @State private var picker = false
    @State private var folders = false
    @State private var program: DeckFileItem?
    @State private var awaitingLaunch: DeckToolRun?
    @State private var delta: DeckDeltaSelection?
    @State private var applyDelta: DeckDeltaPackage?
    @State private var showFonts = false
    @State private var showDownload = false
    @State private var leave = false
    @State private var edit: NameEdit?
    @State private var removal: DeckFileItem?
    @State private var restoring: DeckFilePlan?
    @State private var inspecting: DeckFilePlan?
    @State private var query = ""
    @State private var copied: String?

    init(_ game: BCDGame, submit: @escaping (DeckToolRun) -> Void) {
        _files = StateObject(wrappedValue: DeckFileModel(game))
        self.submit = submit
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("管理游戏文件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") {
                            if download.hasWork { leave = true } else { dismiss() }
                        }.disabled(files.busy || files.pending != nil)
                    }
                    ToolbarItem(placement: .primaryAction) { options.disabled(files.busy) }
                }
                .fileImporter(isPresented: $picker, allowedContentTypes: folders ? [.folder] : [.data],
                              allowsMultipleSelection: true) { result in
                    switch result {
                    case .success(let urls): files.receive(urls.map(DeckPickedFile.init))
                    case .failure: files.notice = "未能读取所选文件。请先在「文件」中下载到本机。"
                    }
                }
                .sheet(item: $program, onDismiss: {
                    if let request = awaitingLaunch {
                        awaitingLaunch = nil
                        submit(request)
                        dismiss()
                    }
                }) { item in
                    DeckToolPanel(files: files, item: item) { request in
                        awaitingLaunch = request
                        program = nil
                    }
                }
                .sheet(isPresented: $showFonts) { DeckFontPanel() }
                .sheet(item: $delta, onDismiss: {
                    if let plan = applyDelta {
                        applyDelta = nil
                        files.stage("应用差分补丁") { batch, _ in try plan.apply(to: batch) }
                    }
                }) { selection in
                    DeckDeltaPanel(files: files, selection: selection) { plan in
                        applyDelta = plan
                        delta = nil
                    }
                }
                .sheet(isPresented: $showDownload) { DeckDownloadPanel(download: download, files: files) }
                .alert("退出文件管理？", isPresented: $leave) {
                    Button("继续管理", role: .cancel) {}
                    Button("丢弃下载并退出", role: .destructive) { download.reset(); dismiss() }
                } message: { Text("未保存的下载和断点会丢失。") }
                .sheet(item: $edit) { edit in
                    DeckNamePanel(title: edit.title, initial: edit.initial, apply: edit.apply)
                }
                .sheet(item: $files.pending) { plan in
                    DeckOverwritePanel(plan: plan, commit: { files.commit(plan, overwrite: true) },
                                       cancel: { files.discard(plan) }).interactiveDismissDisabled()
                }
                .sheet(item: $inspecting) { plan in
                    DeckFileHistory(plan: plan) {
                        inspecting = nil
                        files.removeBackup(plan)
                    }
                }
                .alert("游戏文件", isPresented: binding($files.notice), presenting: files.notice) { message in
                    if message.contains("\nSHA-256\n") {
                        Button("复制 SHA-256") { UIPasteboard.general.string = message.components(separatedBy: "\n").last }
                    }
                    Button("好", role: .cancel) {}
                } message: { Text(verbatim: $0) }
                .alert("移到备份？", isPresented: binding($removal), presenting: removal) { item in
                    Button("取消", role: .cancel) {}
                    Button("删除", role: .destructive) {
                        files.stage("删除") { batch, _ in try batch.relocate(item, to: nil) }
                    }
                } message: { item in
                    Text("将移除「\(item.name)」\(item.folder ? "及其全部内容" : "")。可从当前游戏的备份恢复，暂不释放空间。")
                }
                .alert("恢复到操作之前？", isPresented: binding($restoring), presenting: restoring) { plan in
                    Button("取消", role: .cancel) {}
                    Button("恢复", role: .destructive) { files.undo(plan) }
                } message: { plan in
                    Text("撤销「\(plan.record.title)」涉及的 \(plan.count) 项更改，移除本次新增文件并放回原件。若文件后来有变化，恢复会停止。")
                }
        }
        .interactiveDismissDisabled(files.busy || files.pending != nil || download.hasWork)
        .task { inbox.open = true; files.load() }
        .onDisappear { inbox.open = false }
        .onChange(of: files.path) { _,_ in query = ""; copied = nil }
        .tint(DeckInk.active)
        .labelStyle(.titleAndIcon)
        .preferredColorScheme(.dark)
    }

    private func binding<T>(_ optional: Binding<T?>) -> Binding<Bool> {
        Binding(get: { optional.wrappedValue != nil }, set: { if !$0 { optional.wrappedValue = nil } })
    }

    private var content: some View {
        List {
            Section {
                if compact {
                    HStack(spacing: 24) {
                        path
                        if files.problem == nil, files.history?.interrupted != true {
                            actions.disabled(!files.writable)
                        }
                    }
                } else { path }
                if let issue = files.problem {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("重新打开游戏目录") { files.load() }
                } else if files.history?.discarding == true {
                    Label("上次清理备份时中断，当前游戏文件未改动。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else if files.history?.interrupted == true {
                    Label("上次操作未完成，请先恢复原件。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if !compact {
                    actions.disabled(!files.writable)
                }
                if let plan = files.history {
                    Button {
                        if plan.discarding { inspecting = plan } else { restoring = plan }
                    } label: {
                        HStack {
                            Label(plan.discarding ? "继续清理备份" : plan.interrupted ? "恢复中断的操作" : "撤销「\(plan.record.title)」",
                                  systemImage: plan.discarding ? "trash" : "arrow.uturn.backward.circle")
                            Spacer()
                            Text("\(plan.count) 项").foregroundStyle(.secondary)
                        }.font(.subheadline)
                    }.disabled(files.busy)
                }
                if let note = files.feedback {
                    Label(note, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if files.writable {
                if !inbox.items.isEmpty { shared }
                if files.items.contains(where: \.patch) {
                    Button { delta = .init(single: nil) } label: {
                        Label("批量应用此文件夹的差分补丁", systemImage: "doc.badge.gearshape")
                    }
                }
                if download.hasWork {
                    Button { showDownload = true } label: {
                        Label(download.result == nil ? "查看下载" : "将已下载的文件保存到此处", systemImage: "arrow.down.circle")
                    }
                }
                if let clip = files.clipboard { paste(clip) }
            }
            if files.problem == nil { listing }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .bottom) {
            if let progress = files.progress {
                HStack {
                    ProgressView()
                    Text(verbatim: progress).font(.subheadline)
                    Spacer()
                    Button("取消") { files.stop() }
                }
                .padding().background(.regularMaterial)
            }
        }
    }

    private var path: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(verbatim: files.game.title).font(.headline).lineLimit(2)
                Spacer()
                if let free = files.free { Text("可用 \(DeckFileModel.size(free))").font(.caption).foregroundStyle(.secondary) }
            }
            if files.root != nil {
                Button {
                    UIPasteboard.general.string = files.windows
                    copied = files.windows
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: files.windows).font(.footnote.monospaced()).multilineTextAlignment(.leading)
                            .lineLimit(compact ? 2 : nil).truncationMode(.middle)
                        Spacer()
                        Image(systemName: copied == files.windows ? "checkmark" : "doc.on.doc")
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("复制 Windows 路径")
                .accessibilityValue(files.windows)
            }
        }
    }

    private var actions: some View {
        Group {
            if typeSize > .large && !compact {
                VStack(alignment: .leading, spacing: 12) { shortcuts }
            } else {
                HStack(spacing: compact ? 22 : 14) { shortcuts }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 40)
    }

    @ViewBuilder private var shortcuts: some View {
        Button { pick(false) } label: { HStack(spacing: 5) { Image(systemName: "square.and.arrow.down"); Text("导入文件") } }
            .accessibilityIdentifier("game.files.import")
        Button { pick(true) } label: { HStack(spacing: 5) { Image(systemName: "folder.badge.plus"); Text("导入文件夹") } }
        Button { newFolder() } label: { HStack(spacing: 5) { Image(systemName: "plus"); Text("新建") } }.accessibilityLabel("新建文件夹")
    }

    private var options: some View {
        Menu {
            Section {
                Button { showDownload = true } label: { Label("从链接下载文件", systemImage: "arrow.down.circle") }
                Button { pick(false) } label: { Label("导入文件", systemImage: "square.and.arrow.down") }
                Button { pick(true) } label: { Label("导入文件夹", systemImage: "folder.badge.plus") }
                Button { newFolder() } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
            }.disabled(!files.writable)
            Section {
                if let plan = files.history, !plan.interrupted || plan.discarding {
                    Button { inspecting = plan } label: { Label("查看上次更改与备份", systemImage: "clock.arrow.circlepath") }
                }
                Button { showFonts = true } label: { Label("Windows 字体", systemImage: "character.book.closed") }
                Button { files.load() } label: { Label("返回游戏安装目录", systemImage: "house") }
                Button { files.load(files.path) } label: { Label("刷新", systemImage: "arrow.clockwise") }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("游戏文件选项")
    }

    private var shared: some View {
        Section("系统分享") {
            ForEach(inbox.items) { file in
                HStack {
                    Text(verbatim: file.url.lastPathComponent)
                    Spacer()
                    Button { inbox.remove([file]) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("取消接收 \(file.url.lastPathComponent)")
                }
            }
            Button("导入分享文件到此处") { files.receive(inbox.items, shared: true) }
        }
    }

    private func paste(_ clip: DeckFileModel.Clipboard) -> some View {
        Section {
            Text(verbatim: clip.item.name).font(.subheadline)
            Button(clip.moving ? "移动到此处" : "复制到此处") {
                if clip.item.path.parent == files.path {
                    edit = NameEdit(title: clip.moving ? "重命名" : "副本名称", initial: clip.item.name) { files.paste(name: $0) }
                } else { files.paste(name: clip.item.name) }
            }.disabled(clip.item.path.contains(files.path))
            Button("取消", role: .cancel) { files.clipboard = nil }
        }
    }

    private var listing: some View {
        Section {
            if !files.path.isRoot {
                Button { files.load(files.path.parent) } label: { Label("上一级", systemImage: "arrow.turn.up.left") }
                    .disabled(files.busy)
            }
            if files.items.isEmpty && !files.busy {
                Text("此文件夹为空").foregroundStyle(.secondary)
            } else {
                ForEach(files.items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                    row(item)
                }
            }
        } header: {
            HStack {
                Text("\(files.items.count) 项")
                Spacer()
                if !files.items.isEmpty {
                    TextField("筛选当前目录", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .multilineTextAlignment(.trailing).textCase(nil)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清空筛选") }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if files.skipped > 0 { Text("已隐藏 \(files.skipped) 个不受支持的链接、受保护目录或特殊文件。") }
                Text("右上角可从链接下载文件或修复字体。点 EXE 可选择运行一次，长按文件或点右侧菜单查看更多操作。")
            }
        }
    }

    private func row(_ item: DeckFileItem) -> some View {
        HStack(spacing: 12) {
            Button {
                if item.folder { files.load(item.path) }
                else if item.ext == "exe" { run(item) }
                else if item.patch { delta = .init(single: item) }
                else if item.archive { extract(item) }
                else { files.hash(item) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon(item)).font(.title3).foregroundStyle(.tint).frame(width: 25)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.name).lineLimit(3).multilineTextAlignment(.leading).foregroundStyle(.primary)
                        if !item.folder {
                            Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if item.folder { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                }.frame(minHeight: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu { operations(item) } label: {
                Image(systemName: "ellipsis.circle").frame(width: 40, height: 44)
            }
            .buttonStyle(.borderless).accessibilityLabel("\(item.name) 的操作")
        }
        .contextMenu { operations(item) }
        .disabled(!files.writable)
    }

    private func icon(_ item: DeckFileItem) -> String {
        if item.folder { return "folder.fill" }
        if item.archive { return "doc.zipper" }
        if item.ext == "exe" { return "app.badge" }
        if item.font { return "textformat" }
        if item.patch { return "doc.badge.gearshape" }
        return "doc"
    }

    private func detail(_ item: DeckFileItem) -> String {
        let size = DeckFileModel.size(item.stamp.size)
        if item.archive { return "\(size) · 解压到此处" }
        if item.ext == "exe" { return "\(size) · 运行其他 EXE" }
        if item.patch { return "\(size) · 应用差分补丁" }
        return "\(size) · 查看 SHA-256"
    }

    @ViewBuilder private func operations(_ item: DeckFileItem) -> some View {
        if item.patch {
            Button { delta = .init(single: item) } label: { Label("应用差分补丁", systemImage: "doc.badge.gearshape") }
        }
        if item.ext == "exe" {
            Button { run(item) } label: { Label("在当前游戏环境中运行", systemImage: "play") }
        }
        if item.archive {
            Button { extract(item) } label: { Label("解压到此处", systemImage: "doc.zipper") }
            Button {
                let name = (item.name as NSString).deletingPathExtension
                edit = NameEdit(title: "解压到新文件夹", initial: name) { value in
                    files.stage("解压") { batch, to in
                        let target = try batch.directory(to.child(value), requireNew: true)
                        try batch.extract(item, to: target)
                    }
                }
            } label: { Label("解压到新文件夹", systemImage: "folder.badge.plus") }
        }
        if !item.folder {
            Button { files.hash(item) } label: { Label("计算 SHA-256", systemImage: "number") }
        }
        Button { UIPasteboard.general.string = files.root?.windowsPath(item.path) } label: {
            Label("复制 Windows 路径", systemImage: "doc.on.doc")
        }
        Divider()
        Button { files.clipboard = .init(item: item, moving: false) } label: { Label("复制", systemImage: "plus.square.on.square") }
        Button { files.clipboard = .init(item: item, moving: true) } label: { Label("移动", systemImage: "folder") }
        Button {
            edit = NameEdit(title: "重命名", initial: item.name) { name in
                files.stage("重命名") { batch, to in try batch.relocate(item, to: to.child(name)) }
            }
        } label: { Label("重命名", systemImage: "pencil") }
        Button(role: .destructive) { removal = item } label: { Label("删除", systemImage: "trash") }
    }

    private func run(_ item: DeckFileItem) {
        if download.hasWork { files.notice = "请先保存或取消本次下载，再运行程序。" }
        else { program = item }
    }

    private func extract(_ item: DeckFileItem) {
        files.stage("解压") { batch, to in try batch.extract(item, to: to) }
    }

    private func pick(_ folder: Bool) { folders = folder; picker = true }

    private func newFolder() {
        edit = NameEdit(title: "新建文件夹", initial: "") { name in
            files.stage("新建文件夹") { batch, to in try batch.directory(to.child(name), requireNew: true) }
        }
    }
}

private struct DeckFileHistory: View {
    @Environment(\.locale) private var locale
    let plan: DeckFilePlan
    let forget: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("上次操作", value: plan.record.title)
                    let dates = DeckHistoryDates(locale: locale)
                    LabeledContent(dates.deckText("时间", "Time"), value: dates.record(plan.record.created))
                    LabeledContent("备份原件大小", value: DeckFileModel.size(plan.savedBytes))
                    Button(plan.discarding ? "继续清理备份" : "保留当前文件并清理备份", role: .destructive) {
                        confirming = true
                    }
                } footer: {
                    Text("清理会永久删除本次备份中的原件和撤销记录。保留现在的游戏文件及其他备份。")
                }
                Section("涉及的 \(plan.count) 项") {
                    ForEach(plan.record.changes.indices, id: \.self) { index in
                        let change = plan.record.changes[index]
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: change.path).font(.subheadline.monospaced())
                            Text(change.from.map { "来自 " + $0 } ?? (change.after == nil ? "已删除" :
                                change.before == nil ? "已新增" : "已替换")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("上次更改与备份").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
            .alert("永久清理这次备份？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("永久清理", role: .destructive, action: forget)
            } message: { Text("清理后无法再撤销「\(plan.record.title)」。请确认已保留需要的原件和存档。") }
        }
    }
}

private struct NameEdit: Identifiable {
    let id = UUID()
    let title: String
    let initial: String
    let apply: (String) -> Void
}

private struct DeckNamePanel: View {
    let title: String
    let initial: String
    let apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused)
                if !name.isEmpty, (try? DeckFilePath.component(name)) == nil {
                    Text(DeckFileError.path.localizedDescription).foregroundStyle(.orange)
                }
            }
            .onAppear { name = initial; focused = true }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { dismiss(); apply(name) }
                        .disabled((name == initial && title != "解压到新文件夹") || (try? DeckFilePath.component(name)) == nil)
                }
            }
        }.presentationDetents([.medium, .large])
    }
}

private struct DeckOverwritePanel: View {
    let plan: DeckFilePlan
    let commit: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("下列 \(plan.conflicts.count) 个同名文件将被替换，原件会先保存在本游戏的备份中。")
                    Text("请确认列表中没有要保留的存档。").foregroundStyle(.orange)
                }
                ForEach(plan.conflicts, id: \.self) { name in
                    Text(verbatim: name).font(.subheadline.monospaced())
                }
            }
            .navigationTitle("确认覆盖").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("备份并覆盖", role: .destructive, action: commit)
                }
            }
        }
    }
}
