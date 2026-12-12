import SwiftUI
import UIKit

// Torrent > Feeds: RSS / Atom feeds, their items, and an optional auto-add filter (Android TorrentFeedsActivity).

struct TorrentFeedsView: View {
    let back: () -> Void
    @ObservedObject private var eng = TorrentEngine.shared
    @ObservedObject private var feeds = TorrentFeeds.shared
    @State private var open: Feed?
    @State private var toast: String?
    @State private var editor: FeedEditSpec?
    @State private var menuFeed: Feed?
    @State private var deleteFeed: Feed?
    @State private var download: FeedItem?
    @State private var born = TorrentEngine.shared.exitStamp

    struct FeedEditSpec: Identifiable { let id = UUID(); var feed: Feed? }

    var body: some View {
        ZStack {
            TT.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                TBar {
                    TIconButton(system: "arrow.left") { if open != nil { open = nil } else { back() } }
                    Spacer()
                    TIconButton(system: "arrow.triangle.2.circlepath") { toast = "Refreshing\u{2026}"; feeds.refreshAll() }
                    TIconButton(system: "plus") { editor = FeedEditSpec(feed: nil) }
                }
                HStack { TTitle(text: open?.name ?? "Feeds").lineLimit(2); Spacer() }
                    .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 14)
                ScrollView {
                    VStack(spacing: 0) {
                        let _ = feeds.version
                        if let f = open { itemsList(f) } else { feedList }
                        Color.clear.frame(height: 40)
                    }
                    .frame(maxWidth: 820).frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
        }
        .navigationBarHidden(true)
        .tToast($toast)
        .sheet(item: $editor) { spec in FeedEditSheet(feed: spec.feed) { toast = $0 } }
        .confirmationDialog(menuFeed?.name ?? "", isPresented: Binding(get: { menuFeed != nil }, set: { if !$0 { menuFeed = nil } }), titleVisibility: .visible) {
            if let f = menuFeed {
                Button("Edit") { editor = FeedEditSpec(feed: f) }
                Button("Delete", role: .destructive) { deleteFeed = f }
            }
        }
        .alert("Delete feed?", isPresented: Binding(get: { deleteFeed != nil }, set: { if !$0 { deleteFeed = nil } })) {
            Button("Delete", role: .destructive) { if let f = deleteFeed { feeds.remove(f); if open === f { open = nil } }; deleteFeed = nil }
            Button("Cancel", role: .cancel) { deleteFeed = nil }
        }
        .alert("Download?", isPresented: Binding(get: { download != nil }, set: { if !$0 { download = nil } })) {
            Button("Download") {
                if let fi = download {
                    eng.addFromUrl(fi.link) { toast = $0 }
                    fi.added = true
                    feeds.save()
                }
                download = nil
            }
            Button("Cancel", role: .cancel) { download = nil }
        } message: { Text(download.map { $0.title.isEmpty ? $0.link : $0.title } ?? "") }
        .onAppear { feeds.load() }
        .onChange(of: eng.exitStamp) { _, s in if s != born { back() } }
    }

    @ViewBuilder private var feedList: some View {
        if feeds.feeds.isEmpty {
            Text("No feeds yet.\nTap + to add an RSS feed.").font(.system(size: 15)).foregroundStyle(TT.sub)
                .multilineTextAlignment(.center).lineSpacing(4).padding(.top, 90).padding(.horizontal, 24)
        }
        ForEach(feeds.feeds) { f in
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(TT.text)
                    Text(f.url).font(.system(size: 12.5)).foregroundStyle(TT.sub).lineLimit(1).truncationMode(.tail)
                    let extra = (f.auto && !f.filter.isEmpty ? "Auto-add: \(f.filter) \u{2022} " : "")
                        + "\(f.items.count) items \u{2022} " + (f.lastRefresh > 0 ? "updated \(TT.date(f.lastRefresh))" : "not refreshed yet")
                    Text(extra).font(.system(size: 12.5)).foregroundStyle(TT.sub).padding(.top, 4)
                }
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { open = f }
                .onLongPressGesture { menuFeed = f }
                TDivider()
            }
        }
    }

    @ViewBuilder private func itemsList(_ f: Feed) -> some View {
        if let e = f.error {
            Text("Last refresh failed: \(e)").font(.system(size: 13)).foregroundStyle(TT.danger)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)
        }
        if f.items.isEmpty {
            Text("No items yet. Tap the refresh icon to fetch them.").font(.system(size: 15)).foregroundStyle(TT.sub)
                .multilineTextAlignment(.center).padding(.top, 90).padding(.horizontal, 24)
        }
        ForEach(Array(f.items.enumerated()), id: \.offset) { _, fi in
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fi.title).font(.system(size: 15)).foregroundStyle(fi.added ? TT.sub : TT.text).lineLimit(3)
                    Text((fi.added ? "Added \u{2022} " : "") + TT.date(fi.seenAt)).font(.system(size: 12)).foregroundStyle(TT.sub)
                }
                .padding(.horizontal, 24).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { download = fi }
                TDivider()
            }
        }
    }
}

private struct FeedEditSheet: View {
    let feed: Feed?
    let toast: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var filter: String
    @State private var auto: Bool

    init(feed: Feed?, toast: @escaping (String) -> Void) {
        self.feed = feed; self.toast = toast
        _name = State(initialValue: feed?.name ?? "")
        _url = State(initialValue: feed?.url ?? "")
        _filter = State(initialValue: feed?.filter ?? "")
        _auto = State(initialValue: feed?.auto ?? false)
    }

    private func box(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text).keyboardType(.URL)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .foregroundStyle(TT.text).padding(12).background(TT.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(feed == nil ? "Add feed" : "Edit feed").font(.system(size: 20, weight: .medium)).foregroundStyle(TT.text)
                box("Name", $name)
                box("Feed URL (https://\u{2026})", $url)
                box("Auto-add filter (keyword or regex, optional)", $filter)
                HStack {
                    Text("Add matching items automatically").font(.system(size: 15)).foregroundStyle(TT.text)
                    Spacer()
                    TToggle(isOn: $auto)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.foregroundStyle(TT.accent).padding(.horizontal, 12)
                    Button("Save") {
                        let u = url.trimmingCharacters(in: .whitespaces)
                        if !u.lowercased().hasPrefix("http") { toast("Enter a feed URL"); return }
                        let feeds = TorrentFeeds.shared
                        if let f = feed {
                            let n = name.trimmingCharacters(in: .whitespaces)
                            f.name = n.isEmpty ? u : n; f.url = u
                            f.filter = filter.trimmingCharacters(in: .whitespaces); f.auto = auto
                            feeds.save()
                        } else {
                            feeds.add(name: name.trimmingCharacters(in: .whitespaces), url: u, filter: filter, auto: auto)
                        }
                        feeds.refreshAll()
                        dismiss()
                    }.foregroundStyle(TT.accent).fontWeight(.medium)
                }
            }.padding(22)
        }
        .background(TT.bg.ignoresSafeArea())
        .presentationDetents([.height(440), .large])
    }
}
