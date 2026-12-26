import SwiftUI
import UIKit

struct DeckHeader: View {
    @Environment(DeckNavigation.self) private var nav
    @Environment(DeckHub.self) private var hub
    @Environment(\.deck) private var m
    @EnvironmentObject private var focus: BCDFocus

    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let width = m.width - 2*m.margin
        HStack(spacing: m.compact ? 4 : m.upright ? 5 : 9) {
            HStack(spacing:7) {
                DeckMark().frame(width:m.compact ? 27 : 32,height:m.compact ? 27 : 32)
                if !m.narrow || m.upright {
                    Text(verbatim:"GLaDiOS")
                        .font(.system(size:m.upright ? 20 : 22,weight:.bold,design:.rounded))
                        .tracking(-0.55)
                }
            }.frame(minHeight:44).accessibilityHidden(true)
            Spacer(minLength:6)
            HStack(spacing:7) {
                if width >= 990 && !m.accessibility && !m.compact {
                    DeckSystem()
                    Divider().frame(height:21).padding(.horizontal,3)
                }
                HStack(spacing:m.compact ? 0 : 2) {
                    let side: CGFloat = 44
                    DeckIcon(symbol:"magnifyingglass",label:nav.tab == .store ? "搜索商店" : nav.tab == .library && nav.search ? "结束搜索" : "搜索游戏库",selected:nav.tab == .library && nav.search,size:side) {
                        nav.find(hub)
                    }.bcdFocusable("deck.header.search",cornerRadius:side/2) { nav.find(hub) }
                        .accessibilityIdentifier("deck.search")
                    DeckIcon(symbol:"slider.horizontal.3",label:"快速访问",size:side) { nav.quick=true }
                        .bcdFocusable("deck.header.quick",cornerRadius:side/2) { nav.quick=true }
                        .accessibilityIdentifier("deck.quick")
                    DeckIcon(symbol:"gearshape",label:"设置",size:side) { nav.open() }
                        .bcdFocusable("deck.header.settings",cornerRadius:side/2) { nav.open() }
                        .accessibilityIdentifier("deck.settings")
                }.padding(.horizontal,3)
                .accessibilityHidden(nav.coversShell || focus.layerOpen)
                .deckControlGroup()
            }
        }
        .padding(.horizontal,m.margin)
        .overlay {
            if !m.upright { DeckTabs(footer:false) }
        }
        .frame(height:m.bar)
        .padding(.top,m.safeTop)
        .background {
            if nav.tab == .home && nav.scrolledHome && !solid && contrast == .standard {
                Rectangle()
                    .fill(.regularMaterial)
                    .mask(LinearGradient(stops:[.init(color:.black,location:0.71),.init(color:.clear,location:1)],
                                         startPoint:.top,endPoint:.bottom))
                    .padding(.bottom,-22).ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false)
            } else if nav.tab == .home && !solid && contrast == .standard {
                // Keep the hero visible behind the controls. No full-window blur.
                LinearGradient(colors:[DeckInk.base.opacity(0.78),DeckInk.base.opacity(0.53),.clear],
                    startPoint:.top,endPoint:.bottom)
                    .padding(.bottom,-20).ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false)
            } else if solid || contrast == .increased {
                DeckInk.top.ignoresSafeArea(edges:.top)
            }
        }
    }
}

struct DeckTabs: View {
    let footer: Bool
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.deck) private var m
    @EnvironmentObject private var focus: BCDFocus
    @EnvironmentObject private var store: BCDStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var wide:Bool { m.width-2*m.margin >= 785 && !m.compact }
    private var shoulders:Bool { m.width-2*m.margin >= 1090 || ((m.width-2*m.margin) >= 875 && (m.width-2*m.margin) < 990) }
    @Namespace private var current

    var body: some View {
        HStack(spacing:footer ? 1 : 2) {
            if !footer && focus.controllerActive && shoulders { shoulder("LB") }
            ForEach(DeckNavigation.tabs) { tab in
                let selected = nav.mainTab == tab
                let close = !wide && !footer
                let layout=footer ? AnyLayout(VStackLayout(spacing:3)) : AnyLayout(HStackLayout(spacing:6))
                Button { nav.tab=tab } label: {
                    layout {
                        if footer || !close {
                            Image(systemName: tab.deckIcon)
                                .symbolVariant(selected ? .fill : .none)
                                .font(.system(size:footer ? 17 : 15,weight:.medium))
                                .overlay(alignment:.topTrailing) {
                                    if tab == .downloads && !store.downloads.isEmpty {
                                        Circle().fill(DeckInk.active).frame(width:8,height:8).offset(x:5,y:-3)
                                    }
                                }
                        }
                        Text(verbatim:tab.deckTitle)
                            .font(.system(size:footer ? 13 : m.narrow ? 15 : 16, weight:selected ? .bold : .medium))
                            .lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal,footer ? 4 : close ? (m.width-2*m.margin<545 ? 7 : 11) : 15)
                    .frame(maxWidth:footer ? .infinity : nil,minHeight:footer ? 50 : 44)
                    .foregroundStyle(selected ? Color(red:0.63,green:0.88,blue:1) : Color.white.opacity(0.93))
                    .contentShape(Rectangle())
                    .background {
                        if selected {
                            Capsule()
                                .fill(.white.opacity(0.13))
                                .matchedGeometryEffect(id:"deck.route",in:current)
                        }
                    }
                }
                .bcdFocusable("deck.header.tab."+tab.rawValue,cornerRadius:21) { nav.tab=tab }
                .accessibilityIdentifier("tab."+tab.rawValue)
                .accessibilityLabel(Text(verbatim:tab.deckTitle))
                .accessibilityValue(Text(verbatim:tab == .downloads && !store.downloads.isEmpty ? "\(store.downloads.count) 项任务" : ""))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .buttonStyle(DeckPress())
            }
            if !footer && focus.controllerActive && shoulders { shoulder("RB") }
        }
        .padding(m.compact ? 3 : 4)
        .accessibilityHidden(nav.coversShell || focus.layerOpen)
        .deckControlGroup()
        .animation(reduce ? nil : DeckInk.spring,value:nav.tab)
    }
    private func shoulder(_ key: String) -> some View {
        Text(verbatim:key).font(.caption2.bold()).foregroundStyle(DeckInk.muted)
            .padding(.horizontal,5).padding(.vertical,2)
            .overlay(RoundedRectangle(cornerRadius:4).stroke(DeckInk.dim,lineWidth:1))
    }
}

/// Status updates are isolated from the game carousel. The clock changes once
/// per minute. Battery state uses notifications and only while in the shell.
private struct DeckSystem: View {
    @EnvironmentObject private var store: BCDStore
    @Environment(\.deck) private var m
    @State private var battery: Int?
    @State private var ownsBattery = false
    @State private var low = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        HStack(spacing:8) {
            if store.system.controllerName != nil {
                Image(systemName:"gamecontroller.fill")
            }
            if let level = battery {
                HStack(spacing:4) {
                    Image(systemName:icon(level)).font(.system(size:20))
                    if m.width > 1030 {
                        Text("\(level)%").monospacedDigit().fixedSize()
                    }
                }.foregroundStyle(low ? Color.yellow : DeckInk.muted)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("电量 \(level)%")
            }
            TimelineView(.everyMinute) { tick in
                Text(tick.date,format:.dateTime.hour(.twoDigits(amPM:.omitted)).minute(.twoDigits))
                    .font(.system(size:15,weight:.medium,design:.rounded)).monospacedDigit()
            }
        }.font(.system(size:15,weight:.medium)).foregroundStyle(.white.opacity(0.85))
        .lineLimit(1).fixedSize(horizontal:true,vertical:false)
        .onAppear {
            if !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
                ownsBattery = true
            }
            sync()
        }.onDisappear {
            if ownsBattery {
                UIDevice.current.isBatteryMonitoringEnabled = false
                ownsBattery = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIDevice.batteryLevelDidChangeNotification)) { _ in sync() }
        .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in sync() }
    }
    private func sync() {
        let level = UIDevice.current.batteryLevel
        #if IDECK_PREVIEW
        if UserDefaults.standard.bool(forKey:"DeckBatteryTest") { battery=100; return }
        #endif
        battery = level < 0 || !level.isFinite ? nil : min(100, Int((level * 100).rounded()))
        low = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    private func icon(_ n: Int) -> String {
        switch n {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}
