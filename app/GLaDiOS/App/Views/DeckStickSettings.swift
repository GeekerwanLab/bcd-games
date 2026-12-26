// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Select once at the start of a game. Never read defaults on a touch or
/// persist a temporary swipe zone back into a shared button layout.
@MainActor final class DeckStickPreferences: ObservableObject {
    static let shared = DeckStickPreferences()
    @Published private(set) var value = DeckStickTuning()
    private var key = ""
    private let defaults: UserDefaults
    private(set) var pointer = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if IDECK_MAC_LAB
        select("lab", pointer: true)
        #elseif IDECK_PREVIEW
        select("preview")
        #endif
    }

    func select(_ game: String, pointer: Bool = false) {
        self.pointer = pointer
        key = "GLaDiOS.rightStick.v1." + game
        value = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(DeckStickTuning.self, from: $0) }?.sanitized ?? DeckStickTuning()
    }

    func update(_ next: DeckStickTuning) {
        let next = next.sanitized
        guard value != next else { return }
        value = next
        guard !key.isEmpty else { return }
        if next == DeckStickTuning() { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: key) }
    }
}

extension DeckStickTuning.Mode {
    var title: String { self == .stick ? "推杆" : "滑屏" }
}

#if !IDECK_MAC_LAB
struct DeckStickDisclosure: View {
    let prefix: String?
    let diameter: CGFloat
    @ObservedObject private var preferences = DeckStickPreferences.shared
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack {
                    Label("右摇杆", systemImage: "r.joystick").font(.headline)
                    Spacer(minLength: 8)
                    Text("\(preferences.value.mode.title) · \(preferences.value.sensitivity)%")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.active)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(DeckPress())
            .accessibilityIdentifier("session.stick.settings")
            .bcdTouchFocus(prefix, "stick") { expanded.toggle() }
            if expanded { DeckStickSettings(prefix: prefix, diameter: diameter) }
        }
    }
}
#endif

struct DeckStickSettings: View {
    var prefix: String?
    let diameter: CGFloat
    @ObservedObject private var preferences = DeckStickPreferences.shared
    private var tuning: DeckStickTuning { preferences.value }

    private func set<T>(_ path: WritableKeyPath<DeckStickTuning, T>, _ value: T) {
        var next = tuning
        next[keyPath: path] = value
        preferences.update(next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 4) {
                mode(.stick)
                mode(.swipe)
            }
            .padding(4)
            .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
            Text(tuning.mode == .stick
                 ? "轻推微调，推到底快速转向。松开回中。"
                 : "在右摇杆一侧的空白处滑动转向，停手即停。自定义触控区优先。")
                .font(.subheadline).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
            DeckStickPreview(tuning: tuning, compensate: !preferences.pointer, diameter: diameter)
            slider("灵敏度", "sensitivity", \.sensitivity, 50...180, step: 5)
            slider("纵向灵敏度", "vertical", \.vertical, 50...150, step: 5)
            slider("低速精度", "precision", \.precision, 0...100, step: 5)
            slider("中心死区", "deadZone", \.deadZone, 0...15)
            if !preferences.pointer {
                slider("起步补偿", "compensation", \.compensation, 0...30)
            }
            Text(preferences.pointer
                 ? "轻推容易过头时提高低速精度。静止时有漂移可增大死区。"
                 : "瞄准容易过头时提高低速精度。轻推没反应可增加起步补偿，静止时漂移可增大死区。")
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
            Toggle("反转上下方向", isOn: Binding(get: { tuning.invertY }, set: { set(\.invertY, $0) }))
                .tint(DeckInk.blue)
                .frame(minHeight: 44)
                .deckStickFocus(prefix, "invert") { set(\.invertY, !tuning.invertY) }
            Divider().overlay(.white.opacity(0.15))
            HStack {
                Text("自动保存到当前游戏").font(.footnote).foregroundStyle(DeckInk.muted)
                Spacer()
                Button("恢复默认") { preferences.update(DeckStickTuning()) }
                    .font(.subheadline.bold()).foregroundStyle(DeckInk.active)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("session.stick.reset")
                    .deckStickFocus(prefix, "reset") { preferences.update(DeckStickTuning()) }
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(DeckInk.inset.opacity(0.72), in: RoundedRectangle(cornerRadius: 16))
        .transaction { $0.animation = nil }
    }

    private func mode(_ choice: DeckStickTuning.Mode) -> some View {
        Button { set(\.mode, choice) } label: {
            Label(choice.title, systemImage: choice == .stick ? "r.joystick" : "hand.draw")
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(tuning.mode == choice ? DeckInk.blue : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session.stick." + choice.rawValue)
        .accessibilityAddTraits(tuning.mode == choice ? .isSelected : [])
        .deckStickFocus(prefix, choice.rawValue) { set(\.mode, choice) }
    }

    private func slider(_ title: String, _ id: String, _ field: WritableKeyPath<DeckStickTuning, Int>,
                        _ range: ClosedRange<Int>, step: Int = 1) -> some View {
        let value = tuning[keyPath: field]
        let content = VStack(spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value)%").monospacedDigit().foregroundStyle(DeckInk.active)
            }
            .font(.subheadline.weight(.medium))
            Slider(value: Binding(get: { Double(tuning[keyPath: field]) }, set: { set(field, Int($0.rounded())) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
                .tint(DeckInk.active).frame(minHeight: 40)
                .accessibilityLabel(title).accessibilityValue("\(value)%")
                .accessibilityIdentifier("session.stick." + id)
        }
        #if IDECK_MAC_LAB
        return content
        #else
        return content.bcdTouchStepper(prefix, "stick." + id, value: Double(value)) { direction in
            set(field, min(range.upperBound, max(range.lowerBound, value + direction * step)))
        }
        #endif
    }
}

private extension View {
    @ViewBuilder func deckStickFocus(_ prefix: String?, _ item: String, _ action: @escaping () -> Void) -> some View {
        #if IDECK_MAC_LAB
        self
        #else
        self.bcdTouchFocus(prefix, "stick." + item, radius: 10, action: action)
        #endif
    }
}

private struct DeckStickPreview: View {
    let tuning: DeckStickTuning
    let compensate: Bool
    let diameter: CGFloat
    @State private var control = UUID()
    @State private var vector = CGSize.zero
    @State private var held = false

    var body: some View {
        let amount = min(1, hypot(vector.width, vector.height))
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 1)
                Circle().fill(.white.opacity(0.08)).frame(width: 48)
                Capsule().fill(.white.opacity(0.22)).frame(width: 96, height: 1)
                Capsule().fill(.white.opacity(0.22)).frame(width: 1, height: 96)
                Circle().fill(held ? DeckInk.active : .white)
                    .frame(width: 20, height: 20)
                    .offset(x: vector.width * 38, y: vector.height * 38)
            }
            .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 6) {
                Text("在这里试手").font(.subheadline.bold())
                Text("输出 \(Int((amount * 100).rounded()))%")
                    .font(.headline.monospacedDigit()).foregroundStyle(DeckInk.active)
                Text("不会控制游戏").font(.caption).foregroundStyle(DeckInk.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            DeckPadSurface(control: control, action: "RS", diameter: diameter, tuning: tuning, compensate: compensate,
                           changed: { vector = $0; held = $1 }, send: { _, _ in })
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session.stick.trial")
    }
}
