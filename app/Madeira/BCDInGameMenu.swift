// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Portions copyright 2026 creeper4004: colour profiles and Settings > Appearance, from thebcd69/bcd-games pull request #27; GPL-3.0-only, modified for BCD in November 2026. See THIRD-PARTY-NOTICES.md.

import SwiftUI
import UIKit

// Session UI lives in GLaDiOS/App/Views/DeckSessionMenu.swift.

// MARK: - Small controls

/// An on/off switch in the logo's light.
struct BCDSwitch: View {
    let on: Bool
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? AnyShapeStyle(BCDStyle.glow) : AnyShapeStyle(BCDStyle.surfaceRaised))
                .overlay(Capsule().strokeBorder(BCDStyle.stroke, lineWidth: on ? 0 : 1))
            Circle().fill(Color.white).frame(width: 22, height: 22).padding(3)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: 50, height: 28)
        .animation(.easeOut(duration: 0.16), value: on)
        .accessibilityHidden(true)
    }
}

/// A value along a bar: drag or tap to set it; it snaps to `step`.
struct BCDValueBar: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let set: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let fraction = min(1, max(0, (value - range.lowerBound) / span))
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(BCDStyle.surfaceRaised).frame(height: 6)
                Capsule().fill(BCDStyle.glow).frame(width: max(6, width * fraction), height: 6)
                Circle().fill(Color.white).frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: max(0, min(width - 22, width * fraction - 11)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let share = min(1, max(0, drag.location.x / max(1, width)))
                var next = range.lowerBound + share * span
                if step > 0 { next = (next / step).rounded() * step }
                next = min(range.upperBound, max(range.lowerBound, next))
                if abs(next - value) > step / 4 { set(next) }
            })
        }
    }
}

/// Chips in rows, wrapping to the next row when one is full.
struct BCDChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
