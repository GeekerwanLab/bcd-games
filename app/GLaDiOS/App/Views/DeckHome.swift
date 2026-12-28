// Modified 2026-12-28 for GLaDiOS. Use the interface locale for the last-played summary.
import SwiftUI

struct DeckHome: View {
    @Environment(DeckHub.self) private var hub
    @Environment(DeckNavigation.self) private var nav
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.deck) private var m

    private var pick: DeckItem? {
        hub.carousel.first { $0.id == nav.spotlight } ?? hub.carousel.first
    }
    var body: some View {
        if let current = pick {
            ScrollViewReader { page in
                ScrollView(.vertical) {
                    VStack(alignment:.leading,spacing:0) {
                        DeckHero(item:current)
                            .frame(minHeight:heroHeight + m.headerHeight,alignment:.bottom)
                            .id("deck.spotlight")
                        DeckRail(title: hub.ready.isEmpty ? "我的游戏" : "继续游玩",
                                 games:hub.carousel,selected:current.id,featured:true)
                        DeckLibraryShortcut()
                            .padding(.horizontal,m.margin).padding(.top,17).padding(.bottom,10)
                        if !store.downloads.isEmpty {
                            DeckDownloadShortcut()
                                .padding(.top,18).padding(.horizontal,m.margin)
                        }
                        if !hub.favorites.isEmpty {
                            DeckRail(title:"收藏",games:hub.favorites,more:hub.collections.favorites.count > hub.favorites.count ? { nav.library(hub,.pinned) } : nil)
                                .padding(.top,18)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for:Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 12 } action:{ _,past in
                    nav.scrolledHome=past
                }
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .onChange(of:focus.focused) { _, id in
                    guard let id, focus.controllerActive, !focus.layerOpen else { return }
                    if id.hasPrefix("home.recent.") {
                        nav.spotlight=String(id.dropFirst("home.recent.".count))
                    }
                    if id.hasPrefix("home.recent.") || id.hasPrefix("home.continue.") {
                        withAnimation(reduce ? nil : DeckInk.quick) { page.scrollTo("deck.spotlight",anchor:.top) }
                    } else if id.hasPrefix("home.") {
                        withAnimation(reduce ? nil : DeckInk.quick) { page.scrollTo(id,anchor:.center) }
                    }
                }
            }
        } else {
            DeckWelcome().padding(.top,m.headerHeight)
        }
    }

    private var heroHeight: CGFloat {
        if m.compact { return max(104,min(207, m.height*0.381)) }
        if m.upright { return max(207,min(360, m.height*0.406)) }
        return min(max(218,m.height*0.474),480)
    }
}

/// Cards and artwork have independent lifetimes. A transfer update changes
/// its badge without replacing the hero or restarting its image task.
private struct DeckHero: View {
    @Environment(\.locale) private var locale
    let item: DeckItem
    @Environment(DeckNavigation.self) private var nav
    @Environment(DeckHub.self) private var hub
    @EnvironmentObject private var store: BCDStore
    @Environment(\.deck) private var m
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.bcdMenu) private var menu
    var game: BCDGame { item.game }
    var canPlay: Bool {
        if hub.conflicts.contains(game.id) { return false }
        if case .ready = game.state { return true }
        return false
    }
    var action: String {
        if hub.conflicts.contains(game.id) { return "检查云存档" }
        if case .notInstalled = game.state { return "查看游戏" }
        if game.catalogAvailability == .queued { return "查看下载" }
        #if !IDECK_PREVIEW
        if canPlay,let id=game.deckSteamID,
           let installed=SteamGamesModel.shared.games.first(where:{ $0.id==id }),!installed.deckMacReady,
           DeckMacPorts.installed(installed,owned:SteamOwnedLibrary.shared.game(id)) {
            return "尝试运行"
        }
        #endif
        return canPlay ? (game.isWindowsDesktop ? "进入桌面" : "开始游戏") : "游戏详情"
    }
    private func primary() {
        if game.catalogAvailability == .queued { nav.tab = .downloads }
        else if game.isWindowsDesktop && store.windowsRunning { store.showWindows?() }
        else if canPlay { store.actions?.play(game) }
        else { nav.opened=game }
    }

    var body: some View {
        VStack(alignment:.leading,spacing: m.compact ? 6 : 11) {
            Spacer(minLength:m.upright ? 85 : (m.compact ? 5 : 18))
            if !m.compact {
                HStack(spacing:8) {
                    Text(verbatim:game.deckSource.uppercased()).tracking(1.4).foregroundStyle(.white.opacity(0.87))
                    if !game.isWindowsDesktop {
                        Text("·").foregroundStyle(DeckInk.muted).accessibilityHidden(true)
                        Text(verbatim:game.deckState).foregroundStyle(game.deckStatusColor)
                    }
                    if hub.collections.favorites.contains(game.id) {
                        Image(systemName:"star.fill").foregroundStyle(.yellow)
                    }
                }.font(.caption.weight(.bold))
            }
            Text(verbatim:game.title)
                .font(.system(size:m.compact ? 27 : m.upright ? 32 : min(56,m.width*0.043),weight:.bold))
                .lineLimit(2).minimumScaleFactor(0.70)
                .frame(maxWidth:m.upright ? .infinity : m.width*0.60,alignment:.leading)
                .shadow(color:.black.opacity(0.56),radius:7,y:3)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
            if !m.compact {
                gameSummary
            }
            let layout=m.stackActions ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(spacing:m.upright ? 9 : 12))
            layout {
                DeckAction(name:action,symbol:canPlay ? "play.fill" : "arrow.right",
                           tone:canPlay ? .play : .primary,small:m.compact,fill:m.stackActions,floating:true,action:primary)
                    .bcdFocusable("home.continue."+game.id,cornerRadius:m.compact ? 19 : 24, action:primary)
                    .accessibilityIdentifier("spotlight.primary")
                HStack(spacing:m.upright ? 9 : 12) {
                    if canPlay {
                        DeckAction(name:"详情",symbol:"info.circle",tone:.subdued,small:m.compact,fill:m.stackActions,floating:true) {
                            nav.opened=game
                        }.bcdFocusable("home.details",cornerRadius:m.compact ? 19 : 24) { nav.opened=game }
                    }
                    DeckIcon(symbol:"ellipsis",label:"游戏菜单",size:m.compact ? 44 : 48) {
                        menu?.showCard(game.id)
                    }.deckControlGroup().bcdFocusable("home.more",cornerRadius:22) { menu?.showCard(game.id) }
                }
            }
            .padding(.top,m.compact ? 4 : 9)
            if let id = game.deckSteamID, DeckLaunchProfile.supported(id) {
                DeckLaunchWatch(steamID:id,compact:m.compact)
            }
        }
        .padding(.horizontal,m.margin).padding(.bottom,m.compact ? 13 : 23)
        .padding(.top,m.headerHeight)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomLeading)
        .background {
            ZStack {
                DeckInk.base
                BCDGameArt(game:game,kind:.hero,showTitle:false)
                    .id(game.id)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            .animation(reduce ? nil : .easeInOut(duration:0.31),value:game.id)
            .overlay {
                LinearGradient(stops:[
                    .init(color: DeckInk.base.opacity(m.upright ? 0.30 : 0.90), location:0),
                    .init(color: DeckInk.base.opacity(m.upright ? 0.04 : 0.45), location:0.45),
                    .init(color: .clear,location:1)
                ],startPoint:.leading,endPoint:.trailing)
            }
            .overlay {
                LinearGradient(stops:[
                    .init(color: DeckInk.base.opacity(0.13),location:0),
                    .init(color: DeckInk.base.opacity(m.upright ? 0.52 : 0.04),location:0.48),
                    .init(color: DeckInk.base,location:1)
                ],startPoint:.top,endPoint:.bottom)
            }
        }
        .animation(reduce ? nil : .easeOut(duration:0.18),value:game.id)
    }
    private var gameSummary: some View {
        let layout=m.stackActions ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:12))
        return layout {
            if game.minutesPlayed>0 {
                Label(DeckInk.time(game.minutesPlayed),systemImage:"clock")
            }
            if let last = game.lastPlayed {
                let dates = DeckHistoryDates(locale: locale)
                Text(verbatim: dates.deckText("上次游玩 ", "Last played ") + dates.since(last))
            } else if let size=game.size,size>0 {
                Label(BCDFormat.bytes(size),systemImage:"internaldrive")
            } else if game.minutesPlayed==0 {
                Text(verbatim:game.thirtyTwoBit ? "Windows · 32 位" : "Windows · 64 位")
            }
        }.lineLimit(m.accessibility ? nil : 1).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.88))
            .fixedSize(horizontal:false,vertical:true)
    }
}

private struct DeckRail: View {
    let title: String
    let games: [DeckItem]
    var selected: String?
    var featured = false
    var more: (() -> Void)? = nil
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.deck) private var m
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var owner = UUID()
    private var prefix: String { featured ? "home.recent." : "home.favorites." }
    private var card: CGFloat {
        if m.upright { return min(156,m.width * 0.333) }
        return m.compact ? min(112,max(67,(m.height - m.bar - 72 - max(104,min(207,m.height*0.381))) / 1.5)) : min(194,max(125,m.width*0.142))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack {
                DeckHeading(text:title)
                if let more {
                    Button(action:more) {
                        Label("查看全部收藏",systemImage:"star").font(.subheadline.weight(.medium))
                            .padding(.horizontal,8).frame(minHeight:44)
                    }.bcdFocusable("home.allFavorites",action:more).id("home.allFavorites")
                }
            }.padding(.horizontal,m.margin)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(alignment:.top,spacing:m.gap) {
                        ForEach(games) { item in
                            let id=prefix+item.id
                            DeckPoster(item:item,current:item.id==selected,compact:true,identifier:id) {
                                if !featured || nav.spotlight == item.id || selected == item.id {
                                    nav.opened=item.game
                                } else {
                                    nav.spotlight=item.id
                                }
                            }
                            .frame(width:card)
                            .id(id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical,7)
                }
                .frame(height:card*1.5+14)
                .contentMargins(.horizontal,m.margin,for:.scrollContent)
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .onChange(of:selected) { _,value in
                    if let value {
                        withAnimation(reduce ? nil : DeckInk.spring) { reader.scrollTo(prefix+value) }
                    }
                }
                .onChange(of:focus.focused) { _,id in
                    guard let id, id.hasPrefix(prefix),focus.controllerActive else{return}
                    withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id) }
                }
            }
        }
        .onAppear { connect() }
        .onChange(of:games.map(\.id)) { _,_ in connect() }
        .onDisappear { focus.removeNavigator(prefix,owner:owner) }
    }
    private func connect() {
        let keys = games.map { prefix+$0.id }
        focus.setNavigator(prefix, owner:owner) { [weak focus] direction in
            guard let focus, let id=focus.focused, let current=keys.firstIndex(of:id) else { return false }
            switch direction {
            case .left,.right:
                let index=max(0,min(keys.count-1,current + (direction == .left ? -1 : 1)))
                focus.focused=keys[index]
                return true
            default: return false
            }
        }
    }
}

struct DeckPoster: View {
    let item: DeckItem
    var current = false
    var compact = false
    let identifier: String
    let activate: () -> Void
    @Environment(\.bcdMenu) private var menu
    @Environment(DeckHub.self) private var hub
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduce
    @EnvironmentObject private var focus: BCDFocus
    private var game: BCDGame { item.game }
    private var starred: Bool { hub.collections.favorites.contains(item.id) }
    var body: some View {
        BCDGameButton(gameID:item.id,tap:activate) {
            VStack(alignment:.leading,spacing:8) {
                Color.clear.aspectRatio(2/3,contentMode:.fit)
                    .overlay { BCDGameArt(game:game).accessibilityHidden(true) }
                    .overlay(alignment:.bottomLeading) { badge }
                    .overlay(alignment:.topTrailing) {
                        if starred {
                            Image(systemName:"star.fill").font(.caption.weight(.bold)).foregroundStyle(.yellow)
                                .padding(6).background(.black.opacity(0.63),in:Circle()).padding(7)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius:13,style:.continuous))
                    .overlay {
                        let shape=RoundedRectangle(cornerRadius:13,style:.continuous)
                        shape.strokeBorder(.white.opacity(0.13),lineWidth:0.6)
                        if current && !focus.controllerActive {
                            shape.inset(by:-3).stroke(DeckInk.active,lineWidth:2.5)
                                .shadow(color:DeckInk.active.opacity(0.34),radius:5)
                        }
                    }
                    .animation(reduce ? nil : DeckInk.quick,value:current)
                if !compact {
                    VStack(alignment:.leading,spacing:4) {
                        DeckLongTitle(text:game.title,active:focus.controllerActive && focus.focused == identifier)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        Text(verbatim: game.deckSource + "  ·  " + game.deckState)
                            .font(.caption).lineLimit(1).foregroundStyle(DeckInk.muted)
                    }
                }
            }.contentShape(Rectangle())
        }
        .bcdFocusable(identifier,cornerRadius:11,action:activate)
        .accessibilityElement(children:.ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { activate() }
        .accessibilityLabel(Text(verbatim:game.title))
        .accessibilityValue(Text(verbatim:game.deckState))
        .accessibilityIdentifier(identifier)
        .accessibilityAction(named:Text("游戏菜单")) { menu?.showCard(item.id) }
        .accessibilityAction(named:Text(starred ? "取消收藏" : "加入收藏")) {
            hub.changeCollections { $0.toggle(item.id) }
        }
        .accessibilityAction(named:Text("管理合集")) { nav.arrange=game }
    }
    @ViewBuilder private var badge: some View {
        if hub.conflicts.contains(item.id) || game.catalogAvailability != .cloud {
            let differing=hub.conflicts.contains(item.id)
            Image(systemName:differing ? "icloud.slash.fill" : game.deckStatusSymbol)
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(differing ? .orange : game.deckStatusColor)
                .padding(5).background(.black.opacity(0.69),in:Circle())
                .padding(7)
        }
    }
}

private struct DeckWelcome: View {
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckNavigation.self) private var nav
    var body: some View {
        ScrollView {
            VStack(spacing:22) {
                DeckMark().frame(width:70,height:70).accessibilityHidden(true)
                DeckBlank(title:"从游戏库开始",note:"连接商店账号，同步已拥有的游戏。也可以从「文件」导入本地 Windows 游戏。",symbol:"gamecontroller")
                DeckAction(name:"连接商店账号",symbol:"person.crop.circle") { nav.open(.accounts) }
                    .bcdFocusable("home.accounts"){nav.open(.accounts)}
                DeckAction(name:"导入本地游戏",symbol:"folder",tone:.subdued) { store.actions?.addGameFromFiles() }
                    .bcdFocusable("home.import"){store.actions?.addGameFromFiles()}
            }.frame(maxWidth:.infinity).padding(.vertical,42)
        }
    }
}

private struct DeckLibraryShortcut: View {
    @Environment(DeckHub.self) private var hub
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.deck) private var m
    var body: some View {
        Button { nav.library(hub) } label: {
            HStack(spacing:14) {
                Image(systemName:"books.vertical").font(.title2).foregroundStyle(DeckInk.active)
                let layout=m.stackActions ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout())
                layout {
                    Text("全部游戏").font(.headline)
                    if !m.stackActions { Spacer() }
                    Text("\(hub.installed) 已安装 · \(hub.total) 款").font(.subheadline).foregroundStyle(DeckInk.muted)
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.right").font(.footnote.bold())
            }.padding(17).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:13))
        }.buttonStyle(DeckPress()).bcdFocusable("home.library"){ nav.library(hub) }.id("home.library")
    }
}
