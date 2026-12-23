import SwiftUI

struct HomeTileDef {
    let title: String
    let subtitle: String
    let accent: UInt32
    let icon: TileIcon
    let section: AppSection
}

enum HomeTiles {
    static let all: [HomeTileDef] = [
        HomeTileDef(title: "Battery", subtitle: "Health & charging", accent: 0x34D399, icon: .vector(Icons.bolt), section: .battery),
        HomeTileDef(title: "Network", subtitle: "Speed & data", accent: 0x00D4FF, icon: .vector(Icons.globe), section: .network),
        HomeTileDef(title: "Music", subtitle: "Your library", accent: 0xFF6B9D, icon: .vector(Icons.note), section: .music),
        HomeTileDef(title: "Video", subtitle: "Your videos", accent: 0x38BDF8, icon: .vector(Icons.film), section: .video),
        HomeTileDef(title: "Torrent", subtitle: "Downloads", accent: 0xFBBF24, icon: .vector(Icons.bottle), section: .torrent),
        HomeTileDef(title: "Files", subtitle: "Browse your storage", accent: 0x0A84FF, icon: .symbol("folder.fill"), section: .files),
        HomeTileDef(title: "Documents", subtitle: "Read & edit files", accent: 0x60A5FA, icon: .vector(Icons.doc), section: .documents),
        HomeTileDef(title: "Settings", subtitle: "Options & about", accent: 0x64748B, icon: .symbol("gearshape.fill"), section: .settings)
    ]
    static let defaultHidden: Set<String> = []
    static let key = "home_hidden"

    static func loadHidden() -> Set<String> {
        let d = UserDefaults.standard
        var h: Set<String>
        if let arr = d.array(forKey: key) as? [String] { h = Set(arr) } else { h = defaultHidden }
        h = h.filter { n in all.contains(where: { $0.title == n }) }
        if h.count >= all.count { h = [] }
        return h
    }

    static func saveHidden(_ h: Set<String>) {
        UserDefaults.standard.set(Array(h), forKey: key)
    }
}

/// The app icon (red eye while charging / battery low), cropped like the Android title bar.
struct PUAppIcon: View {
    let low: Bool
    var size: CGFloat = 32
    var body: some View {
        let name = low ? "icon_s2" : "icon_s1"
        Group {
            if let path = Bundle.main.path(forResource: name, ofType: "png"), let img = UIImage(contentsOfFile: path) {
                Image(uiImage: img).resizable().scaledToFill().scaleEffect(1.5)
            } else {
                Color.black
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
    }
}

struct HomeView: View {
    @Binding var selection: AppSection?
    @EnvironmentObject var battery: BatteryStore
    @EnvironmentObject var musicSettings: MusicSettings

    @AppStorage("home_pond") private var pondFlag = 0
    @State private var hidden: Set<String> = HomeTiles.loadHidden()
    @State private var menuOpen = false
    @State private var yinOn = false
    @State private var introToken = 0
    @State private var pondCreated = false
    @State private var pondActive = false
    @State private var carouselActive = true
    @State private var barOpen = false
    @State private var barWork: DispatchWorkItem? = nil
    @State private var toast: String? = nil
    @State private var unavailable: String? = nil
    @State private var showVault = false
    @State private var showDrive = false

    private var pondMode: Bool { pondFlag == 1 }
    private var lowIcon: Bool { battery.state == .charging || battery.state == .full || (battery.level >= 0 && battery.level < 6) }

    private var visibleTiles: [HomeTileDef] { HomeTiles.all.filter { !hidden.contains($0.title) } }

    /// A ring needs a few cards, so a short list is repeated to fill it.
    private var ring: [HomeTileDef] {
        let v = visibleTiles
        var r = v
        if v.isEmpty { return HomeTiles.all }
        while r.count < 6 { r += v }
        return r
    }

    private var carouselTiles: [CarouselTile] {
        ring.map { CarouselTile(title: $0.title, subtitle: $0.subtitle, accent: $0.accent, icon: $0.icon) }
    }

    private var sinsNames: Bool { musicSettings.sinsFound && musicSettings.hubSins }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                PU.bg.ignoresSafeArea()

                if pondCreated {
                    KoiPondRepresentable(specs: koiSpecs(), active: pondActive, lowIcon: lowIcon,
                                         onYinYang: { setPond(false) },
                                         onUserTouch: { resetBarTimer() })
                        .ignoresSafeArea()
                        .opacity(pondMode ? 1 : 0)
                        .allowsHitTesting(pondMode)
                        .animation(.easeInOut(duration: pondMode ? 0.38 : 0.26), value: pondMode)
                }

                HomeCarousel(tiles: carouselTiles, active: carouselActive, introToken: introToken) { i in
                    let r = ring
                    if i >= 0 && i < r.count { selection = r[i].section }
                }
                .frame(height: CarouselUIView.neededHeight(width: geo.size.width, count: ring.count))
                .opacity(pondMode ? 0 : 1)
                .allowsHitTesting(!pondMode)
                .animation(.easeInOut(duration: pondMode ? 0.26 : 0.38), value: pondMode)

                // floating buttons (hidden in the pond)
                VStack {
                    HStack {
                        Spacer()
                        Button { withAnimation(.easeOut(duration: 0.16)) { menuOpen = true } } label: {
                            VectorIconView(icon: Icons.menu, color: PU.text)
                                .frame(width: 22, height: 22)
                                .frame(width: 44, height: 44)
                                .background(PU.card, in: Circle())
                                .overlay(Circle().stroke(PU.stroke, lineWidth: 1))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("Customize home tiles")
                    }
                    .padding(.top, 8)
                    .padding(.trailing, 14)
                    Spacer()
                    HStack {
                        Spacer()
                        YinYangButton(isOn: $yinOn, size: 48) { on in setPond(on) }
                            .accessibilityLabel("Switch Home to the koi pond")
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 20)
                }
                .opacity(pondMode ? 0 : 1)
                .allowsHitTesting(!pondMode)
                .animation(.easeInOut(duration: pondMode ? 0.2 : 0.38), value: pondMode)

                // customize menu
                if menuOpen {
                    ZStack(alignment: .topTrailing) {
                        Color.black.opacity(0.6)
                            .ignoresSafeArea()
                            .onTapGesture { withAnimation(.easeOut(duration: 0.14)) { menuOpen = false } }
                        ScrollView(showsIndicators: false) { menuCard }
                            .frame(width: 270)
                            .frame(maxHeight: max(geo.size.height - 70, 100))
                            .padding(.top, 58)
                            .padding(.trailing, 14)
                    }
                    .transition(.opacity)
                }

                // pond chrome: pull arrow and the floating tab pill
                if pondMode {
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            if barOpen {
                                tabPill
                                    .transition(.scale(scale: 0.82, anchor: .top).combined(with: .opacity))
                            }
                            PullArrowView(open: barOpen) { show in showBar(show) }
                                .offset(y: barOpen ? 58 : 0)
                                .animation(.easeOut(duration: 0.3), value: barOpen)
                        }
                        Spacer()
                    }
                    .padding(.top, geo.safeAreaInsets.top > 0 ? 4 : 10)
                }

                if let t = toast {
                    VStack {
                        Spacer()
                        ToastBubble(text: t).padding(.bottom, 60)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
        }
        .toolbar(pondMode ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(pondMode)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    PUAppIcon(low: lowIcon, size: 30)
                    SplitFlapText("Probably Useless", maxTile: 15, sizeChars: 16, tapToReplay: true)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { selection = .settings } label: {
                    VectorIconView(icon: Icons.info, color: PU.text).frame(width: 22, height: 22)
                }
                .accessibilityLabel("About")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            yinOn = pondMode
            if pondMode {
                pondCreated = true; pondActive = true; carouselActive = false
            } else {
                carouselActive = true; pondActive = false
            }
            introToken += 1
        }
        .fullScreenCover(isPresented: $showVault) { VaultRoot { showVault = false } }
        .fullScreenCover(isPresented: $showDrive) { DriveRootView { showDrive = false } }
        .alert(item: Binding(get: { unavailable.map { HomeNote(text: $0) } }, set: { if $0 == nil { unavailable = nil } })) { n in
            Alert(title: Text(n.text), message: Text("iPadOS doesn't allow apps to do this, so this page isn't part of the iPad version."),
                  dismissButton: .default(Text("OK")))
        }
    }

    // MARK: pond specs (one koi per Hub page)

    private func koiSpecs() -> [KoiSpec] {
        HubPages.all.enumerated().map { i, pg in
            KoiSpec(label: pg.real, pattern: i, icon: pg.icon) {
                // the same targets as the Hub list: Torrent and Files open in their own windows, the Vault covers the screen
                if let s = pg.section { selection = s }
                else if pg.real == "Torrent" { NotificationCenter.default.post(name: .openTorrent, object: nil) }
                else if pg.real == "Drive" { showDrive = true }
                else if pg.real == "Vault" { showVault = true }
                else { unavailable = pg.real }
            }
        }
    }

    // MARK: pond / cylinder switch

    private func setPond(_ on: Bool) {
        if on == pondMode { return }
        pondFlag = on ? 1 : 0
        if menuOpen { menuOpen = false }
        if on {
            pondCreated = true
            pondActive = true
            yinOn = true
            barOpen = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if pondMode { carouselActive = false } }
        } else {
            yinOn = false
            barWork?.cancel()
            barOpen = false
            carouselActive = true
            introToken += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if !pondMode { pondActive = false } }
        }
    }

    // MARK: floating tab pill (replaces the tab bar in the pond)

    private var tabPill: some View {
        HStack(spacing: 4) {
            ForEach(AppSection.allCases) { s in
                Button {
                    selection = s
                } label: {
                    VStack(spacing: 4) {
                        if s == .hub {
                            SplitFlapText(sinsNames ? "Sins" : "Hub", maxTile: 11, sizeChars: 4, tapToReplay: false,
                                          color: s == .home ? PU.blueLight : PU.sub)
                                .allowsHitTesting(false)
                        } else {
                            Text(s.rawValue)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(s == .home ? PU.blueLight : PU.sub)
                        }
                        Capsule()
                            .fill(s == .home ? PU.blueLight : Color.clear)
                            .frame(height: 2.5)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.62), in: Capsule())
        .overlay(Capsule().stroke(PU.stroke, lineWidth: 1))
        .padding(.top, 2)
    }

    private func showBar(_ show: Bool) {
        withAnimation(show ? .spring(response: 0.34, dampingFraction: 0.62) : .easeIn(duration: 0.23)) { barOpen = show }
        resetBarTimer()
    }

    private func resetBarTimer() {
        barWork?.cancel()
        guard barOpen else { return }
        let w = DispatchWorkItem { withAnimation(.easeIn(duration: 0.23)) { barOpen = false } }
        barWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: w)
    }

    // MARK: customize menu

    private var menuCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Customize Home")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(PU.text)
            Text("Choose which tiles appear on the rotating cylinder.")
                .font(.system(size: 12))
                .foregroundStyle(PU.sub)
                .padding(.top, 4)
                .padding(.bottom, 10)
            ForEach(HomeTiles.all, id: \.title) { t in
                HStack(spacing: 12) {
                    Circle().fill(Color(hex: t.accent)).frame(width: 10, height: 10)
                    Text(t.title)
                        .font(.system(size: 15))
                        .foregroundStyle(PU.text)
                    Spacer(minLength: 0)
                    Toggle("", isOn: Binding(
                        get: { !hidden.contains(t.title) },
                        set: { on in setVisible(t.title, on) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Show \(t.title) tile")
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PU.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PU.stroke, lineWidth: 1))
    }

    private func setVisible(_ title: String, _ on: Bool) {
        if !on && HomeTiles.all.count - hidden.count <= 1 {
            showToast("Keep at least one tile")
            return
        }
        if on { hidden.remove(title) } else { hidden.insert(title) }
        HomeTiles.saveHidden(hidden)
        introToken += 1
    }

    private func showToast(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation { if toast == s { toast = nil } }
        }
    }
}

private struct HomeNote: Identifiable {
    let text: String
    var id: String { text }
}
