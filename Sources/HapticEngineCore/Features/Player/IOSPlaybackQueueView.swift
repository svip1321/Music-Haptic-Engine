import SwiftUI
import Combine

/// The iPad queue shares the player's backdrop and replaces its lyric column.
/// There is no navigation container, sheet chrome, or separate background.
struct IOSInlinePlaybackQueueView: View {
    @Environment(\.appSongRowTap) private var appSongRowTap
    @EnvironmentObject private var player: PlayerService
    @Environment(\.nowPlayingFlushPanelEdges) private var flushPanelEdges
    @State private var rows: [InlineQueueItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.component) {
            HStack(alignment: .center, spacing: Theme.Spacing.small) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("待播清单")
                        .font(Theme.Typography.sectionTitle.weight(.bold))
                    Text("\(player.upcomingTracks.count) 首歌曲")
                        .font(Theme.Typography.secondary.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, flushPanelEdges ? 0 : Theme.Spacing.small)
            .appPageElementMotion(.section)

            List {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                    inlineRow(item.track, upcomingIndex: index)
                        .listRowInsets(EdgeInsets(top: 7, leading: flushPanelEdges ? 0 : 8, bottom: 7, trailing: flushPanelEdges ? 0 : 8))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .onMove { offsets, destination in
                    if player.moveUpcoming(from: offsets, to: destination, matching: rows.map { $0.track.id }) {
                        rows.move(fromOffsets: offsets, toOffset: destination)
                    } else {
                        reconcile(player.upcomingTracks)
                    }
                }
                if rows.isEmpty {
                    Text(player.currentTrack == nil ? "播放队列是空的" : "没有待播歌曲")
                        .font(Theme.Typography.body)
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, minHeight: 140)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.025),
                    .init(color: .black, location: 0.91),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, flushPanelEdges ? 0 : Theme.Layout.trackListInset)
        .padding(.top, flushPanelEdges ? 0 : Theme.Spacing.component)
        .accessibilityIdentifier("inlinePlaybackQueue")
        .onAppear { reconcile(player.upcomingTracks) }
        .onChange(of: player.upcomingTracks) { reconcile($0) }
    }

    /// Keep a distinct identity per occurrence, including duplicate songs,
    /// so native drag reordering moves the same row throughout the gesture.
    private func reconcile(_ tracks: [Track]) {
        var available = Dictionary(grouping: rows, by: { $0.track.id })
        rows = tracks.map { track in
            if var matches = available[track.id], !matches.isEmpty {
                var item = matches.removeFirst()
                available[track.id] = matches
                item.track = track
                return item
            }
            return InlineQueueItem(track: track)
        }
    }

    private func inlineRow(_ track: Track, upcomingIndex: Int) -> some View {
        Button {
            appSongRowTap()
            player.jumpToUpcoming(at: upcomingIndex, matching: track.id)
        } label: {
            HStack(spacing: Theme.Spacing.control) {
                InlineQueueArtwork(track:track)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .appPageElementMotion(.rowArtwork)
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text(track.name)
                        .font(Theme.Typography.body.weight(.medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .appPageNativePairLine(0,key:"queue-sheet:\(track.name)")
                    Text(track.artistNames)
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.white.opacity(0.55))
                        .appPageNativePairLine(1,key:"queue-sheet-artist:\(track.artistNames)")
                }
                .lineLimit(1)
                .appPageElementMotion(.rowText, pairedText: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                ModelAlignmentRowBadge(track: track)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                player.removeUpcoming(at: upcomingIndex, matching: track.id)
            } label: {
                Label("从待播清单移除", systemImage: "minus.circle")
            }
        }
        .accessibilityAction(named: Text("上移")) {
            if upcomingIndex > 0 {
                moveRow(at: upcomingIndex, to: upcomingIndex - 1)
            }
        }
        .accessibilityAction(named: Text("下移")) {
            if upcomingIndex + 1 < rows.count {
                moveRow(at: upcomingIndex, to: upcomingIndex + 2)
            }
        }
    }

    private func moveRow(at index: Int, to destination: Int) {
        let offsets = IndexSet(integer: index)
        if player.moveUpcoming(from: offsets, to: destination, matching: rows.map { $0.track.id }) {
            withAnimation(.easeInOut(duration: 0.2)) {
                rows.move(fromOffsets: offsets, toOffset: destination)
            }
        }
    }
}

private struct InlineQueueItem: Identifiable {
    let id = UUID()
    var track: Track
}

/// The queue stores recording snapshots, not the live local artwork URL.
/// Read the exact same manual/embedded/sidecar/automatic cache as Home.
/// Keep old artwork visible during same-recording refresh, and never show a
/// cancelled request's artwork for a different recording.
private struct InlineQueueArtwork: View {
    let track:Track
    #if os(iOS)
    @State private var resolvedTrack:Track?
    @State private var resolvedAddress:String?
    @State private var revision=0
    private struct Lookup:Hashable { let track:Track;let revision:Int }
    private var address:String? {
        resolvedTrack == track ? resolvedAddress ?? track.album.picUrl : track.album.picUrl
    }
    #else
    private var address:String? { track.album.picUrl }
    #endif
    var body:some View {
        CachedAsyncImage(url:address?.resizedImageURL(144),animated:false)
        #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for:.manualTrackArtworkChanged)) { _ in
                if LocalMusicLibrary.isLocal(track) { revision &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for:.localAutomaticArtworkChanged)) { notification in
                if LocalMusicLibrary.isLocal(track),notification.object as? Int == track.id { revision &+= 1 }
            }
            .task(id:Lookup(track:track,revision:revision)) {
                guard LocalMusicLibrary.isLocal(track) else { return }
                let manual=await ManualTrackArtwork.saved(for:track)
                guard !Task.isCancelled else { return }
                let result:String?
                if let manual { result=manual.absoluteString }
                else { result=await LocalMusicLibrary.shared.artwork(for:track) }
                guard !Task.isCancelled else { return }
                // Update address and identity together. Layout and queue order are untouched.
                resolvedTrack=track
                resolvedAddress=result
            }
        #endif
    }
}
