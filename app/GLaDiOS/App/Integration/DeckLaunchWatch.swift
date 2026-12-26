import SwiftUI

/// This reads the local launcher's summary, never a game save or Steam profile.
/// Show a warning instead of changing pool sizes or restarting on the user's behalf.
struct DeckLaunchWatch: View {
    let steamID: Int
    var compact = false
    var expanded = false
    @State private var check = DeckLaunchProfile()
    var body: some View {
        if DeckLaunchProfile.supported(steamID) {
            VStack(alignment:.leading,spacing:5) {
                if let label=check.message, !compact || check.caution {
                    Label(label,systemImage: check.tested ? "checkmark.shield" : "exclamationmark.triangle")
                        .foregroundStyle(check.tested ? DeckInk.green : Color.orange)
                        .font(.footnote.weight(.medium))
                    if expanded {
                        Text(verbatim: check.detail).font(.caption.monospacedDigit()).foregroundStyle(DeckInk.muted)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            }.task(id:steamID) {
                check = DeckLaunchProfile()
                #if !BCD_PREVIEW
                guard let file = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)
                    .first?.appendingPathComponent("BCDLauncher.state") else { return }
                for _ in 0..<10 {
                    if let data = try? Data(contentsOf:file), data.count < 8192 {
                        let state = DeckLaunchProfile(String(decoding:data,as:UTF8.self),steamID:steamID)
                        if state != check { check = state }
                        if state.image == .clear || state.image == .busy { return }
                    }
                    do { try await Task.sleep(for:.milliseconds(300)) } catch { return }
                }
                #endif
            }
        }
    }
}
