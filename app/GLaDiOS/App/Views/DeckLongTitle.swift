// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Only the selected game measures overflow. There are no clocks or display
/// links in the rest of a large library. Text stays available to VoiceOver.
struct DeckLongTitle:View {
    let text:String
    let active:Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @State private var hover=false

    var body:some View {
        let selected = active || hover
        let moving = selected && !reduce && !type.isAccessibilitySize && phase == .active
        Text(verbatim:text)
            .lineLimit(type.isAccessibilitySize ? nil : selected && reduce ? 2 : 1)
            .fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
            .opacity(moving ? 0 : 1)
            .overlay(alignment:.leading) {
                if moving {
                    GeometryReader { viewport in
                        Slide(text:text,width:viewport.size.width)
                            .frame(height:viewport.size.height)
                    }.clipped().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel(Text(verbatim:text))
            .onHover { hover=$0 }
    }

    private struct Slide: View {
        let text:String
        let width:CGFloat
        @State private var measured:CGFloat=0
        @State private var moving=false
        var body:some View {
            let distance=max(0,measured-width)
            Text(verbatim:text)
                .fixedSize(horizontal:true,vertical:true)
                .onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ measured=$0 }
                .offset(x:moving ? -distance : 0)
                .task(id:distance) {
                    var t=Transaction()
                    t.disablesAnimations=true
                    withTransaction(t) { moving=false }
                    guard distance > 1,width>0 else { return }
                    try? await Task.sleep(for:.milliseconds(650))
                    guard !Task.isCancelled else { return }
                    withAnimation(.linear(duration:min(16,max(1.1,Double(distance)/36))).delay(0.85)
                        .repeatForever(autoreverses:true)) { moving=true }
                }
        }
    }
}
