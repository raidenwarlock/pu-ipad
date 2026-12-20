import SwiftUI

/// Videos → Settings (the gear in the header): everything that is a setting of the Videos page, in one place.
enum VideoSettings {
    private static func flag(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }
    /// ad blocker on the video websites (watch page)
    static var webAds: Bool { flag("video_web_ads") }
    /// show the video websites the way a desktop browser would
    static var wideLayout: Bool { flag("video_web_desktop") }
}

struct VideoSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("video_web_ads") private var webAds = true
    @AppStorage("video_net_adfilter") private var netAds = true
    @AppStorage("video_net_secure") private var secure = true
    @AppStorage("video_net_local") private var allowLocal = true
    @AppStorage("video_web_desktop") private var wide = true
    @AppStorage(IntroOnline.prefKey) private var introOnline = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(VP.mono(24, .heavy)).tracking(2).foregroundStyle(VP.ink)
                Spacer()
                Button { dismiss() } label: {
                    Text("Done").font(VP.mono(14, .bold)).foregroundStyle(VP.ink)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                        .sketchBorder(51, 18)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    card("Ad blocker", seed: 52) {
                        row($webAds, "Block ads on websites",
                            "On your video websites: stops ad servers, hides ad slots and skips the ads before and inside a video.")
                        row($netAds, "Hide ads in streams",
                            "Hides channels named like ads and links on ad-network servers. It can't remove ads inside a stream.")
                    }
                    card("Protection", seed: 53) {
                        row($secure, "Secure streaming",
                            "Only https links, no logins inside links, nothing pointing at this iPad. Playlists load without cookies or cache.")
                        if secure {
                            row($allowLocal, "Allow my home network", "Lets a NAS or media server on your Wi-Fi use plain http.")
                        }
                    }
                    card("Websites", seed: 54) {
                        row($wide, "Wide page layout",
                            "Shows a website the way a desktop browser does: suggestions at the side and the site's own buttons. Turn it off for the phone layout.")
                    }
                    card("Playback", seed: 55) {
                        row($introOnline, "Look up skip-intro times online",
                            "Finds when a show's intro starts when the video has no chapters.")
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
        }
        .background(VP.paper.ignoresSafeArea())
        .tint(VP.ink)
    }

    private func card<C: View>(_ title: String, seed: Int, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(VP.mono(15, .bold)).foregroundStyle(VP.ink)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sketchBorder(seed, 14)
    }

    private func row(_ on: Binding<Bool>, _ title: String, _ note: String) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(VP.mono(14)).foregroundStyle(VP.ink)
                Text(note).font(VP.mono(11)).foregroundStyle(VP.pageSub)
            }
        }
    }
}
