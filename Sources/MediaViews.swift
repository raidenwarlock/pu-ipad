import SwiftUI
import AVFoundation
import AVKit
import UniformTypeIdentifiers

/// Music and videos are kept in the app's Documents folder, which shows up in the Files app
/// (UIFileSharingEnabled), so you can also drop files in there from a PC or the Files app.
enum Library {
    static func folder(_ name: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func files(in name: String, extensions: Set<String>) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder(name), includingPropertiesForKeys: nil)) ?? []
        return all.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Copies picked files into the library. Never overwrites: adds " (1)" like the Android app.
    static func importFiles(_ urls: [URL], into name: String) {
        let dir = folder(name)
        for src in urls {
            let ok = src.startAccessingSecurityScopedResource()
            defer { if ok { src.stopAccessingSecurityScopedResource() } }
            var dest = dir.appendingPathComponent(src.lastPathComponent)
            var n = 1
            while FileManager.default.fileExists(atPath: dest.path) {
                let base = src.deletingPathExtension().lastPathComponent
                dest = dir.appendingPathComponent("\(base) (\(n)).\(src.pathExtension)")
                n += 1
            }
            try? FileManager.default.copyItem(at: src, to: dest)
        }
    }
}

let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

// MARK: - video

struct VideoView: View {
    @State private var files: [URL] = []
    @State private var picking = false
    @State private var playing: URL?

    var body: some View {
        Group {
            if files.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film").font(.system(size: 54)).foregroundStyle(Theme.sub)
                    Text("No videos yet").font(.title3.bold()).foregroundStyle(Theme.text)
                    Text("Tap Add, or copy videos into Files › On My iPad › probably useless › Videos. MP4, MOV and M4V play.")
                        .font(.footnote).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                }
                .padding()
            } else {
                List {
                    ForEach(files, id: \.self) { url in
                        Button { playing = url } label: {
                            Label(url.deletingPathExtension().lastPathComponent, systemImage: "play.rectangle.fill")
                                .foregroundStyle(Theme.text).lineLimit(1)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                try? FileManager.default.removeItem(at: url); reload()
                            }
                        }
                        .listRowBackground(Theme.card)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Video")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button { picking = true } label: { Label("Add", systemImage: "plus") } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Library.importFiles(urls, into: "Videos"); reload() }
        }
        .fullScreenCover(item: Binding(get: { playing.map(VideoItem.init) }, set: { playing = $0?.url })) { item in
            PlayerScreen(url: item.url)
        }
        .onAppear { reload() }
    }

    private func reload() { files = Library.files(in: "Videos", extensions: videoExtensions) }
}

struct VideoItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct PlayerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()

    var body: some View {
        ZStack(alignment: .topLeading) {
            VideoPlayer(player: player).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.85))
            }
            .padding(20)
        }
        .background(Color.black)
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.play()
        }
        .onDisappear { player.pause() }
    }
}
