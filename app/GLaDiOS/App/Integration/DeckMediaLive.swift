// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
#if !IDECK_PREVIEW
import QuartzCore

/// The report HUD and the in-game menu use the same render callback result.
/// Only the menu reads the game's layer to check for a live HDR presentation.
struct DeckMediaLive: View {
    static var audio: String? {
        let status = ideck_audio_status()
        let source = "\(status.inputChannels) 声道"
        switch status.output {
        case DeckAudioSpatial: return "\(source) → 空间音频"
        case DeckAudioDiscrete: return "\(source) → 5.1 环绕声"
        case DeckAudioDownmix: return "\(source) → 立体声混音"
        case DeckAudioStereo: return status.inputChannels == 1 ? "单声道 → 立体声" : "立体声"
        default: return nil
        }
    }

    private var hdr: Bool {
        guard let layer = madeira_display_layer(), layer.wantsExtendedDynamicRangeContent,
              layer.edrMetadata != nil, let name = layer.colorspace?.name else { return false }
        return name == CGColorSpace.itur_2100_PQ
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            DeckMediaStatus(hdr: hdr, audio: Self.audio)
        }
    }
}
#endif

struct DeckMediaStatus: View {
    let hdr: Bool
    let audio: String?

    @ViewBuilder private var labels: some View {
        if hdr {
            Label("HDR10 · BT.2020/PQ", systemImage: "display")
                .foregroundStyle(DeckInk.active)
        }
        if let audio {
            Label { Text(verbatim: audio) } icon: { Image(systemName: "waveform") }
                .foregroundStyle(DeckInk.muted)
        }
    }

    var body: some View {
        if hdr || audio != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { labels }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { labels }
            }
            .font(.subheadline.weight(.medium))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: "当前输出"))
            .accessibilityValue(Text(verbatim: [hdr ? "HDR10" : nil, audio].compactMap { $0 }.joined(separator: "，")))
        }
    }
}
