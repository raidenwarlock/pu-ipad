import SwiftUI

struct HubPage {
    let sin: String
    let real: String
    let icon: VectorIcon
    /// nil: this page does not exist on iPadOS.
    let section: AppSection?
}

enum HubPages {
    static let all: [HubPage] = [
        HubPage(sin: "Wrath", real: "Vault", icon: Icons.pentacle, section: nil),
        HubPage(sin: "Gluttony", real: "Drive", icon: Icons.scroll, section: nil),
        HubPage(sin: "Lust", real: "Video Player", icon: Icons.owl, section: .video),
        HubPage(sin: "Envy", real: "Music", icon: Icons.masks, section: .music),
        HubPage(sin: "Greed", real: "Torrent", icon: Icons.stone, section: nil),
        HubPage(sin: "Sloth", real: "Documents", icon: Icons.eye, section: .documents)
    ]

    static var longest: Int { all.map { max($0.sin.count, $0.real.count) }.max() ?? 8 }
}

/// Hub: each page is a split-flap sign showing its name. The yin-yang switch (shown once the sins tile
/// has been found in Music) flips every sign between the real name and its sin.
struct HubView: View {
    @Binding var selection: AppSection?
    @EnvironmentObject var musicSettings: MusicSettings
    @State private var unavailable: String? = nil
    @State private var replay = 0
    @State private var showVault = false
    @State private var showDrive = false

    private var sins: Bool { musicSettings.sinsFound && musicSettings.hubSins }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            PU.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(0..<HubPages.all.count, id: \.self) { i in
                            row(i)
                        }
                    }
                    .padding(.vertical, 4)
                    .background(PU.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PU.stroke, lineWidth: 1))
                    .staggerIn(0, trigger: replay)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 80)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            if musicSettings.sinsFound {
                YinYangButton(isOn: Binding(get: { musicSettings.hubSins }, set: { musicSettings.hubSins = $0 }), size: 48)
                    .padding(.trailing, 20)
                    .padding(.bottom, 20)
            }
        }
        .navigationTitle("Hub")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { replay += 1 }
        .fullScreenCover(isPresented: $showVault) { VaultRoot { showVault = false } }
        .fullScreenCover(isPresented: $showDrive) { DriveRootView { showDrive = false } }
        .alert(item: Binding(get: { unavailable.map { HubNote(text: $0) } }, set: { if $0 == nil { unavailable = nil } })) { n in
            Alert(title: Text(n.text), message: Text("iPadOS doesn't allow apps to do this, so this page isn't part of the iPad version."),
                  dismissButton: .default(Text("OK")))
        }
    }

    private func row(_ i: Int) -> some View {
        let pg = HubPages.all[i]
        return VStack(spacing: 0) {
            Button {
                if let s = pg.section { selection = s }
                else if pg.real == "Torrent" { NotificationCenter.default.post(name: .openTorrent, object: nil) }
                else if pg.real == "Drive" { showDrive = true }
                else if pg.real == "Vault" { showVault = true }
                else { unavailable = pg.real }
            } label: {
                HStack(spacing: 14) {
                    VectorIconView(icon: pg.icon, color: PU.blueLight)
                        .frame(width: 24, height: 24)
                    SplitFlapText(sins ? pg.sin : pg.real, maxTile: 14, sizeChars: HubPages.longest,
                                  tapToReplay: false, color: PU.text, replay: replay)
                        .allowsHitTesting(false)
                    Spacer(minLength: 0)
                    Text("\u{203A}")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(PU.blueLight)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            if i < HubPages.all.count - 1 {
                Rectangle().fill(PU.stroke).frame(height: 1)
                    .padding(.horizontal, 16)
            }
        }
    }
}

private struct HubNote: Identifiable {
    let text: String
    var id: String { text }
}
