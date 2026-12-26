import SwiftUI
import Combine
import ImageIO

/// Only menu availability and recording identity affect the local-song
/// menu. Byte/lyric progress and unrelated player events do not repaint the
/// list. The actual actions and their existing recording checks remain live.
@MainActor
final class LocalRecordingMenuRefresh:ObservableObject {
    static let previewShared=LocalRecordingMenuRefresh()
    private enum Phase:Equatable {
        case hidden,queued,running,paused,aligned,fullyAligned,partial,failed,interrupted
        init(_ value:MusicModelAlignmentDisplay.State) {
            switch value {
            case .hidden:self = .hidden
            case .queued:self = .queued
            case .running:self = .running
            case .paused:self = .paused
            case .aligned:self = .aligned
            case .fullyAligned:self = .fullyAligned
            case .partial:self = .partial
            case .failed:self = .failed
            case .interrupted:self = .interrupted
            }
        }
    }
    private struct Recording:Equatable {
        let track:MusicAlignmentTrackKey?
        let singAvailable:Bool
    }
    private struct Alignment:Equatable {
        let phases:[MusicAlignmentTrackKey:Phase]
        let authored:[MusicAlignmentTrackKey:MusicModelAlignmentDisplay.AuthoredCoverage]
        let stems:Set<MusicAlignmentTrackKey>
        let pausingStems:Set<MusicAlignmentTrackKey>
        let pausedStems:Set<MusicAlignmentTrackKey>
        let paused:Set<MusicAlignmentTrackKey>
        let continuation:Set<MusicAlignmentTrackKey>
        let cacheRevision:UInt
    }
    @Published private(set) var revision:UInt=0
    private var recording:Recording
    private var alignment:Alignment
    private var subscriptions=Set<AnyCancellable>()
    private var queued=false
    private var alignmentDirty=false
    init() {
        recording=Self.readRecording()
        alignment=Self.readAlignment()
        PlayerService.shared.objectWillChange.sink { [weak self] _ in self?.schedule(alignmentChanged:false) }.store(in:&subscriptions)
        MusicAlignmentJobs.shared.display.objectWillChange.sink { [weak self] _ in self?.schedule(alignmentChanged:true) }.store(in:&subscriptions)
    }
    private static func readRecording()->Recording {
        let p=PlayerService.shared
        return .init(track:p.currentTrack.map(MusicAlignmentTrackKey.init),singAvailable:p.singAvailable)
    }
    private static func readAlignment()->Alignment {
        let d=MusicAlignmentJobs.shared.display
        return .init(phases:d.states.mapValues(Phase.init),authored:d.authoredCoverage,stems:Set(d.stemStages.keys),pausingStems:d.pausingStemKeys,pausedStems:Set(d.pausedStemStages.keys),paused:d.manuallyPausedKeys,
                     continuation:d.continuationKeys,cacheRevision:d.singingCacheRevision)
    }
    private func schedule(alignmentChanged:Bool) {
        // A playback-clock/controller notification cannot change the model
        // dictionaries. Preserve the exact recording check, but never
        // rebuild the large alignment projection on an unrelated event.
        alignmentDirty = alignmentDirty || alignmentChanged
        guard !queued else{return};queued=true
        DispatchQueue.main.async { [weak self] in
            guard let self else{return};self.queued=false
            let needsAlignment=self.alignmentDirty
            self.alignmentDirty=false
            let nextRecording=Self.readRecording()
            let nextAlignment=needsAlignment ? Self.readAlignment():self.alignment
            guard nextRecording != self.recording || nextAlignment != self.alignment else{return}
            self.recording=nextRecording;self.alignment=nextAlignment;self.revision &+= 1
        }
    }
}

/// Keep account, provider and redownload actions off manually added files.
@MainActor
struct LocalMusicSection: View {
    @ObservedObject var library: LocalMusicLibrary
    private let player = PlayerService.shared
    private let alignmentDisplay = MusicAlignmentJobs.shared.display
    @StateObject private var menuRefresh=LocalRecordingMenuRefresh()
    @Environment(\.appSongRowTap) private var appSongRowTap
    @Environment(\.scenePhase) private var scenePhase
    @State private var foregroundRefresh = ForegroundRefreshGate()
    @Environment(\.colorScheme) private var colorScheme
    @State private var renaming: Track?
    @State private var removing: Track?
    @State private var newName = ""
    @State private var showsRename = false
    @State private var showsRemove = false
    @State private var lyricsRequest: ManualLyricsRequest?
    @State private var directory: LocalSongDirectory?
    @State private var showsAlignmentLanguage = false
    @State private var alignmentRequest: AlignmentRequest?

    private enum AlignmentTarget: Equatable {
        case imported(Track)

        var track: Track {
            switch self {
            case .imported(let track): return track
            }
        }
    }

    private struct AlignmentRequest {
        let target: AlignmentTarget
        let correcting: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.component) {
            HStack {
                Text("本地音乐").font(Theme.Typography.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if library.isRefreshing { ProgressView().controlSize(.small).accessibilityLabel("正在查找本地歌曲") }
                Button {
                    Task { await library.refresh(afterChange: true) }
                } label: {
                    Image(systemName: "arrow.clockwise").font(Theme.Typography.body)
                        .appPageNativeControlMotion("local-refresh")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新本地音乐")
                .disabled(library.isRefreshing)
            }
            if library.tracks.isEmpty {
                Text("把歌曲放到「文件 → 我的 iPhone」里的触感引擎应用文件夹，就能在这里播放。")
                    .font(Theme.Typography.secondary).foregroundStyle(.secondary)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.tracks) { track in
                        HStack(spacing: Theme.Spacing.control) {
                            Button {
                                appSongRowTap()
                                player.play(tracks: library.tracks, source: .none, startAt: track)
                            } label: {
                                HStack(spacing: Theme.Spacing.control) {
                                    LocalTrackCover(track: track, library: library)
                                        .appPageElementMotion(.rowArtwork)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.name).font(Theme.Typography.trackTitle).lineLimit(1).truncationMode(.tail)
                                            .appPageNativePairLine(0,key:"local:\(track.name)")
                                        if !track.artistNames.isEmpty {
                                            Text(track.artistNames).font(Theme.Typography.caption).foregroundStyle(.secondary)
                                                .appPageNativePairLine(1,key:"local-artist:\(track.artistNames)")
                                        }
                                    }
                                    .lineLimit(1)
                                    .appPageElementMotion(.rowText, pairedText: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            LocalSongBadgeColumns(track: track) {
                                LocalSongQualityBadge(quality: library.quality(for: track))
                            } more: {
                                Menu {
                                    Button("重命名文件", systemImage: "pencil") {
                                        renaming = track
                                        newName = track.localRelativePath?.split(separator: "/").last.map {
                                            ($0 as NSString).deletingPathExtension
                                        } ?? track.name
                                        showsRename = true
                                    }
                                    Button("删除文件", systemImage: "trash", role: .destructive) {
                                        removing = track
                                        showsRemove = true
                                    }
                                } label: {
                                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                                        .appPageNativeControlMotion("local-more")
                                }
                                .accessibilityLabel("管理本地文件")
                            }
                        }
                        .modifier(TrackContextPreview(useNativeLift: true, previewHeight: 50,
                                                      preview: { AnyView(localContextPreview(track)) }) {
                            MusicStemProgressMenuStatus(track: track)
                            alignmentActions(.imported(track))
                            Button("手动匹配歌词", systemImage: "text.quote") {
                                lyricsRequest = ManualLyricsRequest(track: track)
                            }

                            Button("打开文件目录", systemImage: "folder") {
                                guard let file = library.fileURL(for: track) else { return }
                                directory = LocalSongDirectory(url: file.deletingLastPathComponent())
                            }
                            Button("删除歌曲", systemImage: "trash", role: .destructive) {
                                removing = track
                                showsRemove = true
                            }
                        })
                        .modifier(languageDialog(for: .imported(track)))
                        Divider()
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        .accessibilityIdentifier("local-music-section")

        .onChange(of:scenePhase) { phase in if phase == .background {foregroundRefresh.backgrounded()} }
        .task(id: scenePhase) {
            guard foregroundRefresh.shouldRefresh(active:scenePhase == .active) else{return}
            // The window already scans on actual background return; respect the
            // coalescing library and avoid a second immediate refresh.
            if foregroundRefresh.hasRefreshed {do {try await Task.sleep(for:.milliseconds(650))} catch {return}}
            await library.refresh()
            if !Task.isCancelled {foregroundRefresh.completed()}
        }
        .sheet(item: $lyricsRequest) { ManualLyricsMatchSheet(request: $0) }
        .sheet(item: $directory) { LocalSongDirectoryBrowser(directory: $0.url) }
        .alert("重命名文件", isPresented: $showsRename) {
            TextField("文件名", text: $newName)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                guard let track = renaming else { return }
                let name = newName
                renaming = nil
                mutate(track) { try await library.rename(track, to: name) }
            }
        } message: {
            Text("修改的是「文件」里的原文件名，不改变音频内容。")
        }
        .alert("删除本地歌曲？", isPresented: $showsRemove, presenting: removing) { track in
            Button("取消", role: .cancel) { removing = nil }
            Button("删除", role: .destructive) {
                removing = nil
                mutate(track) { try await library.remove(track) }
            }
        } message: { track in
            Text("会删除「文件」里的原文件：\(track.name)")
        }
    }

    private func languageDialog(for target: AlignmentTarget) -> LocalAlignmentLanguageDialog {
        let request = alignmentRequest.flatMap { $0.target == target ? $0 : nil }
        return LocalAlignmentLanguageDialog(
            isPresented: Binding(
                get: { showsAlignmentLanguage && alignmentRequest?.target == target },
                set: { if !$0, alignmentRequest?.target == target { showsAlignmentLanguage = false } }
            ),
            correcting: request?.correcting ?? false,
            onSelect: { language in startAlignment(target, language: language) }
        )
    }

    private func canTargetCurrentRecording(_ target: AlignmentTarget) -> Bool {
        switch target {
        case .imported(let track):
            return player.currentTrack.map(MusicAlignmentTrackKey.init) == MusicAlignmentTrackKey(track)
        }
    }

    private func showAlignmentPlaybackHint() {
        ToastCenter.shared.show("请先从这个列表播放该歌曲，再长按使用模型对齐")
    }

    private func startAlignment(_ target: AlignmentTarget, language: MusicSOFALanguage? = nil) {
        guard canTargetCurrentRecording(target) else { showAlignmentPlaybackHint(); return }
        player.alignLyricsAndHaptics(for: target.track, language: language, intent: .restart)
    }

    private func chooseAlignmentLanguage(_ target: AlignmentTarget, correcting: Bool) {
        guard canTargetCurrentRecording(target) else { showAlignmentPlaybackHint(); return }
        alignmentRequest = .init(target: target, correcting: correcting)
        showsAlignmentLanguage = true
    }

    private func hasAlignmentJob(_ target: AlignmentTarget) -> Bool {
        switch target {
        case .imported(let track): return player.hasAlignmentJob(for: track)
        }
    }

    @ViewBuilder
    private func alignmentActions(_ target: AlignmentTarget) -> some View {
        let track = target.track
        let current = canTargetCurrentRecording(target)
        let stemAction = alignmentDisplay.stemMenuAction(for:MusicAlignmentTrackKey(track),canGenerate:current && !player.singAvailable)
        if stemAction == .pause || stemAction == .pausing || stemAction == .resume {
            MusicStemProgressMenuStatus(track:track)
        }
        switch stemAction {
        case .pause:
            Button("暂停生成音轨",systemImage:"pause") { player.cancelKimSingingStems(for: track) }
        case .pausing:
            Button("正在暂停生成音轨",systemImage:"pause.circle") {}.disabled(true)
        case .resume:
            Button("继续生成音轨",systemImage:"play.fill") { player.generateKimSingingStems(for: track) }
        case .generate:
            Button("用 Kim 生成人声与伴奏", systemImage: "waveform") { player.generateKimSingingStems(for: track) }
        case .hidden: EmptyView()
        }
        if alignmentDisplay.authoredStatus(for: MusicAlignmentTrackKey(track)) == .complete {
            Button("歌词已完整对齐", systemImage: "checkmark.circle") {}.disabled(true)
        } else if alignmentDisplay.authoredStatus(for: MusicAlignmentTrackKey(track)) == .checking {
            Button("正在检查歌词", systemImage: "clock") {}.disabled(true)
        } else if hasAlignmentJob(target) {
            if alignmentDisplay.manuallyPausedKeys.contains(MusicAlignmentTrackKey(track)) {
                Button("继续对齐") {
                    if hasAlignmentJob(target) { player.resumeAlignment(for: track) }
                }
            } else {
                Button("暂停对齐") {
                    if hasAlignmentJob(target) { player.pauseAlignment(for: track) }
                }
            }
            Button("停止对齐", role: .destructive) {
                if hasAlignmentJob(target) { player.stopAlignment(for: track) }
            }
        } else if current && alignmentDisplay.hasContinuation(for: MusicAlignmentTrackKey(track)) {
            Button("用当前模型补对齐") {
                guard canTargetCurrentRecording(target) else { showAlignmentPlaybackHint(); return }
                player.continueLyricsAndHaptics(for: track)
            }
            Button("用当前模型重新对齐…") { chooseAlignmentLanguage(target, correcting: false) }
            Button("更正对齐语言…") { chooseAlignmentLanguage(target, correcting: true) }
        } else {
            Button("逐字对齐歌词与触感", systemImage: "waveform") {
                chooseAlignmentLanguage(target, correcting: false)
            }
        }
    }

    private func localContextPreview(_ track: Track) -> some View {
        HStack(spacing: Theme.Spacing.component) {
            HStack(spacing: Theme.Spacing.control) {
                LocalTrackCover(track: track, library: library)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name).font(Theme.Typography.trackTitle).lineLimit(1).truncationMode(.tail)
                    if !track.artistNames.isEmpty {
                        Text(track.artistNames).font(Theme.Typography.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            LocalSongBadgeColumns(track: track) {
                LocalSongQualityBadge(quality: library.quality(for: track))
            } more: {
                Image(systemName: "ellipsis")
            }
        }
        .padding(.horizontal, 8)
    }

    private func mutate(_ track: Track, action: @escaping @MainActor () async throws -> Void) {
        guard player.currentTrack?.id != track.id else {
            ToastCenter.shared.show(HapticL10n.string( "切换到其他歌曲后再管理此文件。"))
            return
        }
        Task {
            do { try await action() }
            catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }
}
/// Host on the initiating row, just like the online TrackRow. This lets
/// the system finish the context-menu exit and animate its own sheet entrance.
struct LocalAlignmentLanguageDialog: ViewModifier {
    @Binding var isPresented: Bool
    let correcting: Bool
    let onSelect: (MusicSOFALanguage?) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(correcting ? "更正对齐语言" : "逐字对齐歌词与触感",
                                  isPresented: $isPresented, titleVisibility: .visible) {
            if !correcting {
                Button("自动识别语言") { onSelect(nil) }
            }
            ForEach([MusicSOFALanguage.ja, .ko, .en, .zh]) { language in
                Button(language.label) { onSelect(language) }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct LocalSongBadgeColumns<Quality: View, More: View>: View {
    let track: Track
    @ViewBuilder let quality: () -> Quality
    @ViewBuilder let more: () -> More

    var body: some View {
        HStack(spacing: 8) {
            quality().frame(width: 42)
            ModelAlignmentRowBadge(track: track, fallback: .none, fixedLocalColumns: true)
            more().frame(width: 44, height: 44)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }
}

private struct LocalSongQualityBadge: View {
    let quality: AudioQuality?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch quality {
        case .hires?, .lossless?:
            // Warm orange-gold of the Swift bird's upper wing.
            badgeText("SQ", Color(red: 0.91, green: 0.51, blue: 0.12))
        case .higher?, .exhigh?:
            badgeText("HQ", colorScheme == .dark
                ? Color(red: 0.49, green: 0.80, blue: 0.62)
                : Color(red: 0.09, green: 0.33, blue: 0.22))
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(colorScheme == .dark ? Color(red: 0.12, green: 0.25, blue: 0.19)
                            : Color(red: 0.86, green: 0.94, blue: 0.88), in: Capsule())
        case .standard?:
            badgeText(HapticL10n.string( "标准"), .secondary)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Color.secondary.opacity(0.10), in: Capsule())
        default:
            Color.clear.frame(height: 20).accessibilityHidden(true).allowsHitTesting(false)
        }
    }

    private func badgeText(_ label: String, _ color: Color) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityLabel(quality?.displayName ?? label)
    }
}

private struct LocalArtworkIdentity: Hashable { let track: Track; let revision: Int }
private struct LocalTrackCover: View {
    @Environment(\.appThemePalette) private var appThemePalette
    let track: Track
    let library: LocalMusicLibrary
    @State private var address: String?
    @State private var artworkRevision = 0
    var body: some View {
        CachedAsyncImage(url: address?.resizedImageURL(108), animated: false) {
            Image(systemName: "music.note").foregroundStyle(appThemePalette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(appThemePalette.accent.opacity(0.10))
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: .manualTrackArtworkChanged)) { _ in artworkRevision &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for:.localAutomaticArtworkChanged)) { notice in
            if notice.object as? Int == track.id { artworkRevision &+= 1 }
        }
        .task(id: LocalArtworkIdentity(track: track, revision: artworkRevision)) {
            if let manual = await ManualTrackArtwork.saved(for: track) {
                if !Task.isCancelled { address = manual.absoluteString }
                return
            }
            guard !Task.isCancelled else { return }
            address = nil
            let artwork = await library.artwork(for: track)
            if !Task.isCancelled { address = artwork }
        }
    }
}
