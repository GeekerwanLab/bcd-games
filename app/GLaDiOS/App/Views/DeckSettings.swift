// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension BCDSettingsSection {
    typealias Group = DeckMenuGroup<BCDSettingsSection>
    static let deckGroups: [Group] = [
        Group("常用设置",[.accounts,.storage,.controls,.graphics,.memory,.jit]),
        Group("游戏与兼容性",[.recommended,.dock,.dotnet,.vcruntime,.gecko]),
        Group("应用与高级设置",[.appearance,.all,.developer]),
        Group("诊断与支持",[.logs,.feedback,.updates,.about])
    ]

    var deckLabel: (String,String) {
        switch self {
        case .accounts: ("商店与账号","连接 Steam、Epic 和 GOG，管理账号与云存档")
        case .storage: ("存储与安装","管理本机与外置存储空间")
        case .controls: ("控制与输入","手柄、指针、键盘和触控布局")
        case .graphics: ("图形与显示","分辨率和帧率上限。超分可在每款游戏的详情页设置。")
        case .memory: ("内存与性能","内存限制、同步、省电模式和后台运行")
        case .jit: ("JIT 与 VPN","选择连接方式，管理设备配对")
        case .recommended: ("推荐配置","查看游戏的兼容性建议")
        case .dock: ("Steam 客户端","使用完整的 Windows 客户端启动游戏")
        case .dotnet: (".NET 环境","安装或维护游戏需要的 Wine Mono")
        case .vcruntime: ("Visual C++","管理 Windows 游戏常用的运行库")
        case .gecko: ("网页组件","为安装程序提供 Wine Gecko")
        case .appearance: ("外观与配置","界面配色和保存的配置")
        case .all: ("高级设置","搜索或修改运行环境选项")
        case .developer: ("开发者","Windows 桌面、调试与输入测试")
        case .logs: ("日志与诊断","检查运行记录并导出日志")
        case .feedback: ("反馈","查看反馈与支持渠道")
        case .updates: ("上游更新","查看上游项目发布的版本")
        case .about: ("关于 GLaDiOS","本机版本、安装自检、项目贡献与开源许可")
        }
    }

    private var keywords: String {
        switch self {
        case .accounts: "账户 登录 登出 注销 云同步"
        case .storage: "磁盘 空间 文件夹 硬盘 路径 下载"
        case .controls: "控制器 手柄测试 摇杆 操控 鼠标 按键 映射 触屏 游戏悬浮栏 快捷栏 gamepad"
        case .graphics: "画面 屏幕 帧数 限帧 FPS MetalFX Metal3 Metal4 Metal 4 实验性"
        case .memory: "提高内存上限 内存授权 签名 续签 Increased Memory Limit RAM CPU 后台下载 后台声音 电池"
        case .jit: "即时编译 配对文件 LocalDevVPN WireGuard 本机通道"
        case .recommended: "兼容性 推荐设置"
        case .dock: "Dock"
        case .dotnet: "运行库 dotnet framework"
        case .vcruntime: "VC++ vcredist 依赖"
        case .gecko: "运行库 HTML 浏览器"
        case .appearance: "颜色 主题 配置文件"
        case .all: "全部设置 环境变量"
        case .developer: "调试 手柄测试"
        case .logs: "报错 故障 排查 崩溃"
        case .feedback: "帮助 问题"
        case .updates: "上游 发布记录 版本"
        case .about: "签名 证书 自检 通知图标 下载通知 许可协议 版本号"
        }
    }

    static func directory(query:String, developerShown:Bool) -> [Group] {
        let search=DeckMenuSearch(query)
        return deckGroups.compactMap { group in
            group.keeping { item in
                guard item != .developer || developerShown else { return false }
                guard !search.isEmpty else { return true }
                let (name,detail)=item.deckLabel
                return search.matches([name,detail,item.keywords,item.rawValue].joined(separator:" "))
            }
        }
    }
}

/// A live readout is also a shortcut to the full controller test. Giving it
/// a place in the section order keeps it reachable below the last log row.
struct DeckControllerReadout: View {
    let name:String?
    let lines:[String]
    @EnvironmentObject private var model:BCDSettingsModel

    var body:some View {
        Button(action:model.showControllers) {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(verbatim:name ?? "未连接手柄").font(.headline)
                    Spacer()
                    Image(systemName:"chevron.right").font(.footnote.bold()).accessibilityHidden(true)
                }
                ForEach(lines.indices,id:\.self) { i in
                    Text(verbatim:lines[i]).font(.system(.footnote,design:.monospaced))
                        .foregroundStyle(.white.opacity(0.88))
                }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            .padding(14).frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityHint("打开手柄详情与按键测试")
        .bcdSettingsControl(BCDSettingsID.control(.developer,"readout"),action:model.showControllers)
    }
}

extension BCDSettingsModel {
    static let directorySearch="settings.directory.search"
    static let advancedSearch="settings.directory.advanced"
    // The right-aligned Done button lies directly above the player chips.
    // Geometric navigation skips the full-width controller switch on phones.
    private static let controllerOrder:[String] = {
        let slots=(0..<BCDPlayerSlots.count).flatMap { slot in
            ["players.\(slot).assign","players.\(slot).rumble"]
        }
        return (["done","watch"]+slots+["players.touch","players.reset","mapping"]).map { "controllers."+$0 }
    }()

    func steerControllers(_ move:BCDMove,focus:BCDFocus) -> Bool {
        guard let id=focus.focused,focus.ownsLayer(Self.controllersLayer) else { return false }
        let order=Self.controllerOrder.filter { focus.hasControl($0) }
        guard let i=order.firstIndex(of:id) else { return false }
        switch move {
        case .up: if i>0 { focus.focused=order[i-1] }
        case .down: if i+1<order.count { focus.focused=order[i+1] }
        case .left,.right: return false
        }
        return true
    }

    var directoryGroups:[BCDSettingsSection.Group] {
        BCDSettingsSection.directory(query:deckQuery,developerShown:developerShown)
    }

    func jumpDirectory(_ delta:Int,focus:BCDFocus) {
        guard let id=focus.focused,let current=BCDSettingsID.listSection(id),
              let target=BCDSettingsSection.Group.jump(from:current,by:delta,in:directoryGroups) else {return}
        focus.focused=BCDSettingsID.list(target)
    }

    func steerDirectory(_ move:BCDMove,focus:BCDFocus) -> Bool {
        guard let id=focus.focused else {return false}
        if id==Self.directorySearch {
            if move == .down {
                focus.focused=visibleSections.first.map(BCDSettingsID.list) ?? Self.advancedSearch
            }
            return true
        }
        if id==Self.advancedSearch {
            if move == .up { focus.focused=Self.directorySearch }
            return true
        }
        if move == .up,let section=BCDSettingsID.listSection(id),section==visibleSections.first {
            focus.focused=Self.directorySearch
            return true
        }
        return false
    }

    func leaveDirectorySearch(focus:BCDFocus) -> Bool {
        let id=focus.focused
        let inSearch=id==Self.directorySearch || id==Self.advancedSearch
        guard inSearch || (!deckQuery.isEmpty && id.flatMap(BCDSettingsID.listSection) != nil) else {return false}
        deckQuery=""
        focus.focused=BCDSettingsID.list(id.flatMap(BCDSettingsID.listSection) ?? selected)
        return true
    }
}

struct DeckSettingsDirectory: View {
    let compact: Bool
    @EnvironmentObject private var model: BCDSettingsModel
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var editing:Bool
    @Namespace private var selection

    var body: some View {
        let groups=model.directoryGroups
        VStack(spacing:0) {
            search
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 7 : 4) {
                        if groups.isEmpty { noResults }
                        ForEach(groups) { group in
                            Text(verbatim:group.title).font(.caption.bold()).tracking(0.8).foregroundStyle(DeckInk.muted)
                                .padding(.leading,12).padding(.top,group.id == groups.first?.id ? 0 : 14)
                                .padding(.bottom,3).accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in row(item) }
                        }
                    }
                    .padding(.horizontal,compact ? 18 : 14).padding(.top,10).padding(.bottom,24)
                }
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .onAppear {
                    if model.selected != .accounts { proxy.scrollTo(BCDSettingsID.list(model.selected),anchor:.center) }
                }
                .onChange(of:model.deckQuery) { _,_ in
                    guard let first=groups.first?.items.first else { return }
                    if !model.visibleSections.contains(model.selected) {
                        model.focusMoved(to:BCDSettingsID.list(first))
                    }
                    proxy.scrollTo(BCDSettingsID.list(first),anchor:.top)
                }
                .onChange(of:focus.focused) { _,id in
                    if id != BCDSettingsModel.directorySearch { editing=false }
                    guard let id,focus.controllerActive,BCDSettingsID.listSection(id) != nil || id==BCDSettingsModel.advancedSearch else {return}
                    withAnimation(reduce ? nil : DeckInk.quick) { proxy.scrollTo(id,anchor:.center) }
                }
            }
        }
    }

    private var search: some View {
        let id=BCDSettingsModel.directorySearch
        return HStack(spacing:7) {
            TextField("搜索设置",text:$model.deckQuery,
                      prompt:Text("\(Image(systemName:"magnifyingglass"))  搜索设置").foregroundColor(DeckInk.muted))
                .accessibilityIdentifier(id)
                .focused($editing)
                .padding(.leading,12)
                .frame(minHeight:44)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    editing=false
                    focus.focused=model.visibleSections.first.map(BCDSettingsID.list) ?? BCDSettingsModel.advancedSearch
                }
            if !model.deckQuery.isEmpty {
                Button {
                    model.deckQuery=""
                    editing=true
                } label: {
                    Image(systemName:"xmark.circle.fill").frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清空设置搜索")
            }
        }
        .padding(.trailing,4).frame(minHeight:44)
        .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:12))
        .contentShape(Rectangle())
        .onTapGesture { editing=true }
        .bcdFocusable(id,cornerRadius:12) { editing=true }
        .padding(.horizontal,compact ? 18 : 14).padding(.vertical,5)
        .onChange(of:model.deckSearchRequest) { _,_ in editing=true }
        .onChange(of:editing) { _,active in if active { focus.focused=id } }
    }

    private var noResults: some View {
        let id=BCDSettingsModel.advancedSearch
        let open={
            editing=false
            let query=model.deckQuery.trimmingCharacters(in:.whitespacesAndNewlines)
            model.deckQuery=""
            model.openAll(query)
        }
        return VStack(alignment:.leading,spacing:8) {
            Text("没有匹配的设置页面").font(.subheadline).foregroundStyle(DeckInk.muted)
            Button(action:open) {
                Label("在高级设置中搜索",systemImage:"magnifyingglass").frame(minHeight:44)
            }
            .bcdFocusable(id,action:open).id(id)
        }.padding(.horizontal,8).padding(.top,8)
    }

    private func row(_ item:BCDSettingsSection) -> some View {
        let id=BCDSettingsID.list(item)
        let selected=item==model.selected && !compact
        return Button {
            editing=false
            withAnimation(reduce ? nil : DeckInk.quick) { model.choose(item) }
        } label: {
            HStack(spacing:12) {
                if !type.isAccessibilitySize {
                    Image(systemName:item.symbol)
                        .font(.system(size:17,weight:.medium))
                        .foregroundStyle(selected || compact ? DeckInk.active : DeckInk.muted).frame(width:24)
                        .accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:item.deckLabel.0).font(.body.weight(selected ? .bold : .medium))
                    if compact && !type.isAccessibilitySize {
                        Text(verbatim:item.deckLabel.1).font(.footnote).foregroundStyle(DeckInk.muted)
                    }
                }.fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if compact { Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(DeckInk.dim).accessibilityHidden(true) }
            }
            .padding(.horizontal,12).padding(.vertical,compact ? 12 : 5)
            .frame(maxWidth:.infinity,minHeight:45,alignment:.leading)
            .foregroundStyle(selected || compact ? .white : Color.white.opacity(0.86))
            .contentShape(Rectangle())
            .background {
                if selected {
                    RoundedRectangle(cornerRadius:11).fill(DeckInk.active.opacity(0.18))
                        .matchedGeometryEffect(id:"settings.active",in:selection)
                } else if compact {
                    RoundedRectangle(cornerRadius:13).fill(DeckInk.inset)
                }
            }
        }
        .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:12) { editing=false; model.open(item) }
        .id(id).accessibilityIdentifier(id).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text(verbatim:compact && !type.isAccessibilitySize ? "" : item.deckLabel.1))
    }
}
