// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension DeckQuery {
    var scopeKey:String {
        if let collection { return "library.scope.folder."+collection }
        return "library.scope.type."+scope.rawValue
    }
}

/// Explicit boundaries join the toolbar, tabs and lazy content. Horizontal
/// movement inside a rail and movement within a grid belong to those views.
@MainActor enum DeckShellRoute {
    private static let libraryTools = ["library.view","library.filter","library.tools",
                                       "library.search","library.clear","library.cancel"]
    private static func notices(_ focus:BCDFocus) -> [String] {
        ["library.source","library.signin"].filter(focus.hasControl) + focus.visibleControls("library.conflict.")
    }
    private static func scope(_ focus:BCDFocus,_ query:DeckQuery) -> String? {
        if focus.hasControl(query.scopeKey) { return query.scopeKey }
        return focus.visibleControls("library.scope.").first
    }
    static func aboveGames(_ focus:BCDFocus,_ query:DeckQuery) -> String {
        notices(focus).last ?? scope(focus,query) ?? libraryTools.first(where:focus.hasControl) ?? "deck.header.search"
    }

    static func move(_ direction:BCDMove,from id:String?,focus:BCDFocus,
                     nav:DeckNavigation,store:BCDStore) -> Bool {
        let hub=store.deck
        let bar="deck.header."
        let here=bar+"tab."+nav.tab.rawValue
        func go(_ next:String?) -> Bool {
            guard let next else { return false }
            focus.focused=next
            return true
        }
        func first(_ prefix:String)->String? {focus.visibleControls(prefix).first}
        func games() -> String? {
            first("library.empty") ?? hub.results.first.map { "library.game."+$0.id }
        }
        func primary()->String? {
            switch nav.tab {
            case .home:return first("home.continue.") ?? first("home.accounts") ?? first("home.recent.")
            case .library:
                return first("library.search") ?? scope(focus,hub.query) ?? games() ?? first("library.tools")
            case .store:return first("store.category.") ?? first("store.search")
            case .downloads:return "downloads.storage"
            }
        }
        guard let id else {return go(primary() ?? here)}
        func header(_ tool: String?=nil)->Bool {
            nav.returnFromHeader=id
            return go(tool.map{bar+$0} ?? (nav.tabsBelowContent ? bar+"search" : here))
        }
        func bottom()->Bool {
            if nav.tabsBelowContent { nav.returnFromHeader=id; return go(here) }
            return true
        }
        if id.hasPrefix(bar) {
            let tabs=DeckNavigation.tabs.map {bar+"tab."+$0.rawValue}
            let tools=[bar+"search",bar+"quick",bar+"settings"]
            let footer=nav.tabsBelowContent && tabs.contains(id)
            if direction == .down || direction == .up {
                guard direction == (footer ? .up : .down) else { return true }
                if let previous=nav.returnFromHeader,focus.hasControl(previous) { return go(previous) }
                return go(primary())
            }
            let items=nav.tabsBelowContent ? (footer ? tabs : tools) : tabs+tools
            guard let index=items.firstIndex(of:id) else {return go(here)}
            return go(items[max(0,min(items.count-1,index+(direction == .right ? 1 : -1)))])
        }
        switch nav.tab {
        case .home:
            let main=id.hasPrefix("home.continue.") || ["home.more","home.details","home.accounts"].contains(id)
            if main,let key=first("home.continue."),let primaryFrame=focus.frame(of:key),
               let more=focus.frame(of:"home.more"),more.minY >= primaryFrame.maxY {
                if id==key && direction == .down { return go(first("home.details") ?? "home.more") }
                if id != key && direction == .up { return go(key) }
            }
            if main && direction == .up {return header(id=="home.more" ? "search" : nil)}
            if id=="home.more" && direction == .right {return header("search")}
            if main && direction == .down, let item=hub.carousel.first(where:{$0.id==nav.spotlight}) ?? hub.carousel.first {
                return go("home.recent."+item.id)
            }
            if id=="home.accounts" && direction == .down { return go("home.import") }
            if id=="home.import" {
                if direction == .up { return go("home.accounts") }
                if direction == .down { return bottom() }
            }
            if id.hasPrefix("home.recent.") {
                if direction == .down {return go("home.library")}
                if direction == .up {return go(primary())}
            }
            if id=="home.library" && direction == .up,let item=hub.carousel.first(where:{$0.id==nav.spotlight}) ?? hub.carousel.first {
                return go("home.recent."+item.id)
            }
            let favorites=first("home.allFavorites") ?? first("home.favorites.")
            let following=store.downloads.isEmpty ? favorites : "home.downloads"
            if id=="home.library" && direction == .down { return go(following) || bottom() }
            if id=="home.downloads" {
                if direction == .up {return go("home.library")}
                if direction == .down {return go(favorites) || bottom()}
            }
            if id=="home.allFavorites" {
                if direction == .up {return go(store.downloads.isEmpty ? "home.library" : "home.downloads")}
                if direction == .down {return go(first("home.favorites.")) || bottom()}
            }
            if id.hasPrefix("home.favorites.") {
                if direction == .up {return go(first("home.allFavorites") ?? (store.downloads.isEmpty ? "home.library" : "home.downloads"))}
                if direction == .down {return bottom()}
            }
        case .downloads:
            let jobs=store.downloads.map { "downloads."+$0.id }
            if id == "downloads.storage" {
                if direction == .up {return header("settings")}
                if direction == .down {return go(jobs.first ?? "downloads.library")}
            }
            if id == "downloads.library" {
                if direction == .up {return go("downloads.storage")}
                if direction == .down {return bottom()}
            }
            if let index=jobs.firstIndex(where: { id==$0 || id==$0+".cancel" }) {
                switch direction {
                case .left:return go(jobs[index])
                case .right:return go(jobs[index]+".cancel")
                case .up:return go(index>0 ? jobs[index-1] : "downloads.storage")
                case .down:return index+1<jobs.count ? go(jobs[index+1]) : bottom()
                }
            }
        case .library:
            if id.hasPrefix("library.game.") { return false }
            let tools=libraryTools.filter(focus.hasControl)
            let messages=notices(focus)
            let chips=focus.visibleControls("library.scope.")
            func along(_ row:[String],_ index:Int)->Bool {
                let next=index+(direction == .left ? -1 : 1)
                return row.indices.contains(next) ? go(row[next]) : true
            }
            if let i=tools.firstIndex(of:id) {
                switch direction {
                case .up:return header(id=="library.tools" ? "settings" : "search")
                case .down:return go(scope(focus,hub.query) ?? messages.first ?? games())
                case .left,.right:return along(tools,i)
                }
            }
            if let i=chips.firstIndex(of:id) {
                switch direction {
                case .up:return go(tools.first) || header()
                case .down:return go(messages.first ?? games())
                case .left,.right:return along(chips,i)
                }
            }
            if let i=messages.firstIndex(of:id) {
                if direction == .up {return go(i>0 ? messages[i-1] : scope(focus,hub.query) ?? tools.first)}
                if direction == .down {return go(i+1<messages.count ? messages[i+1] : games())}
            }
            if id=="library.empty" {
                if direction == .up {return go(aboveGames(focus,hub.query))}
                if direction == .down {return bottom()}
            }
        case .store:
            if ["store.search","store.clear","store.web","store.cart"].contains(id) && direction == .up {
                return header(id=="store.web" ? "settings" : id=="store.cart" ? "quick" : "search")
            }
            if ["store.all","store.retry","store.browser"].contains(id) && direction == .down {return bottom()}
        }
        return false
    }
}
