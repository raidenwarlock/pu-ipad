import AVFoundation

/// Keeps the app running after you leave it, so downloads continue. It loops a silent sound; iPadOS lets apps that are
/// playing audio keep running. It mixes with other audio and uses extra battery, so it only runs while torrents run.
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()
    private var player: AVAudioPlayer?

    func update(wanted: Bool) {
        if !wanted { stop(); return }
        if player?.isPlaying == true { return }
        let s = AVAudioSession.sharedInstance()
        if s.category != .playback { try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers]) }
        try? s.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence())
            player?.numberOfLoops = -1
            player?.volume = 0.05
            player?.prepareToPlay()
        }
        player?.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// One second of silence as a WAV file.
    private static func silence() -> Data {
        let rate = 8000, bytes = rate * 2
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        d.append(Data(count: bytes))
        return d
    }
}
