// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// The wizard and the JIT sheet are separate view trees. Keep their
/// identity independent of the selected theme and of the current JIT method.
struct DeckSetupHeading: View {
    let title: String
    var compact = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let vertical = type.isAccessibilitySize && !compact
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                              : AnyLayout(HStackLayout(alignment: .center, spacing: compact ? 11 : 14))
        let size: CGFloat = compact ? 42 : 60
        layout {
            DeckMark().frame(width: size, height: size)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "GLaDiOS")
                    .font(.system(size: compact ? 13 : 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(BCDStyle.textSoft)
                Text(title).bcdFont(.title, compact ? 26 : 30)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
