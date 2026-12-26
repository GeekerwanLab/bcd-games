// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// A library capsule with no image yet. No animation, game-specific palettes,
/// extra network lookups or per-tile timers while a library is on screen.
struct DeckSleeve: View {
    let title: String
    var portrait = true
    var desktop = false

    var body: some View {
        GeometryReader { area in
            let short = max(0, min(area.size.width, area.size.height))
            let side = min(short * 0.40, 64)
            ZStack {
                LinearGradient(stops:[
                    .init(color:Color(red:0.225,green:0.291,blue:0.361),location:0),
                    .init(color:Color(red:0.156,green:0.213,blue:0.268),location:0.58),
                    .init(color:Color(red:0.104,green:0.143,blue:0.193),location:1)
                ],startPoint:.topLeading,endPoint:.bottomTrailing)
                if desktop {
                    VStack(spacing:short*0.10) {
                        Path { p in
                            let edge = side * 0.475
                            for col in 0...1 {
                                for row in 0...1 {
                                    p.addRect(CGRect(x:CGFloat(col)*(side-edge),y:CGFloat(row)*(side-edge),width:edge,height:edge))
                                }
                            }
                        }.fill(DeckInk.active).frame(width:side,height:side)
                        if short > 75 { label(short) }
                    }
                } else if !title.isEmpty {
                    label(short)
                }
            }
            .frame(width:area.size.width,height:area.size.height)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func label(_ unit: CGFloat) -> some View {
        Text(verbatim:title)
            .font(.system(size:min(portrait ? 24 : 22,max(10,unit*(portrait ? 0.131 : 0.24))),weight:.semibold))
            .foregroundStyle(Color(red:0.872,green:0.901,blue:0.935))
            .lineLimit(portrait ? 4 : 2).minimumScaleFactor(0.62).allowsTightening(true)
            .multilineTextAlignment(.center)
            .padding(.horizontal,unit * 0.098)
    }
}

/// Build once from an already decoded image. The frame keeps only this tiny
/// diffuse thumbnail in addition to the readable landscape capsule.
enum DeckLetterbox {
    static func make(_ image: UIImage) -> UIImage? {
        guard let data=image.cgImage,
              let ctx=CGContext(data:nil,width:7,height:5,bitsPerComponent:8,bytesPerRow:32,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
              else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(data,in:CGRect(x:0,y:0,width:7,height:5))
        return ctx.makeImage().map { UIImage(cgImage:$0) }
    }
}
