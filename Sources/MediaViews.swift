import SwiftUI
import AVFoundation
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

let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]
