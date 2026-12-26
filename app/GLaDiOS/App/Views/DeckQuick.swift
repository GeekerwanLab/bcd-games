import SwiftUI
import NetworkExtension

struct DeckQuick: View {
    @Environment(DeckNavigation.self) private var nav
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckHub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var link = DeckJITNetwork.shared

    private struct Action: Identifiable {
        let id: String
        let title: String
        let icon: String
        var value: String? = nil
        let run: () -> Void
    }

    // One JIT action for the current state. Configuration lives in Settings.
    private var jit: Action {
        switch store.system.jit {
        case .on:
            return Action(id:"jit",title:"JIT 与 VPN",icon:"bolt.fill",value:"已开启",run:useJIT)
        case .waiting:
            return Action(id:"jit",title:"JIT 与 VPN",icon:"bolt",value:"正在连接",run:useJIT)
        case .off:
            return Action(id:"jit",title:link.quickPrompt.title,icon:"bolt.circle",run:useJIT)
        }
    }

    private func useJIT() {
        guard store.system.jit == .off else { close { nav.open(.jit) }; return }
        switch link.quickPrompt {
        case .enable,.connectAutomatically:
            close { store.actions?.enableJIT() }
        case .connectOnce:
            link.manual(true) { close { store.actions?.enableJIT() } }
        case .busy,.pair,.needsVPN,.occupied:
            close { nav.open(.jit) }
        }
    }

    private var actions: [Action] {
        var items = [jit]
        if !store.system.increasedMemoryLimit {
            items.append(Action(id:"memory",title:"提高内存上限",icon:"memorychip",value:"未授权") {
                close { nav.open(.memory) }
            })
        }
        if store.windowsRunning, let show = store.showWindows {
            items.append(Action(id:"return",title:"返回 Windows 桌面",icon:"macwindow") { close(show) })
        } else if let windows = store.games.first(where: { $0.isWindowsDesktop }) {
            items.append(Action(id:"desktop",title:"Windows 桌面",icon:"macwindow",value:windows.deckState) {
                close { nav.opened=windows }
            })
        }
        if !hub.conflicts.isEmpty {
            items.append(Action(id:"cloud",title:"检查云存档",icon:"icloud.slash",value:"\(hub.conflicts.count) 款") {
                close { nav.library(hub,.needsAttention) }
            })
        }
        items.append(Action(id:"import",title:"导入本地游戏",icon:"folder.badge.plus") {
            close { store.actions?.addGameFromFiles() }
        })
        return items
    }

    var body: some View {
        let items = actions
        DeckMenuSheet(title:"快速访问",prefix:"deck.quick.",order:items.map(\.id)) {
            DeckSheetGroup {
                ForEach(items) { item in
                    Button(action:item.run) {
                        let row=type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout())
                        row {
                            if type.isAccessibilitySize { Text(verbatim:item.title) }
                            else { Label(item.title,systemImage:item.icon); Spacer() }
                            if let value = item.value {
                                Text(verbatim:value).font(.subheadline).foregroundStyle(.white.opacity(0.86))
                            }
                        }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                            .padding(.vertical,type.isAccessibilitySize ? 6 : 0).contentShape(Rectangle())
                    }
                    .deckFocus("deck.quick."+item.id,action:item.run)
                }
            }
            if let notice=link.notice {
                Text(verbatim:notice).font(.footnote).foregroundStyle(.orange)
            }
        }
        .presentationDetents(type.isAccessibilitySize ? [.large] :
            [items.count <= 2 && link.notice == nil ? .height(234) : .medium,.large])
        .presentationDragIndicator(.visible)
        .onAppear { link.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:.NEVPNStatusDidChange)) { _ in link.changed() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in link.refresh() }
    }
    private func close(_ then:@escaping ()->Void) {
        nav.afterQuick=then
        dismiss()
    }
}
