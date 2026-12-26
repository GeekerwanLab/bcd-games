import SwiftUI

private extension DeckItem {
    nonisolated var tileKey:String { "library.game."+id }
}

struct DeckLibrary: View {
    static let macNote = "包含仅支持 Intel 的游戏。Steam 双平台游戏可在详情页选择 Mac 版或 Windows 版，其他商店仅下载 Windows 版。"
    static let macEmpty = "暂未找到提供 Mac 版的游戏"
    @Environment(\.deck) private var m
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.bcdMenu) private var menu
    @Environment(DeckHub.self) private var hub
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.verticalSizeClass) private var vertical
    @FocusState private var typing: Bool
    @State private var workshop: BCDWorkshopRoute?
    @State private var launcher: BCDLauncherSpec?
    @State private var gridOwner = UUID()
    @State private var filtering = false
    @State private var showingTools=false
    @State private var pendingMenu:(()->Void)?
    @State private var editingCollection=false
    @State private var renaming:DeckCollections.Folder?
    @State private var scopePosition=ScrollPosition(idType:String.self)
    @State private var previousLastFolder:String?
    @AppStorage("ideck.library.list") private var list = false
    @AppStorage("ideck.library.sparse") private var roomy = false
    // The keyboard can briefly leave less than 500 pt of height on a tablet.
    // Keep the same scope controls mounted through a search in that window.
    private var inlineScopes:Bool { m.compact && vertical == .compact }
    private var largeRows:Bool { m.accessibility && (m.narrow || m.compact) }
    private var columns:Int {
        guard !list && !largeRows else {return 1}
        let preferred=max(2,m.columns-(roomy ? 1 : 0))
        guard m.compact && !m.accessibility else { return preferred }
        let height=max(75,(m.height-m.bar-52-38-60)/1.5)
        let fitting=Int(ceil((m.width-2*m.margin+m.gap)/(height+m.gap)))
        return min(9,max(preferred,fitting))
    }
    private var visible: [DeckItem] { hub.results }
    private var collection: DeckCollections.Folder? {
        hub.collections.folders.first { $0.id == hub.query.collection }
    }
    private var workshopAvailable: Bool {
        BCDWorkshopSource.backend?.available == true && store.games.contains { $0.store == .steam && $0.state.isInstalled }
    }
    var body: some View {
        VStack(spacing:0) {
            bar
            if !inlineScopes { filters }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:15) {
                        Color.clear.frame(height:1).id("deck.grid.start")
                        notices
                        if visible.isEmpty { blank } else { tiles }
                    }
                    .padding(.horizontal,m.margin)
                    .padding(.bottom,34)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
                .refreshable { store.actions?.refreshLibrary() }
                .onChange(of:hub.query) { _,_ in reader.scrollTo("deck.grid.start",anchor:.top) }
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive,focus.ownsRoot("library."),let id,id.hasPrefix("library.") else { return }
                    if id.hasPrefix("library.game.") || id=="library.empty" { typing=false }
                    guard id.hasPrefix("library.game.") else {
                        withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo("deck.grid.start",anchor:.top) }
                        return
                    }
                    withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id,anchor:.center) }
                }
                .onScrollPhaseChange { _, phase in if phase == .interacting { focus.touched() } }
            }
        }
        .bcdWorkshop($workshop)
        .sheet(isPresented:$showingTools,onDismiss:{
            let task=pendingMenu
            pendingMenu=nil
            task?()
        }) { menuSheet }
        .sheet(isPresented:$filtering) {
            DeckFilterSheet()
        }
        .sheet(item:$launcher) { spec in DeckLauncherSheet(spec:spec) }
        .onAppear {
            updateSearch()
            setGrid()
            scopePosition.scrollTo(id:hub.query.scopeKey,anchor:.center)
        }
        .onDisappear { focus.removeNavigator("library.game.",owner:gridOwner) }
        .onChange(of:nav.search) { _,search in updateSearch(returning:!search) }
        .onChange(of:hub.query.text) { _,text in
            if text.isEmpty && focus.focused=="library.clear" { focus.focused="library.search" }
        }
        .onChange(of:hub.query.collection) { old,current in
            if let old,current==nil,focus.focused=="library.scope.folder."+old { focus.focused=hub.query.scopeKey }
        }
        .onChange(of:columns) { _,_ in setGrid() }
        .onChange(of:visible.map(\.id)) { _,_ in setGrid() }
        .sheet(isPresented:$editingCollection,onDismiss:showEditedCollection) {
            DeckOrganize(renaming:renaming)
        }
    }
    private func showEditedCollection() {
        // Wait for the sheet to close and the new chip to be laid out. Keep
        // the game list visible so players can pick games for an empty folder.
        if let renaming {
            scopePosition.scrollTo(id:"library.scope.folder."+renaming.id,anchor:.center)
        } else if let last=hub.collections.folders.last,last.id != previousLastFolder {
            scopePosition.scrollTo(edge:.trailing)
        }
    }
    @ViewBuilder private var tiles: some View {
        let grid = Array(repeating:GridItem(.flexible(),spacing:m.gap,alignment:.top),count:columns)
        LazyVGrid(columns:grid,alignment:.leading,spacing:list ? 3 : 21) {
            ForEach(visible,id:\.tileKey) { item in
                let key=item.tileKey
                VStack(spacing:0) {
                    if list || largeRows {
                        DeckListItem(item:item,showImage:!largeRows || !list)
                    } else {
                        DeckPoster(item:item,identifier:key) { nav.opened=item.game }
                    }
                }.id(key)
            }
        }
        .scrollTargetLayout()
        .padding(.top,6)
    }

    private func updateSearch(returning:Bool=false) {
        typing=nav.search
        guard focus.ownsRoot("library."),focus.controllerActive else { return }
        if nav.search {
            focus.focused="library.search"
        } else if returning && (focus.focused == nil || ["library.clear","library.cancel","library.search"].contains(focus.focused ?? "")) {
            focus.focused=hub.query.scopeKey
        }
    }
    private func setGrid() {
        let keys = visible.map { "library.game." + $0.id }
        let cols = columns
        let map = Dictionary(uniqueKeysWithValues:keys.enumerated().map{ ($1,$0) })
        if focus.ownsRoot("library."),let current=focus.focused,
           (current.hasPrefix("library.game.") && map[current]==nil || current=="library.empty" && !keys.isEmpty) {
            focus.focused=keys.first ?? "library.empty"
        }
        focus.setNavigator("library.game.",owner:gridOwner) { [weak focus,weak hub,weak nav] direction in
            guard let focus, let id=focus.focused, let i=map[id] else { return false }
            let target: Int
            switch direction {
            case .up:
                if i<cols {
                    guard let hub else { return false }
                    focus.focused=DeckShellRoute.aboveGames(focus,hub.query)
                    return true
                }
                target=i-cols
            case .down:
                if i/cols == (keys.count-1)/cols {
                    if nav?.tabsBelowContent == true {
                        nav?.returnFromHeader=id
                        focus.focused="deck.header.tab.library"
                    }
                    return true
                }
                target=min(keys.count-1,i+cols)
            case .right: target=cols==1 || i%cols==cols-1 ? i : min(keys.count-1,i+1)
            case .left: target=i%cols==0 ? i : i-1
            }
            focus.focused=keys[target]
            return true
        }
    }
    private var bar: some View {
        @Bindable var catalog=hub
        return HStack(spacing:7) {
            if nav.search {
                HStack(spacing:9) {
                    Image(systemName:"magnifyingglass").foregroundStyle(DeckInk.muted).accessibilityHidden(true)
                    TextField(m.accessibility ? "搜索游戏" : "搜索中文名、原名或 App ID",text:$catalog.query.text)
                        .frame(minHeight:44)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($typing)
                        .submitLabel(.search)
                        .bcdFocusable("library.search"){typing=true}
                        .accessibilityIdentifier("library.search")
                        .onSubmit { typing=false }
                    if !hub.query.text.isEmpty {
                        Text("\(visible.count)").monospacedDigit().font(.footnote).foregroundStyle(DeckInk.muted)
                        DeckIcon(symbol:"xmark.circle.fill",label:"清空搜索",size:44) { hub.query.text="" }
                            .bcdFocusable("library.clear",cornerRadius:16) { hub.query.text="";focus.focused="library.search" }
                    }
                }
                .padding(.leading,13).padding(.trailing,5).frame(minHeight:44)
                .background(.white.opacity(0.085),in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(DeckInk.active.opacity(typing ? 0.7 : 0.22)))
                Button("取消") { nav.find(hub) }.frame(minWidth:44,minHeight:44).bcdFocusable("library.cancel") { nav.find(hub) }
            } else {
                if !m.compact || !m.accessibility {
                    Text(verbatim:collection?.name ?? "游戏库")
                        .font(m.compact ? .headline : .title.bold()).lineLimit(1).minimumScaleFactor(0.72)
                        .frame(maxWidth:m.compact ? (collection == nil ? 56 : 90) : nil,alignment:.leading)
                        .accessibilityAddTraits(.isHeader)
                    if !largeRows {
                        Text("\(visible.count)").font(.headline.monospacedDigit()).foregroundStyle(DeckInk.muted)
                    }
                }
                if inlineScopes {
                    filters
                } else { Spacer(minLength:3) }
                DeckIcon(symbol:list ? "square.grid.3x3" : "list.bullet",label:list ? "切换为封面视图" : "切换为列表视图",size:44) { list.toggle() }
                    .bcdFocusable("library.view",cornerRadius:22) { list.toggle() }
                filterButton
                tools
            }
        }.padding(.horizontal,m.margin)
        .frame(minHeight:m.compact ? 52 : m.upright ? 64 : 76)
    }
    private var filterButton: some View {
        Button { filtering=true } label: {
            HStack(spacing:6) {
                Image(systemName:"line.3.horizontal.decrease").font(.system(size:19,weight:.medium))
                if !m.narrow && !m.compact {
                    Text("筛选与排序 · \(hub.query.order.title)").font(.subheadline.weight(.medium))
                }
            }
            .padding(.horizontal,m.narrow || m.compact ? 0 : 13)
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            .foregroundStyle(hub.query.hasFilters ? DeckInk.active : Color.white)
            .background(.white.opacity(hub.query.hasFilters ? 0.15 : 0.065),in:Capsule())
            .overlay(alignment:.topTrailing) {
                if hub.query.hasFilters { Circle().fill(DeckInk.active).frame(width:9,height:9).padding(2) }
            }
        }
        .buttonStyle(DeckPress())
        .bcdFocusable("library.filter",cornerRadius:22) { filtering=true }
        .accessibilityLabel("筛选与排序")
        .accessibilityValue(Text(verbatim:(hub.query.hasFilters ? "已筛选，" : "")+hub.query.order.title))
    }
    private struct Command:Identifiable {
        let id:String
        let title:String
        let icon:String
        let perform:()->Void
        init(_ id:String,_ title:String,_ icon:String,_ run:@escaping ()->Void) {
            self.id=id;self.title=title;self.icon=icon;self.perform=run
        }
        var role:ButtonRole? {id=="remove" ? .destructive : nil}
    }
    // Both the touch menu and the controller sheet use the same actions,
    // including the normal confirmation before removing a collection.
    private var commands:[Command] {
        var items:[Command]=[
            .init("import","导入本地游戏","folder.badge.plus") {store.actions?.addGameFromFiles()},
            .init("refresh","刷新游戏库","arrow.clockwise") {store.actions?.refreshLibrary()},
            .init("accounts","管理商店账号","person.crop.circle") {nav.open(.accounts)}
        ]
        if !list && !largeRows {
            items.append(.init("size",roomy ? "紧凑封面" : "放大封面","arrow.up.left.and.arrow.down.right") {roomy.toggle()})
        }
        return items
    }
    private var extras:[Command] {
        var items:[Command]=[]
        if workshopAvailable {items.append(.init("workshop","Steam 创意工坊","hammer") {workshop = .area})}
        if BCDLauncherModel.shared.available {
            for app in BCDLauncherSpec.shown {
                items.append(.init("launcher."+app.id,app.title,"macwindow") {launcher=app})
            }
        }
        return items
    }
    private var organization:[Command] {
        var items:[Command]=[]
        items.append(.init("new","新建合集","rectangle.stack.badge.plus") {
            renaming=nil
            previousLastFolder=hub.collections.folders.last?.id
            editingCollection=true
        })
        if let collection {
            items.append(.init("rename","重命名合集","pencil") {
                renaming=collection
                editingCollection=true
            })
            items.append(.init("remove","移除合集","trash") {
                menu?.confirm(.init(title:"移除合集「\(collection.name)」？",message:"游戏和存档都会保留。",
                                    confirm:"移除合集",destructive:true,defaultCancel:true)) {
                    hub.changeCollections { $0.remove(collection.id) }
                }
            })
        }
        return items
    }
    private func commandRows(_ commands:[Command]) -> some View {
        ForEach(commands) { command in
            let run={pendingMenu=command.perform;showingTools=false}
            Button(role:command.role,action:run) { Label(command.title,systemImage:command.icon) }
                .deckFocus("deck.tools."+command.id,action:run)
                .accessibilityLabel(Text(verbatim:command.id=="launcher.battlenet" ? "暴雪战网" : command.title))
        }
    }
    private var menuSheet: some View {
        let library=commands, folders=organization, more=extras
        return DeckMenuSheet(title:"游戏库工具",prefix:"deck.tools.",order:(library+folders+more).map(\.id),done:"取消") {
            DeckSheetGroup { commandRows(library) }
            DeckSheetGroup(title:"合集") { commandRows(folders) }
            if !more.isEmpty { DeckSheetGroup(title:"扩展") { commandRows(more) } }
        }
    }
    private var tools: some View {
        DeckIcon(symbol:"ellipsis",label:"游戏库工具",size:44,outlined:true) { showingTools=true }
            .bcdFocusable("library.tools",cornerRadius:22) { showingTools=true }
    }
    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing:9) {
                ForEach(DeckScope.allCases,id:\.self) { type in
                    if type != .needsAttention || hub.needsAttention>0 || hub.query.scope == type {
                        chip(type.title,selected:collection==nil && hub.query.scope==type,
                             id:"type."+type.rawValue) {
                            hub.query.collection=nil
                            hub.query.scope=type
                        }
                    }
                }
                ForEach(hub.collections.folders) { folder in
                    chip(folder.name,selected:hub.query.collection==folder.id,
                         id:"folder."+folder.id) {
                        hub.query.scope = .all
                        hub.query.collection=folder.id
                    }
                }
            }.scrollTargetLayout().padding(.horizontal,m.compact ? 5 : m.margin).padding(.vertical,4)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($scopePosition)
        .onChange(of:hub.query.scopeKey) { _,key in
            scopePosition.scrollTo(id:key,anchor:.center)
        }
        .onChange(of:focus.focused){ _,id in
            guard let id,id.hasPrefix("library.scope."),focus.controllerActive else {return}
            withAnimation(reduce ? nil : DeckInk.quick) {scopePosition.scrollTo(id:id,anchor:.center)}
        }
    }
    private func chip(_ title:String, selected:Bool,id:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(verbatim:title).font(.subheadline.weight(selected ? .bold : .medium)).lineLimit(1)
                .foregroundStyle(selected ? DeckInk.base : Color.white.opacity(0.86))
                .padding(.horizontal,m.compact ? 11 : 15)
                .padding(.vertical,m.accessibility ? 5 : 0).frame(minHeight:36)
                .background(selected ? Color.white : .white.opacity(0.084),in:Capsule())
                .frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(DeckPress()).bcdFocusable("library.scope."+id,cornerRadius:19,action:action)
        .id("library.scope."+id)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    @ViewBuilder private var notices: some View {
        if hub.query.scope == .nativeMac && !visible.isEmpty {
            Text(verbatim:Self.macNote)
                .font(.subheadline).foregroundStyle(DeckInk.muted)
        }
        if let source = hub.query.source, let store=BCDStoreFront(rawValue:source) {
            Button(action:removeSource) {
                Label(store.title,systemImage:"xmark.circle").frame(minHeight:44)
            }
            .accessibilityLabel("取消来源筛选，\(store.title)")
            .bcdFocusable("library.source",action:removeSource)
        }
        if hub.query.text.isEmpty && (hub.query.source==nil || hub.query.source=="steam") {
            if let steam=store.accounts.first(where:{$0.store == .steam && $0.available}),steam.name==nil {
                DeckAction(name:"登录 Steam",symbol:"person.crop.circle",small:true){ store.actions?.signIn(.steam) }
                    .bcdFocusable("library.signin"){ store.actions?.signIn(.steam) }
            }
            ForEach(hub.conflicts.sorted().prefix(3),id:\.self) { id in
                if let item=hub.item(id) {
                    Button { nav.opened=item.game } label: {
                        Label("\(item.game.title) 的本地存档和 Steam 云存档不同，点此检查",systemImage:"exclamationmark.icloud")
                            .foregroundStyle(.orange).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                    }.bcdFocusable("library.conflict."+id) { nav.opened=item.game }
                }
            }
        }
    }
    private func removeSource() {
        hub.query.source=nil
        if focus.focused=="library.source" { focus.focused=nav.search ? "library.search" : "library.filter" }
    }
    private var blank: some View {
        VStack(spacing:18) {
            if hub.query.scope == .nativeMac && hub.query.text.isEmpty && !hub.query.hasFilters {
                DeckBlank(title:Self.macEmpty,note:"登录商店账号后，下拉刷新游戏库以更新平台信息。",symbol:"desktopcomputer")
            } else {
                DeckBlank(title:hub.query.text.isEmpty ? "这里还没有游戏" : "没有匹配的游戏",
                          note:collection == nil ? "可以切换筛选条件，或刷新已连接的商店。" : "长按游戏封面，在菜单里选择「管理合集」。",
                          symbol:"rectangle.stack")
            }
            if hub.query.isRestricted {
                DeckAction(name:"查看全部游戏",symbol:"books.vertical",tone:.subdued) { nav.library(hub) }
                    .bcdFocusable("library.empty") { nav.library(hub) }
            } else {
                DeckAction(name:"导入本地游戏",symbol:"folder.badge.plus") { store.actions?.addGameFromFiles() }
                    .bcdFocusable("library.empty") { store.actions?.addGameFromFiles() }
            }
        }.padding(.vertical,42)
    }
}

private struct DeckLauncherSheet: View {
    let spec:BCDLauncherSpec
    @ObservedObject private var model=BCDLauncherModel.shared
    @EnvironmentObject private var store:BCDStore

    private var order:[String] {
        let status=model.status(spec)
        if status.download != nil { return ["cancel"] }
        if status.handingOver || store.startingJIT == BCDLauncherSpec.gameID(spec.id) { return [] }
        return status.installed ? ["open","reinstall"] : ["install"]
    }

    var body:some View {
        DeckMenuSheet(title:"游戏启动器",prefix:BCDLauncherPanel.prefix,order:order) {
            BCDLauncherPanel(spec:spec,model:model)
                .frame(maxWidth:.infinity)
        }
    }
}

private struct DeckListItem: View {
    let item:DeckItem
    let showImage:Bool
    @Environment(DeckNavigation.self) private var nav
    @EnvironmentObject private var focus:BCDFocus
    @Environment(\.deck) private var m
    private var game:BCDGame { item.game }
    var body: some View {
        BCDGameButton(gameID:item.id,tap:{ nav.opened=game }) {
            let layout=m.accessibility ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
            layout {
                if showImage {
                    BCDGameArt(game:game,kind:.header)
                        .frame(maxWidth:m.accessibility ? .infinity : 100)
                        .frame(height:m.accessibility ? 86 : 48)
                        .clipShape(RoundedRectangle(cornerRadius:6)).accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:5) {
                    DeckLongTitle(text:game.title,active:focus.controllerActive && focus.focused==item.tileKey).font(.headline)
                    Text(verbatim:game.deckSource+"  ·  "+game.deckState).font(.caption).foregroundStyle(DeckInk.muted)
                }
                if !m.accessibility {
                    Spacer()
                    Image(systemName:game.deckStatusSymbol).foregroundStyle(game.deckStatusColor).accessibilityHidden(true)
                }
            }.padding(9).contentShape(Rectangle())
        }.bcdFocusable("library.game."+item.id) { nav.opened=game }
    }
}
