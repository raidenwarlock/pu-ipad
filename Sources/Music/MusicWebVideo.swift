import SwiftUI
import AVFoundation
import UIKit

/// Draws the picture of the song the app is playing (the same AVPlayer that plays the sound). When the app goes to the background the
/// picture is detached so the sound carries on with the screen off, and it is attached again when you come back.
struct OnlineVideoSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> VideoHost { VideoHost(player) }
    func updateUIView(_ v: VideoHost, context: Context) {}

    final class VideoHost: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var pl: AVPlayerLayer { layer as! AVPlayerLayer }
        private let player: AVPlayer
        private var tokens: [NSObjectProtocol] = []

        init(_ p: AVPlayer) {
            player = p
            super.init(frame: .zero)
            backgroundColor = .black
            pl.videoGravity = .resizeAspect
            pl.player = p
            let nc = NotificationCenter.default
            tokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.pl.player = nil
            })
            tokens.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.pl.player = self.player
            })
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
    }
}

/// The page's own browser shown in the panel (songs the page plays itself).
struct WebVideoSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        v.clipsToBounds = true
        WebEngine.showPlayer(in: v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { WebEngine.showPlayer(in: v) }
    static func dismantleUIView(_ v: UIView, coordinator: ()) { WebEngine.hidePlayer(from: v) }
}

enum OnlineOrientation {
    static func landscape() { request(.landscape) }
    static func free() { request(.all) }
    private static func request(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

/// The video over the cover tiles (same place and size as the lyrics): just the picture, a close button (top left), the quality gear
/// (top right) and the full screen button (bottom right).
struct OnlineVideoPanel: View {
    @EnvironmentObject var online: OnlinePlayer
    var full = false
    let onClose: () -> Void
    let onToggleFull: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if online.videoBlocked {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.slash").font(.system(size: 30)).foregroundStyle(.white.opacity(0.7))
                    Text("Video is set to Wi-Fi only").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("You are not on Wi-Fi, so the picture stays off to save your data. The sound keeps playing.")
                        .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.7)).padding(.horizontal, 30)
                    Button { online.showVideoAnyway() } label: {
                        Text("Show anyway").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 16).padding(.vertical, 8).background(Capsule().fill(Color.white))
                    }
                }
            } else if online.videoIsPage { WebVideoSurface() } else { OnlineVideoSurface(player: online.videoPlayer) }
            VStack {
                HStack {
                    Button(action: onClose) { chip("xmark") }
                    Spacer()
                    qualityMenu
                }
                Spacer()
                HStack {
                    if online.qualityBusy {
                        HStack(spacing: 6) { ProgressView().controlSize(.mini).tint(.white); Text("Picture quality…").font(.system(size: 11)).foregroundStyle(.white.opacity(0.8)) }
                            .padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(Color.black.opacity(0.55)))
                    }
                    Spacer()
                    Button(action: onToggleFull) { chip(full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                }
            }
            .padding(full ? 20 : 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: full ? 0 : 20, style: .continuous))
        .onAppear { online.panelOpened() }
        .onDisappear { online.panelClosed() }
        .task(id: online.current?.id) { await online.prepareVideo() }
    }

    private func chip(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 38, height: 38).background(Circle().fill(Color.black.opacity(0.55)))
    }

    private var qualityMenu: some View {
        Menu {
            Button { online.chooseQuality(nil) } label: { pick("Max quality", online.qualityPref == "max") }
            ForEach(online.videoQualities, id: \.self) { q in
                Button { online.chooseQuality(q) } label: { pick(q, online.qualityPref == q) }
            }
            if online.videoQualities.isEmpty {
                Text(online.qualityBusy ? "Looking for the site's choices…" : "The site shows no quality choice")
            }
        } label: { chip("gearshape") }
    }

    @ViewBuilder private func pick(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

/// The video taken to the whole screen, turned to landscape.
struct OnlineVideoFull: View {
    @EnvironmentObject var online: OnlinePlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        OnlineVideoPanel(full: true, onClose: { dismiss() }, onToggleFull: { dismiss() })
            .background(Color.black.ignoresSafeArea())
            .ignoresSafeArea()
            .statusBarHidden(true)
            .onAppear { OnlineOrientation.landscape() }
            .onDisappear { OnlineOrientation.free() }
    }
}
