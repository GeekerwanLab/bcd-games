// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// The shelf only exists on the Store tab. The user explicitly submits a
/// search. Typing, including composition in a Chinese IME, stays on-device.
private extension DeckOffer {
    var focusKey:String { "store.game."+String(id) }
}
struct DeckStore: View {
    let searchRequest: Int
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.deck) private var m
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var typing:Bool
    @State private var term=""
    @State private var submitted=""
    @State private var selected=DeckShelf.hot
    @State private var feed=DeckShowcase()
    @State private var matches=[DeckOffer]()
    @State private var loading=true
    @State private var issue:DeckShopError?
    private var failure:Bool { issue != nil }
    @State private var web:DeckSteamLink?
    @State private var focusBefore:Bool?
    @State private var revision=0
    @State private var fetchEpoch=0
    @State private var owner=UUID()
    private var filtering: Bool { !submitted.isEmpty }
    private var games:[DeckOffer] { filtering ? matches : feed[selected] }
    private var landscape: Bool { m.width > m.height }
    private var split: Bool { !landscape && !filtering && games.count>4 && !m.accessibility && width > 790 && !m.compact }
    private var columns:Int { landscape ? 2 : m.accessibility ? (m.upright ? 1 : 2) : max(2,min(5,Int((width+m.gap)/(m.upright ? 170 : 235)))) }
    private var width:CGFloat { max(1,m.width-2*m.margin) }
    private var address:DeckSteamLink { filtering ? .search(submitted) : .store }
    private func key(_ offer:DeckOffer)->String { offer.focusKey }

    var body:some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:m.compact ? 10 : 17) {
                    heading.id("store.top")
                    bar
                    content
                    footer
                }.padding(.horizontal,m.margin).padding(.top,m.compact ? 7 : 16).padding(.bottom,32)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await fetch(revision,true) }
            .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
            .onChange(of:searchRequest) { _,_ in
                reader.scrollTo("store.top",anchor:.top)
                typing=true
                if focus.controllerActive { focus.focused="store.search" }
            }
            .onChange(of:focus.focused) { _,target in
                guard focus.controllerActive,let target,target.hasPrefix("store.") else {return}
                let top = ["store.cart","store.search","store.clear","store.web"].contains(target) || target.hasPrefix("store.category.")
                withAnimation(reduce ? nil : DeckInk.quick) {
                    reader.scrollTo(top ? "store.top" : target,anchor:top ? .top : .center)
                }
            }
            .onChange(of:paths,initial:true) { _,next in register(next) }
            .onDisappear { focus.removeNavigator("store.",owner:owner) }
        }
        .task(id:revision) { await fetch(revision,revision > 0 && failure) }
        .bcdGamePage($opening,from:"Store")
        .bcdCompatibility($review)
        .fullScreenCover(item:$web,onDismiss:restore) { destination in
            DeckSteamWebsite(destination:destination).ignoresSafeArea()
        }
        #if IDECK_PREVIEW
        .onAppear {
            if let q=UserDefaults.standard.string(forKey:"DeckShopTerm") { term=q; submit() }
            if let s=UserDefaults.standard.string(forKey:"DeckShopShelf"), let shelf=DeckShelf(rawValue:s) { selected=shelf }
        }
        #endif
    }

    private var heading:some View {
        let stacked=m.upright || (m.accessibility && m.narrow)
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(spacing:14))
        return layout {
            HStack(spacing:10) {
                Text("Steam 商店")
                    .font(m.compact ? .title3.bold() : .title.bold()).lineLimit(m.accessibility ? nil : 1)
                    .fixedSize(horizontal:!m.accessibility,vertical:true)
                    .accessibilityAddTraits(.isHeader)
                if stacked { Spacer(); links }
            }
            if !stacked { Spacer(minLength:0) }
            HStack(spacing:5) {
                Button(action:submit) {
                    Image(systemName:"magnifyingglass").font(.system(size:18,weight:.medium)).frame(width:44,height:44)
                }.buttonStyle(.plain).accessibilityLabel("搜索 Steam")
                    .bcdFocusable("store.search") { typing=true }
                TextField(m.accessibility ? "搜索" : "搜索 Steam 商店",text:$term)
                    .submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($typing).onSubmit(submit)
                    .frame(minHeight:44).accessibilityLabel("搜索 Steam 商店")
                    .accessibilityIdentifier("store.query")
                if typing || !term.isEmpty || filtering {
                    Button(action:reset) {
                        Image(systemName:"xmark.circle.fill").symbolRenderingMode(.hierarchical)
                            .font(.system(size:21))
                            .frame(width:44,height:44)
                    }.accessibilityLabel("清除搜索").bcdFocusable("store.clear",action:reset)
                }
            }
            .padding(.horizontal,7)
            .frame(maxWidth:stacked ? .infinity : m.narrow ? 262 : 334)
            .background(.white.opacity(0.088),in:Capsule())
            .overlay(Capsule().strokeBorder(typing ? DeckInk.active : DeckInk.line,lineWidth:typing ? 1.5 : 0.6))
            if !stacked { links }
        }
    }

    private var links: some View {
        HStack(spacing:1) {
            DeckIcon(symbol:"cart",label:"Steam 购物车",size:44) { present(.cart) }
                .bcdFocusable("store.cart") { present(.cart) }
                .accessibilityIdentifier("store.cart")
            DeckIcon(symbol:"globe",label:"打开 Steam 官网",size:44) { present(.store) }
                .bcdFocusable("store.web") { present(.store) }
                .accessibilityIdentifier("store.web")
        }.padding(.horizontal,4).deckControlGroup()
    }
    private var bar:some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    if filtering {
                        Text(verbatim:"“\(submitted)”").font(.headline).lineLimit(1)
                        if !loading && !failure { Text("\(games.count) 项").foregroundStyle(DeckInk.muted).font(.subheadline) }
                    } else {
                        ForEach(DeckShelf.allCases) { shelf in
                            let active=selected == shelf
                            Button { selected=shelf } label: {
                                Text(verbatim:shelf.title).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(active ? DeckInk.base : Color.white.opacity(0.87))
                                    .padding(.horizontal,m.upright ? 13 : 17).padding(.vertical,m.accessibility ? 5 : 0)
                                    .frame(minHeight:m.compact ? 34 : 38)
                                    .background(active ? Color.white : .white.opacity(0.085),in:Capsule())
                                    .frame(minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(DeckPress())
                            .accessibilityAddTraits(active ? [.isSelected] : [])
                            .bcdFocusable("store.category."+shelf.rawValue) { selected=shelf }
                            .id("store.category."+shelf.rawValue)
                        }
                    }
                    if loading { ProgressView().padding(.leading,5) }
                }.padding(.vertical,3)
            }.scrollIndicators(.hidden)
            .onChange(of:focus.focused) { _,id in
                guard focus.controllerActive,let id,id.hasPrefix("store.category.") else {return}
                withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id,anchor:.center) }
            }
        }
    }

    @ViewBuilder private var content:some View {
        if failure && !games.isEmpty {
            Text((issue?.title ?? "刷新失败")+"。当前展示上次载入的内容。").foregroundStyle(DeckInk.muted)
        }
        if games.isEmpty {
            VStack(spacing:15) {
                if loading {
                    Text("正在连接 Steam…").foregroundStyle(DeckInk.muted)
                } else {
                    Image(systemName:failure ? "wifi.exclamationmark" : "magnifyingglass")
                        .font(.largeTitle).foregroundStyle(DeckInk.muted)
                    Text(issue?.title ?? "没有找到相关游戏").font(.title3.bold())
                    if let issue {
                        Text(issue.detail)
                            .multilineTextAlignment(.center).font(.subheadline).foregroundStyle(DeckInk.muted)
                    }
                    let actions=m.stackActions ? AnyLayout(VStackLayout(spacing:12)) : AnyLayout(HStackLayout(spacing:12))
                    actions {
                        if failure {
                            DeckAction(name:"重新载入",symbol:"arrow.clockwise",tone:.subdued,small:true) { revision &+= 1 }
                                .bcdFocusable("store.retry") { revision &+= 1 }
                        }
                        DeckAction(name:filtering ? "在 Steam 搜索" : "打开 Steam 商店",symbol:"safari",small:true) { present(address) }
                            .bcdFocusable("store.browser") {present(address)}
                    }
                }
            }.frame(maxWidth:.infinity,minHeight:185).padding(.vertical,12)
        } else {
            if split {
                let first=floor((width-m.gap)*0.565)
                let height=first/2.05+54
                HStack(spacing:m.gap) {
                    card(games[0],.feature).frame(width:first,height:height)
                    VStack(spacing:10) {
                        ForEach(games[1...3]) { offer in
                            card(offer,.compact).frame(height:(height-20)/3)
                        }
                    }
                }
            }
            let rowMode=landscape && !m.accessibility
            let shelves=games.dropFirst(split ? 4 : 0)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:m.gap),count:columns),spacing:m.gap) {
                ForEach(shelves,id:\.focusKey) { offer in
                    if rowMode {
                        card(offer,.compact).frame(height:max(84,min(161,(width-m.gap)/9)))
                    } else { card(offer,.standard) }
                }
            }.scrollTargetLayout().id("store.layout.\(rowMode).\(columns)")
        }
    }
    private func card(_ item:DeckOffer,_ format:DeckShopRow.Format) -> some View {
        let game=store.deck.item("steam."+String(item.id))?.game
        let id=key(item)
        return DeckShopRow(game:item,format:format,owned:game != nil,coming:!filtering && selected == .soon,key:id) {
            present(.product(item.id))
        }
        .contextMenu {
            Button { present(.product(item.id)) } label: { Label("在 Steam 中查看",systemImage:"safari") }
            if let game {
                Button { opening=game } label: {Label("在游戏库中查看",systemImage:"books.vertical")}
                Button { review=game } label: {Label("查看兼容性",systemImage:"checkmark.seal")}
            }
        }.id(id)
    }
    @State private var opening:BCDGame?
    @State private var review:BCDGame?
    private var footer:some View {
        VStack(alignment:.leading,spacing:14) {
            if !games.isEmpty {
                Button { present(address) } label: {
                    Label(filtering ? "在 Steam 查看全部结果" : "在 Steam 浏览更多游戏",systemImage:"safari")
                        .frame(minHeight:44).multilineTextAlignment(.leading)
                }.bcdFocusable("store.all") { present(address) }
                    .font(.subheadline.weight(.medium)).foregroundStyle(DeckInk.active)
            }
            Text("登录和购买由 Steam 官网处理。标价仅供参考，实际价格和可用地区以 Steam 结算页为准。")
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,5)
    }
    private func submit() {
        let q=DeckSteamLink.clean(term)
        if q.isEmpty && !filtering { typing=true;return }
        typing=false
        term=q
        submitted=q
        matches=[]
        loading=true
        issue=nil
        revision &+= 1
    }
    private func reset() {
        typing=false;term=""
        if focus.controllerActive { focus.focused="store.search" }
        if filtering { submit() }
    }
    @MainActor private func fetch(_ token:Int,_ force:Bool) async {
        let q=submitted
        fetchEpoch &+= 1
        let epoch=fetchEpoch
        loading=true
        do {
            #if IDECK_PREVIEW
            let next:DeckShowcase
            if let fixture=try DeckFixtures.shop(term:q) { next=fixture }
            else { next=try await DeckShopClient.shared.load(term:q,refresh:force) }
            #else
            let next=try await DeckShopClient.shared.load(term:q,refresh:force)
            #endif
            guard !Task.isCancelled,token==revision,q==submitted,epoch==fetchEpoch else {return}
            if q.isEmpty { feed=next } else { matches=next[.hot] }
            issue=nil
        } catch {
            guard !Task.isCancelled,token==revision,q==submitted,epoch==fetchEpoch else {return}
            issue=DeckShopError.classify(error)
        }
        loading=false
    }
    private func present(_ link:DeckSteamLink) {
        guard web == nil else { return }
        typing=false
        focusBefore=focus.enabled
        focus.enabled=false
        web=link
    }
    private func restore() {
        if let enabled=focusBefore { focus.enabled=enabled;focusBefore=nil }
    }
    private var paths:[[String]] {
        let all=games.map(key)
        let n=split ? 4 : 0
        var rows=split ? [[all[0],all[1]],[all[0],all[2]],[all[0],all[3]]] : []
        for i in stride(from:n,to:all.count,by:columns) {
            rows.append(Array(all[i..<min(all.count,i+columns)]))
        }
        return rows
    }
    private func register(_ paths:[[String]]) {
        let hero=split
        focus.setNavigator("store.",owner:owner) { [weak focus] direction in
            guard let focus,let id=focus.focused else {return false}
            let links=["store.search","store.clear","store.cart","store.web"].filter(focus.hasControl)
            let shelves=DeckShelf.allCases.map{"store.category."+$0.rawValue}.filter(focus.hasControl)
            let active="store.category."+selected.rawValue
            let tab=shelves.contains(active) ? active : (shelves.first ?? "store.search")
            let fallback=["store.retry","store.browser"].filter(focus.hasControl)
            let footer=["store.all"].filter(focus.hasControl)
            @MainActor func linear(_ ids:[String],up:String?,down:String?)->Bool {
                guard let i=ids.firstIndex(of:id) else {return false}
                let target:String?
                switch direction {
                case .left:target=i>0 ? ids[i-1] : id
                case .right:target=i+1<ids.count ? ids[i+1] : id
                case .up:target=up
                case .down:target=down
                }
                if let target {focus.focused=target}
                return true
            }
            let content=paths.first?.first ?? fallback.first ?? footer.first
            if linear(links,up:nil,down:shelves.isEmpty ? content : tab) {return true}
            if linear(shelves,up:"store.search",down:content) {return true}
            if linear(fallback,up:tab,down:footer.first) {return true}
            if linear(footer,up:paths.last?.first ?? fallback.first ?? tab,down:nil) {return true}
            guard let y=paths.firstIndex(where:{$0.contains(id)}),let x=paths[y].firstIndex(of:id) else {return false}
            var row=y, col=x
            switch direction {
            case .up:row-=1
            case .down:row += hero && y == 0 && x == 0 ? 3 : 1
            case .left:col-=1
            case .right:col+=1
            }
            guard row>=0 else {focus.focused=tab;return true}
            guard row<paths.count else {
                if let last=footer.first {focus.focused=last}
                return true
            }
            if row != y { col=min(paths[row].count-1,col) }
            guard paths[row].indices.contains(col) else {return true}
            focus.focused=paths[row][col]
            return true
        }
    }
}
