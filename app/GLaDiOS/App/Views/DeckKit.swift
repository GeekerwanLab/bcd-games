// Modified 2026-12-28 for GLaDiOS. Build localized history labels from the store's calendar numbers.
import SwiftUI

/// The grid and title band follow the actual window. Stage Manager and split
/// view can change that window without changing device class or orientation.
struct DeckMetrics: Equatable {
    let width: CGFloat
    let height: CGFloat
    let accessibility: Bool
    var inset: CGFloat = 0
    var safeTop: CGFloat = 0
    var headerHeight: CGFloat { bar + safeTop }
    // Keep tabs below the library on narrow phones even when the search
    // keyboard shortens the window. They would overlap the header actions.
    var upright: Bool {
        width < 500 || (height > 500 && (width - 2 * inset < 600 || (accessibility && width < 810)))
    }
    var compact: Bool { height < 500 && !upright }
    var stackActions: Bool { accessibility && width-2*margin < 540 }
    var narrow: Bool { width - 2 * inset < 850 }
    var margin: CGFloat { inset + (upright ? 19 : compact ? (inset > 0 ? 8 : 22) : min(66, max(30, width * 0.042))) }
    var gap: CGFloat { upright ? 12 : compact ? 11 : 16 }
    var bar: CGFloat { compact ? 46 : upright ? 53 : 72 }
    var columns: Int {
        let proposed = Int((width - margin * 2 + gap) / (accessibility ? 188 : compact ? 121 : upright ? 132 : 153))
        return max(upright ? 2 : 3, min(9, proposed))
    }
    var tile: CGFloat { floor((width - margin * 2 + gap) / CGFloat(columns) - gap) }
}
private struct DeckMetricsKey: EnvironmentKey {
    static let defaultValue = DeckMetrics(width: 900, height: 650, accessibility: false)
}
extension EnvironmentValues {
    var deck: DeckMetrics {
        get { self[DeckMetricsKey.self] }
        set { self[DeckMetricsKey.self] = newValue }
    }
}

enum DeckInk {
    static let base = Color(red: 0.058, green: 0.078, blue: 0.112)
    static let top = Color(red: 0.089, green: 0.125, blue: 0.171)
    static let inset = Color(red: 0.115, green: 0.154, blue: 0.212)
    static let active = Color(red: 0.30, green: 0.75, blue: 1)
    static let blue = Color(red: 0.055, green: 0.469, blue: 0.826)
    static let green = Color(red: 0.62, green: 0.90, blue: 0.43)
    static let muted = Color(red: 0.671, green: 0.737, blue: 0.808)
    static let dim = Color(red: 0.525, green: 0.596, blue: 0.688)
    static let line = Color.white.opacity(0.094)
    static let spring = Animation.spring(response: 0.33, dampingFraction: 0.87)
    static let quick = Animation.spring(response: 0.24, dampingFraction: 0.88)
    static let backdrop = LinearGradient(colors: [top, base], startPoint: .top, endPoint: .bottom)
    static func time(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(max(0,minutes)) 分钟" }
        let tenth = (minutes % 60) / 6
        return "\(minutes/60)" + (tenth == 0 ? "" : ".\(tenth)") + " 小时"
    }
}

/// These labels use the interface locale. Truncate first, since civil() rounds
/// to the nearest millisecond for log stamps and could otherwise cross midnight.
struct DeckHistoryDates {
    let locale: Locale
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private var chinese: Bool { locale.language.languageCode == "zh" }
    func deckText(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    private func valid(_ date: Date) -> Bool {
        let stamp = date.timeIntervalSince1970
        return stamp.isFinite && abs(stamp) < 1e13
    }

    func since(_ date: Date, now: Date = Date()) -> String {
        guard valid(date), valid(now) else { return "—" }
        let elapsed = max(0, now.timeIntervalSince(date))
        guard elapsed < 86400 * 30 else { return record(date, includeTime: false) }
        let secs = Int(elapsed)
        if secs < 60 { return deckText("刚刚", "Just now") }
        if secs < 3600 { return deckText("\(secs / 60) 分钟前", "\(secs / 60) min ago") }
        if secs < 86400 { return deckText("\(secs / 3600) 小时前", "\(secs / 3600) hr ago") }
        return deckText("\(secs / 86400) 天前", "\(secs / 86400) d ago")
    }

    func record(_ date: Date, includeTime: Bool = true) -> String {
        guard valid(date) else { return "—" }
        let instant = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        let c = BCDFormat.civil(instant)
        let suffix = includeTime ? (chinese ? " " : " at ") + clock(c) : ""
        if chinese { return BCDFormat.fullDate(instant) + suffix }
        let month = Self.months[c.month - 1]
        if locale.language.parent?.region != nil || locale.region?.identifier == "001" {
            return "\(c.day) \(month) \(c.year)" + suffix
        }
        return "\(month) \(c.day), \(c.year)" + suffix
    }

    func finished(_ date: Date, in zone: TimeZone) -> String {
        guard valid(date) else { return "—" }
        let instant = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        let local = instant.addingTimeInterval(Double(zone.secondsFromGMT(for: instant)))
        guard valid(local) else { return "—" }
        return clock(BCDFormat.civil(local, utc: true), completion: true)
    }

    private func clock(_ c: BCDFormat.Civil, completion: Bool = false) -> String {
        let region = locale.region?.identifier
        let separator = !chinese && region == "ID" ? "." : ":"
        let tail = separator + (c.minute < 10 ? "0" : "") + String(c.minute)
        let cycle = locale.hourCycle
        guard cycle == .oneToTwelve || cycle == .zeroToEleven else {
            let h = c.hour == 0 && cycle == .oneToTwentyFour ? 24 : c.hour
            let pad = chinese ? locale.language.script == "Hant" || region == "MO" || region == "SG" ||
                (region == "MY" && Locale.Components(identifier: locale.identifier).languageComponents.script != nil)
                : Locale(identifier: locale.language.maximalIdentifier).hourCycle == .oneToTwelve
            return ((pad || completion) && h < 10 ? "0" : "") + String(h) + tail
        }
        let h = cycle == .oneToTwelve && c.hour % 12 == 0 ? 12 : c.hour % 12
        let time = String(h) + tail
        let period = c.hour < 12 ? "AM" : "PM"
        let english = time + "\u{202F}" + (region == "GB" || region == "AU" ? period.lowercased() : period)
        if region == "HK" { return deckText((c.hour < 12 ? "上午" : "下午") + time, english) }
        switch c.hour {
        case 0..<5: return deckText("凌晨" + time, english)
        case 5..<8: return deckText((locale.language.script == "Hant" && region != "MO" ? "清晨" : "早上") + time, english)
        case 8..<12: return deckText("上午" + time, english)
        case 12: return deckText("中午" + time, english)
        case 13..<19: return deckText("下午" + time, english)
        default: return deckText("晚上" + time, english)
        }
    }
}

/// The same optical bounds on every navigation surface.
struct DeckMark: View {
    var decorative = true
    var body: some View {
        Image("GLaDiOSMark").renderingMode(.original).resizable()
            .interpolation(.high).scaledToFit()
            .accessibilityLabel(Text(verbatim: "GLaDiOS"))
            .accessibilityHidden(decorative)
    }
}

struct DeckPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration c: Configuration) -> some View {
        c.label.opacity(c.isPressed ? 0.79 : 1)
            .scaleEffect(reduce || !c.isPressed ? 1 : 0.961)
            .animation(reduce ? nil : DeckInk.quick, value: c.isPressed)
    }
}

struct DeckIcon: View {
    let symbol: String
    let label: String
    var selected = false
    var size: CGFloat = 44
    var outlined = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.445,weight:.medium))
                .foregroundStyle(selected ? DeckInk.active : .white)
                .frame(width:max(44,size),height:max(44,size))
                .background(Circle().fill(.white.opacity(selected ? 0.155 : outlined ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityLabel(Text(verbatim: label))
        .help(Text(verbatim:label))
        .hoverEffect(.highlight)
    }
}
struct DeckAction: View {
    enum Tone { case play, primary, subdued, danger }
    let name: String
    let symbol: String
    var tone: Tone = .primary
    var small = false
    var fill = false
    var floating = false
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        Button(action: action) {
            HStack(spacing:9) {
                Image(systemName:symbol).font(.system(size: small ? 14 : 17,weight:.semibold)).accessibilityHidden(true)
                Text(verbatim:name).font(small ? .subheadline.bold() : .headline)
                    .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.77)
                    .fixedSize(horizontal:false,vertical:true)
            }
            .padding(.vertical,type.isAccessibilitySize ? 6 : 0)
            .padding(.horizontal, small ? 15 : 22)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: small ? 44 : 48)
            .foregroundStyle(tone == .play ? Color(red:0.075,green:0.15,blue:0.043) : .white)
            .modifier(DeckActionSurface(floating:floating, tone:tone))
            .contentShape(Capsule())
        }.buttonStyle(DeckPress()).opacity(enabled ? 1 : 0.48)
    }
}

private struct DeckActionSurface: ViewModifier {
    let floating: Bool
    let tone: DeckAction.Tone
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(iOS 26.0,*), floating, !solid, contrast == .standard {
            switch tone {
            case .play: content.glassEffect(.regular.tint(DeckInk.green).interactive(),in:.capsule)
            case .primary: content.glassEffect(.regular.tint(DeckInk.blue).interactive(),in:.capsule)
            default: content.glassEffect(.regular.interactive(),in:.capsule)
            }
        } else {
            content.background {
                let shape = Capsule()
                switch tone {
                case .play: shape.fill(LinearGradient(colors:[Color(red:0.72,green:0.961,blue:0.48),DeckInk.green],startPoint:.leading,endPoint:.trailing))
                case .primary: shape.fill(LinearGradient(colors:[Color(red:0.072,green:0.573,blue:0.923),DeckInk.blue],startPoint:.leading,endPoint:.trailing))
                case .subdued: shape.fill(solid || contrast == .increased ? DeckInk.inset : .white.opacity(0.118))
                case .danger: shape.fill(.red.opacity(0.37))
                }
            }
        }
    }
}

struct DeckHeading: View {
    let text: String
    var count: Int?
    @Environment(\.deck) private var layout
    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: text).font(layout.compact ? .headline : .title3.weight(.bold))
                .foregroundStyle(.white).lineLimit(1).accessibilityAddTraits(.isHeader)
            if let count { Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.muted) }
            Spacer(minLength:4)
        }
    }
}

struct DeckBlank: View {
    let title: String
    let note: String
    let symbol: String
    var body: some View {
        VStack(spacing:10) {
            Image(systemName:symbol).font(.system(size:38,weight:.light)).foregroundStyle(DeckInk.active).accessibilityHidden(true)
                .padding(.bottom,6)
            Text(verbatim:title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim:note).font(.callout).foregroundStyle(DeckInk.muted)
                .multilineTextAlignment(.center).frame(maxWidth:430)
        }.padding(.horizontal,20).frame(maxWidth:.infinity)
    }
}

#if !IDECK_MAC_LAB
extension BCDGame {
    var deckState: String {
        switch state {
        case .ready: isWindowsDesktop ? "桌面" : "已安装"
        case .queued: "等待下载"
        case .notInstalled: "未安装"
        case .downloading(let n): "下载中 \(Int(min(1,max(0,n))*100))%"
        case .installing: "正在安装"
        case .updateAvailable: "有更新"
        case .broken: "需修复"
        }
    }
    var deckStatusSymbol: String {
        switch state {
        case .ready: "checkmark.circle.fill"
        case .queued: "clock"
        case .notInstalled: "arrow.down.to.line"
        case .downloading, .installing: "arrow.down.circle.fill"
        case .updateAvailable: "arrow.triangle.2.circlepath"
        case .broken: "exclamationmark.triangle.fill"
        }
    }
    var deckStatusColor: Color {
        switch state {
        case .ready: DeckInk.green
        case .broken: .orange
        case .notInstalled: DeckInk.muted
        default: DeckInk.active
        }
    }
}

#endif

/// Glass belongs to the controls above the content. A card or a scrolling
/// thumbnail never owns a blur. Respect both higher contrast and Reduce Transparency.
private struct DeckControlGroup: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(iOS 26.0,*), !solid, contrast == .standard {
            content.glassEffect(.regular,in:.capsule)
        } else {
            content.background(DeckInk.inset,in:Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(contrast == .increased ? 0.5 : 0.14)))
        }
    }
}
extension View {
    func deckControlGroup() -> some View { modifier(DeckControlGroup()) }
}
