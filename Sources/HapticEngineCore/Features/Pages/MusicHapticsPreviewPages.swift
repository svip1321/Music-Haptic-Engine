import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreText
import QuartzCore
import Combine

/// Ignore the scanner's transient busy flag on the visible home grid.
@MainActor private final class PreviewHomeLibraryDisplay:ObservableObject {
    struct Snapshot:Equatable { let tracks:[Track]; let unreadable:Int; let ready:Bool }
    static let shared=PreviewHomeLibraryDisplay()
    @Published private(set) var snapshot:Snapshot
    private var subscription:AnyCancellable?
    private init() {
        let library=LocalMusicLibrary.shared
        snapshot = .init(tracks:library.tracks,unreadable:library.unreadableFileCount,ready:library.initialHomeReady)
        subscription=Publishers.CombineLatest3(library.$tracks,library.$unreadableFileCount,library.$initialHomeReady)
            .map{Snapshot(tracks:$0.0,unreadable:$0.1,ready:$0.2)}.removeDuplicates()
            .sink { [weak self] value in
                if self?.snapshot != value {self?.snapshot=value}
            }
    }
}

/// Eight default placeholders, with a dynamically expanding local music grid. No bundled audio.
struct MusicHapticPreviewHome: View {
    @Environment(\.appThemePalette) private var appThemePalette
    @Environment(\.colorScheme) private var scheme
    private let library = LocalMusicLibrary.shared
    @ObservedObject private var libraryDisplay = PreviewHomeLibraryDisplay.shared
    @ObservedObject private var slots = PreviewSongSlots.shared
    @State private var selectedSlot: Int?
    @State private var showsImporter = false
    private var phone = PhonePageLayout()
    private let colors: [Color] = [
        Color(red: 0.95, green: 0.73, blue: 0.75),
        Color(red: 0.96, green: 0.82, blue: 0.67),
        Color(red: 0.95, green: 0.88, blue: 0.65),
        Color(red: 0.75, green: 0.87, blue: 0.72),
        Color(red: 0.68, green: 0.85, blue: 0.85),
        Color(red: 0.70, green: 0.80, blue: 0.93),
        Color(red: 0.79, green: 0.74, blue: 0.92),
        Color(red: 0.80, green: 0.79, blue: 0.83),
    ]
    private var slotRange: Range<Int> {
        0..<(libraryDisplay.snapshot.ready ? max(PreviewSongSlotOrdering.minimum, libraryDisplay.snapshot.tracks.count):0)
    }
    private var indexedTracks: [String: Track] {
        Dictionary(libraryDisplay.snapshot.tracks.compactMap { track in
            track.localRelativePath.map { ($0.precomposedStringWithCanonicalMapping, track) }
        }, uniquingKeysWith: { first, _ in first })
    }
    private var importTypes: [UTType] {
        [.audio] + LocalMusicLibrary.audioExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        let map = indexedTracks
        let range = slotRange
        let ordered = PreviewSongSlotOrdering.reconcile(slots.assigned, paths: libraryDisplay.snapshot.tracks.compactMap(\.localRelativePath))
        let queue = range.compactMap { ordered[String($0)].flatMap { map[$0] } }
        ProfileDetailPage {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section)
                // Each pair shares three independent rows: fixed square
                // covers, the tallest title actually needed by either song,
                // and metadata. Variable title height cannot center/shift
                // the cover or the status badges of its neighbor.
                if !libraryDisplay.snapshot.ready {
                    ProgressView().tint(appThemePalette.accent)
                        .frame(maxWidth:.infinity).padding(.vertical,24)
                        .accessibilityIdentifier("previewInitialLibraryLoading")
                }
                LazyVStack(alignment:.leading,spacing:Theme.Spacing.component) {
                    ForEach(0..<((range.count+1)/2),id:\.self) { row in
                        let leftIndex=row*2,rightIndex=row*2+1
                        let left=ordered[String(leftIndex)].flatMap{map[$0]}
                        let right=ordered[String(rightIndex)].flatMap{map[$0]}
                        PreviewAlbumPairLayout(columnSpacing:Theme.Spacing.component,
                                               lineSpacing:Theme.Spacing.small) {
                            coverSlot(left,index:leftIndex,count:range.count,queue:queue)
                            coverSlot(right,index:rightIndex,count:range.count,queue:queue)
                            titleSlot(left)
                            titleSlot(right)
                            metadataSlot(left)
                            metadataSlot(right)
                        }
                    }
                }
                .padding(.horizontal, phone.contentInset)
                if queue.count >= PreviewSongSlotOrdering.minimum {
                    Button {
                        openImporter(range.upperBound, afterMenu:false)
                    } label: {
                        Label("导入本地歌曲", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(appThemePalette.accent)
                    .padding(.horizontal, phone.contentInset)
                }
                if libraryDisplay.snapshot.unreadable > 0 {
                    Text("音乐目录中有 \(libraryDisplay.snapshot.unreadable) 个文件暂时不能解码，文件保留。下拉可重新扫描。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal,phone.contentInset)
                }
                PlayerClearanceSpacer()
            }
            .appTabRootTitleLift()
        }
        .appTabRootNavigationTitle("主页")
        .appNavigationBarBackground()
        .background(Theme.LikedMusic.background(scheme))
        .accessibilityIdentifier("hapticsPreviewHome")
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: importTypes) { result in
            guard let index = selectedSlot else { return }
            selectedSlot = nil
            switch result {
            case .success(let url):
                Task {
                    do {
                        try await slots.importAudio(url, into:index,library:library)
                        ToastCenter.shared.show("歌曲已导入")
                    } catch { ToastCenter.shared.show(HapticL10n.string("导入失败：\(error.localizedDescription)")) }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    ToastCenter.shared.show(HapticL10n.string("无法选择文件：\(error.localizedDescription)"))
                }
            }
        }
        .task {
            if libraryDisplay.snapshot.ready {slots.reconcile(libraryDisplay.snapshot.tracks)}
        }
        .onChange(of: libraryDisplay.snapshot) { snapshot in
            if snapshot.ready {slots.reconcile(snapshot.tracks)}
        }
        .refreshable { await library.refresh(afterChange:true) }
    }

    @ViewBuilder private func coverSlot(_ track:Track?,index:Int,count:Int,queue:[Track])->some View {
        if index>=count {
            Color.clear.frame(height:0).allowsHitTesting(false).accessibilityHidden(true)
        } else if let track {
            PreviewSongCard(track:track,queue:queue,library:library,fallback:colors[index%colors.count])
                .id(track.id)
        } else {
            PreviewCoverHitSurface {
                placeholderCover(colors[index%colors.count])
            }
            .contentShape(.contextMenuPreview,RoundedRectangle(cornerRadius:Theme.Radius.cover))
            .onTapGesture {openImporter(index,afterMenu:false)}
            .contextMenu {
                Button("导入本地歌曲",systemImage:"square.and.arrow.down") {
                    openImporter(index,afterMenu:true)
                }
            }
            .accessibilityLabel("封面占位 \(index+1)，长按导入本地歌曲")
            .accessibilityIdentifier("previewCover.\(index+1)")
        }
    }

    @ViewBuilder private func titleSlot(_ track:Track?)->some View {
        if let track {
            Text(track.name).font(Theme.Typography.cardTitle).lineLimit(2)
                .appPageNativeElementMotion("preview.title.\(track.id).\(track.name)",kind:.rowText)
                .frame(maxWidth:.infinity,alignment:.topLeading)
                .accessibilityIdentifier("previewSong.title.\(track.id)")
                .id(track.id)
        } else {
            Color.clear.frame(height:0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func metadataSlot(_ track:Track?)->some View {
        if let track {
            HStack(alignment:.center,spacing:6) {
                Text(track.artistNames).font(Theme.Typography.caption).foregroundStyle(.secondary)
                    .lineLimit(1).appPageNativeElementMotion("preview.artist.\(track.id).\(track.artistNames)",kind:.rowText)
                    .layoutPriority(1)
                Spacer(minLength:0)
                ModelAlignmentRowBadge(track:track,independentProgressColumns:true)
                    .fixedSize(horizontal:true,vertical:false)
            }
            .frame(maxWidth:.infinity,minHeight:20,alignment:.leading)
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("previewSong.metadata.\(track.id)")
            .id(track.id)
        } else {
            Color.clear.frame(height:0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func placeholderCover(_ color:Color)->some View {
        if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone {
            AppPageNativeAlbumCover(url:nil,fallback:color,border:nil,cornerRadius:Theme.Radius.cover,showsNote:false)
        } else {
            RoundedRectangle(cornerRadius:Theme.Radius.cover,style:.continuous)
                .fill(color).aspectRatio(1,contentMode:.fit).appPageElementMotion(.card)
        }
    }

    private func openImporter(_ index:Int, afterMenu:Bool) {
        selectedSlot=index
        if afterMenu {
            // UIKit must finish dismissing its native context menu before
            // presenting the system document picker from the root.
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(260))
                guard selectedSlot==index, !showsImporter else{return}
                showsImporter=true
            }
        } else { showsImporter=true }
    }
}

/// All screen widths and text lengths use the same row coordinates.
struct PreviewAlbumPairMetrics:Equatable {
    let side:CGFloat
    let titleTop:CGFloat
    let metadataTop:CGFloat
    let height:CGFloat

    static func resolve(width:CGFloat,gutter:CGFloat,lineSpacing:CGFloat,
                        titleHeights:[CGFloat],metadataHeights:[CGFloat])->Self {
        let side=max(0,(max(0,width)-max(0,gutter))/2)
        let title=max(0,titleHeights.max() ?? 0)
        let metadata=max(0,metadataHeights.max() ?? 0)
        let titleTop=side+(title>0 ? max(0,lineSpacing):0)
        let metadataTop=titleTop+title+(metadata>0 ? max(0,lineSpacing):0)
        return .init(side:side,titleTop:titleTop,metadataTop:metadataTop,height:metadataTop+metadata)
    }
}

/// A lazy pair contains cover L/R, title L/R and metadata L/R; the two
/// photos are proposed exactly square bounds and share one top coordinate.
/// Measure each title once at its actual width, using the taller title only
/// for this pair (not a global two-line blank reservation).
struct PreviewAlbumPairLayout:Layout {
    let columnSpacing:CGFloat
    let lineSpacing:CGFloat
    private func measure(_ width:CGFloat,_ subviews:Subviews)->(PreviewAlbumPairMetrics,[CGFloat]) {
        let side=max(0,(width-columnSpacing)/2)
        let size=ProposedViewSize(width:side,height:nil)
        guard subviews.count==6 else {
            return (.resolve(width:width,gutter:columnSpacing,lineSpacing:lineSpacing,titleHeights:[],metadataHeights:[]),[])
        }
        let titles=(2...3).map{subviews[$0].sizeThatFits(size).height}
        let metadata=(4...5).map{subviews[$0].sizeThatFits(size).height}
        return (.resolve(width:width,gutter:columnSpacing,lineSpacing:lineSpacing,titleHeights:titles,metadataHeights:metadata),metadata)
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize {
        let width=proposal.width.flatMap{$0.isFinite ? max(0,$0):nil} ?? 320
        let (metrics,_)=measure(width,subviews)
        return .init(width:width,height:metrics.height)
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        guard subviews.count==6 else{return}
        let (m,metadata)=measure(bounds.width,subviews)
        let natural=ProposedViewSize(width:m.side,height:nil)
        let square=ProposedViewSize(width:m.side,height:m.side)
        for col in 0...1 {
            let x=bounds.minX+CGFloat(col)*(m.side+columnSpacing)
            subviews[col].place(at:CGPoint(x:x,y:bounds.minY),anchor:.topLeading,proposal:square)
            subviews[2+col].place(at:CGPoint(x:x,y:bounds.minY+m.titleTop),anchor:.topLeading,proposal:natural)
            let delta=max(0,((metadata.max() ?? 0)-metadata[col])/2)
            subviews[4+col].place(at:CGPoint(x:x,y:bounds.minY+m.metadataTop+delta),anchor:.topLeading,proposal:natural)
        }
    }
}

/// A noninteractive UIViewRepresentable is only the visual surface. SwiftUI
/// must have its own full-size transparent hit shape *inside* the button
/// label, otherwise a native-only label can expose an accessibility button
/// and accept the context menu's long press without delivering a short tap.
private struct PreviewCoverHitSurface<Ink:View>:View {
    @ViewBuilder let ink:()->Ink
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:Theme.Radius.cover,style:.continuous)
        ZStack {
            ink().allowsHitTesting(false)
            shape.fill(Color.clear)
                .contentShape(.interaction,shape)
        }
        .contentShape(.interaction,shape)
    }
}

/// The linked cover pulse supplies all press feedback; the system Button
/// must not overlay its own transient tint/opacity on the photo.
private struct PreviewCoverTapStyle:ButtonStyle {
    func makeBody(configuration:Configuration)->some View {configuration.label}
}

/// Only an open menu consumes recording/model state changes. Playing a song
/// no longer invalidates every cover and title in the visible grid.
private struct PreviewSongOperationsObserver<Content:View>:View {
    @ObservedObject private var refresh=LocalRecordingMenuRefresh.previewShared
    @ViewBuilder let content:()->Content
    var body:some View {
        let _=refresh.revision
        content()
    }
}

/// Scope matching mutations to the cover ink. Updating the card's Button
/// or TrackContextPreview while a long press is in flight can invalidate
/// SwiftUI's gesture/context-menu registration. Only this leaf observes the
/// job state, so the real hit rectangle and menu lifetime stay unchanged.
private struct PreviewPairingCover<Ink:View>:View {
    let key:MusicAlignmentTrackKey
    let display:LocalAutomaticPairingDisplay
    @ViewBuilder let ink:(Bool)->Ink
    @Environment(\.locale) private var locale
    @State private var matchingSnapshot:Bool?
    private var matchingNow:Bool {matchingSnapshot ?? display.isActive(key)}
    var body:some View {
        ink(matchingNow)
            .accessibilityValue(Text(matchingNow ? HapticL10n.raw("正在自动匹配",locale:locale) : ""))
            .onReceive(display.activePublisher(for:key)) { matching in
                if matchingSnapshot != matching {matchingSnapshot=matching}
            }
    }
}

private struct PreviewSongCard: View {
    @Environment(\.appThemePalette) private var appThemePalette
    let track: Track
    let queue: [Track]
    let library: LocalMusicLibrary
    let fallback: Color
    private let player = PlayerService.shared
    private let alignmentDisplay = MusicAlignmentJobs.shared.display
    @Environment(\.appSongRowTap) private var songTap
    @State private var artwork: LocalMusicLibrary.HomeArtwork?
    @State private var revision = 0
    @State private var showsLanguage = false
    @State private var correctingLanguage = false
    private struct PairRequest: Identifiable { let id = UUID(); let coverOnly: Bool }
    @State private var pairing: PairRequest?
    init(track:Track,queue:[Track],library:LocalMusicLibrary,fallback:Color) {
        self.track=track;self.queue=queue;self.library=library;self.fallback=fallback
        _artwork=State(initialValue:library.preparedHomeArtwork(for:track))
    }
    private var current: Bool { player.currentTrack.map(MusicAlignmentTrackKey.init) == MusicAlignmentTrackKey(track) }
    private var coverSurface: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.cover, style: .continuous)
                .fill(artwork == nil ? Color.clear : fallback)
            if let image=artwork?.image {
                Image(uiImage:image).resizable().scaledToFill()
            } else if artwork != nil {
                Image(systemName:"music.note").font(.system(size:42,weight:.light)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .aspectRatio(1, contentMode:.fit)
        .clipShape(RoundedRectangle(cornerRadius:Theme.Radius.cover,style:.continuous))
        .overlay {
            if artwork?.image != nil {
                RoundedRectangle(cornerRadius:Theme.Radius.cover,style:.continuous)
                    .strokeBorder(appThemePalette.accent.opacity(0.16),lineWidth:0.8)
                    .allowsHitTesting(false)
            }
        }
    }

    // The image and hairline share one transform; the native lift preview
    // does not subscribe to the page's live song-selection animation.
    private var cover: some View {
        PreviewPairingCover(key:MusicAlignmentTrackKey(track),display:library.automaticPairingDisplay) { matching in
            if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone {
                AppPageNativeAlbumCover(url:nil,fallback:artwork == nil ? .clear : fallback,
                    border:artwork?.image == nil ? nil : appThemePalette.accent.opacity(0.16),
                    cornerRadius:Theme.Radius.cover,showsNote:artwork != nil,
                    pairingActive:matching,pairingColor:appThemePalette.accent,preparedImage:artwork?.image)
            } else {
                coverSurface.overlay {
                    AutomaticPairingRingSurface(active:matching,tint:UIColor(appThemePalette.accent))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .appPageElementMotion(.card)
            }
        }
    }

    var body: some View {
        Button {
                #if DEBUG && targetEnvironment(simulator)
                library.armSyntheticPairingPreview()
                #endif
                songTap()
                player.play(tracks: queue, source: .none, startAt: track)
            } label: {
                PreviewCoverHitSurface {cover}
            }
            .buttonStyle(PreviewCoverTapStyle())
            .contentShape(.interaction,RoundedRectangle(cornerRadius:Theme.Radius.cover,style:.continuous))
            .accessibilityLabel(track.name)
            .accessibilityIdentifier("previewSong.\(track.id)")
            .modifier(TrackContextPreview(useNativeLift: true, previewHeight: 170, preview: {
                AnyView(coverSurface.padding(.vertical, 12))
            },sourceCornerRadius:Theme.Radius.cover,showsPreviewBackdrop:false) {
                PreviewSongOperationsObserver {
                Section("歌曲操作") {
                    Button("播放", systemImage: "play.fill") { songTap(); player.play(tracks: queue, source: .none, startAt: track) }
                    Button("手动匹配歌词", systemImage: "text.quote") { pairing = PairRequest(coverOnly: false) }
                    Button("匹配专辑封面", systemImage: "photo") { pairing = PairRequest(coverOnly: true) }
                }
                Section("使用模型") {
                    let stemAction = alignmentDisplay.stemMenuAction(for:MusicAlignmentTrackKey(track),canGenerate:true)
                    if stemAction == .pause || stemAction == .pausing || stemAction == .resume {
                        MusicStemProgressMenuStatus(track: track)
                    }
                    switch stemAction {
                    case .pause:
                        Button("暂停生成音轨", systemImage: "pause") { player.cancelKimSingingStems(for: track) }
                    case .pausing:
                        Button("正在暂停生成音轨", systemImage: "pause.circle") {}.disabled(true)
                    case .resume:
                        Button("继续生成音轨", systemImage: "play.fill") { player.generateKimSingingStems(for: track) }
                    case .generate:
                        Button("用 Kim 生成人声与伴奏", systemImage: "waveform") {
                            guard current else { ToastCenter.shared.show("请先播放这首歌曲，再长按生成人声"); return }
                            player.generateKimSingingStems(for: track)
                        }
                    case .hidden: EmptyView()
                    }
                    let authored = alignmentDisplay.authoredStatus(for: MusicAlignmentTrackKey(track))
                    if authored == .complete {
                        Button("歌词已完整对齐", systemImage: "checkmark.circle") {}.disabled(true)
                    } else if authored == .checking {
                        Button("正在检查歌词", systemImage: "clock") {}.disabled(true)
                    } else if player.hasAlignmentJob(for: track) {
                        if alignmentDisplay.manuallyPausedKeys.contains(MusicAlignmentTrackKey(track)) {
                            Button("继续对齐", systemImage: "play.fill") { player.resumeAlignment(for: track) }
                        } else {
                            Button("暂停对齐", systemImage: "pause") { player.pauseAlignment(for: track) }
                        }
                        Button("停止对齐", systemImage: "stop", role: .destructive) { player.stopAlignment(for: track) }
                    } else {
                        Button("逐字对齐歌词与触感", systemImage: "waveform.path") { chooseLanguage(false) }
                        if alignmentDisplay.hasContinuation(for: MusicAlignmentTrackKey(track)) {
                            Button("补对齐", systemImage: "arrow.clockwise") {
                                guard current else { ToastCenter.shared.show("请先播放这首歌曲"); return }
                                player.continueLyricsAndHaptics(for: track)
                            }
                            Button("更正对齐语言", systemImage: "globe") { chooseLanguage(true) }
                        }
                    }
                }
                }
            })
        .sheet(item: $pairing) { item in
            ManualLyricsMatchSheet(request: ManualLyricsRequest(track: track), coverOnly: item.coverOnly)
        }
        .modifier(LocalAlignmentLanguageDialog(isPresented: $showsLanguage, correcting: correctingLanguage, onSelect: { language in
            guard current else { return }
            player.alignLyricsAndHaptics(for: track, language: language, intent: .restart)
        }))
        .onReceive(NotificationCenter.default.publisher(for: .manualTrackArtworkChanged)) { _ in revision &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for:.localAutomaticArtworkChanged)) { notice in
            if notice.object as? Int == track.id { revision &+= 1 }
        }
        .task(id: MusicAlignmentTrackKey(track)) { await MusicAlignmentJobs.shared.recoverAuthoredTiming(for: track) }
        .task(id: revision) {
            // The previous image remains visible until the replacement is
            // fully decoded, including manual rematches and network pairing.
            let next=await library.resolveHomeArtwork(for:track)
            if !Task.isCancelled {
                artwork=next
                library.refreshPreparedHomeArtwork(next,for:track)
            }
        }
    }

    private func chooseLanguage(_ correcting: Bool) {
        guard current else { ToastCenter.shared.show("请先播放这首歌曲，再长按使用模型对齐"); return }
        correctingLanguage = correcting; showsLanguage = true
    }
}

struct PreviewLyricsPairingPage: View {
    @Environment(\.appThemePalette) private var appThemePalette
    @ObservedObject private var library = LocalMusicLibrary.shared
    private struct Request: Identifiable { let id = UUID(); let track: Track; let cover: Bool }
    @State private var request: Request?
    var body: some View {
        Form {
            Section("选择本地歌曲") {
                ForEach(library.tracks) { track in
                    Menu {
                        Button("手动匹配歌词", systemImage: "text.quote") { request = Request(track: track, cover: false) }
                        Button("匹配专辑封面", systemImage: "photo") { request = Request(track: track, cover: true) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(track.name).foregroundStyle(.primary).hapticSettingsInk()
                                Text(track.artistNames).font(.footnote).foregroundStyle(.secondary).hapticSettingsInk()
                            }
                            Spacer()
                            Image(systemName: "ellipsis").foregroundStyle(appThemePalette.accent).hapticSettingsInk(.button)
                        }
                    }
                }
            }
        }
        .hapticSettingsForm()
        .hapticSettingsDetailTitle("歌词与封面配对")
        .appNavigationBarBackground()
        .sheet(item: $request) { item in
            ManualLyricsMatchSheet(request: ManualLyricsRequest(track: item.track), coverOnly: item.cover)
        }
        .task { await library.refresh() }
    }
}

/// Settings remains the actual Music SettingsView, not a copied mock of its
/// controls. Local songs/model storage stays reachable to exercise playback.
struct MusicHapticPreviewSettingsRoot: View {
    var body: some View {
        SettingsView()
            .appTabRootNavigationTitle("设置")
            .appNavigationBarBackground()
            .environment(\.appPageSettingsRowsStatic, false)
            .environment(\.appPageNewControlMotionEnabled, true)
            .accessibilityIdentifier("hapticsPreviewSettingsRoot")
    }
}

/// A native Files-backed local list, preserving model and song-context actions.
struct MusicHapticPreviewLocalMusicPage: View {
    @ObservedObject private var library = LocalMusicLibrary.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                Text("将音频文件与同名 .lrc 歌词放入「文件 → 我的 iPhone → 触感引擎」；也支持音频文件自带的时间戳歌词。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Layout.contentInset)
                LocalMusicSection(library: library)
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Spacing.component)
        }
        .navigationTitle("本地歌曲")
        .nativeTabBarScrolling()
        .accessibilityIdentifier("previewLocalSongs")
    }
}

/// One visual line per native layer. Core Text wraps at the actual width;
/// labels never re-shape at display refresh rate. The same timestamp as
/// Music's tab/transport cue drives an absolute native keyframe trajectory.
struct PreviewProtocolLineText: View {
    @Environment(\.appThemePalette) private var appThemePalette
    enum Ink: Equatable {
        case primary, secondary, accent
        func color(accent: Color) -> UIColor {
            switch self {
            case .primary: return .label
            case .secondary: return .secondaryLabel
            case .accent: return UIColor(accent)
            }
        }
    }
    let text: String
    let textStyle: UIFont.TextStyle
    let weight: UIFont.Weight
    let ink: Ink
    @Environment(\.appPageElementCue) private var entryCue
    @Environment(\.appPageSongMotionChannel) private var channel
    @Environment(\.locale) private var appLocale
    @Environment(\.pushedDestination) private var destination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var lastPulse: Date?

    init(_ text: String, textStyle: UIFont.TextStyle, weight: UIFont.Weight = .regular, ink: Ink) {
        self.text = text
        self.textStyle = textStyle
        self.weight = weight
        self.ink = ink
    }

    var body: some View {
        let _ = appLocale
        let scopeKey = destination?.hashValue
        let entry = scene != .background && entryCue?.scope.matches(scopeKey) == true ? entryCue?.date : nil
        let pulse = [entry, lastPulse].compactMap { $0 }.max()
        PreviewProtocolLineSurface(text: HapticL10n.raw(text,locale:appLocale), style: textStyle, weight: weight, ink: ink, accent: appThemePalette.accent,
                                   typeSize: typeSize, scheme: scheme, pulse: pulse,
                                   enabled: !reduceMotion)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onReceive(channel?.events(for: scopeKey) ?? AppPageSongMotionChannel.empty) { cue in
                guard !reduceMotion, scene == .active,
                      cue.scope.matches(scopeKey),
                      lastPulse.map({ cue.date > $0 }) ?? true else { return }
                lastPulse = cue.date
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(HapticL10n.raw(text,locale:appLocale)))
    }
}

private struct PreviewProtocolLineSurface: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    let weight: UIFont.Weight
    let ink: PreviewProtocolLineText.Ink
    let accent: Color
    let typeSize: DynamicTypeSize
    let scheme: ColorScheme
    let pulse: Date?
    let enabled: Bool

    func makeUIView(context: Context) -> PreviewProtocolLinesHost {
        let host = PreviewProtocolLinesHost()
        configure(host)
        return host
    }
    func updateUIView(_ view: PreviewProtocolLinesHost, context: Context) { configure(view) }
    private func configure(_ view: PreviewProtocolLinesHost) {
        view.configure(text: text, style: style, weight: weight, ink: ink, accent: accent, typeSize: typeSize,
                       scheme: scheme, pulse: pulse, enabled: enabled)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PreviewProtocolLinesHost, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 1 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }
    static func dismantleUIView(_ view: PreviewProtocolLinesHost, coordinator: ()) { view.stop() }
}

@MainActor private final class PreviewProtocolLinesHost: UIView {
    private var text = ""
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private var color = UIColor.label
    private var labels: [UILabel] = []
    private var measuredWidth: CGFloat = -1
    private var measuredLines: [String] = []
    private var laidOutWidth: CGFloat = -1
    private var lastPulse: Date?
    private var pending: Date?
    private var enabled = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { nil }

    func configure(text: String, style: UIFont.TextStyle, weight: UIFont.Weight,
                   ink: PreviewProtocolLineText.Ink, accent: Color, typeSize: DynamicTypeSize,
                   scheme: ColorScheme, pulse: Date?, enabled: Bool) {
        let size = UIFont.preferredFont(forTextStyle: style).pointSize
        let nextFont = UIFont.systemFont(ofSize: size, weight: weight)
        let tint = ink.color(accent: accent).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
        if color != tint {
            color = tint
            for label in labels { label.textColor = tint }
        }
        if self.text != text || font != nextFont {
            self.text = text; font = nextFont
            measuredWidth = -1; laidOutWidth = -1
            invalidateIntrinsicContentSize(); setNeedsLayout()
        }
        self.enabled = enabled
        guard enabled else { pending = nil; stop(); return }
        if let pulse, lastPulse.map({ pulse > $0 }) ?? true {
            lastPulse = pulse
            pending = pulse
            if laidOutWidth == bounds.width, !labels.isEmpty { animateIfVisible() }
            else { setNeedsLayout() }
        }
    }

    private func lines(for width: CGFloat) -> [String] {
        if measuredWidth == width { return measuredLines }
        let ns = text as NSString
        guard ns.length > 0, width > 1 else { return [] }
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed as CFAttributedString)
        var result: [String] = []
        var start = 0
        while start < ns.length {
            let suggested = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            let n = max(1, min(ns.length - start, suggested > 0 ? suggested : ns.rangeOfComposedCharacterSequence(at: start).length))
            let range = NSRange(location: start, length: n)
            result.append(ns.substring(with: range).trimmingCharacters(in: .newlines))
            start += n
        }
        measuredWidth = width; measuredLines = result
        return result
    }

    private var lineHeight: CGFloat { ceil(font.lineHeight) + 6 }
    func height(for width: CGFloat) -> CGFloat { CGFloat(lines(for: width).count) * lineHeight }
    override var intrinsicContentSize: CGSize {
        .init(width: UIView.noIntrinsicMetric, height: height(for: max(1, bounds.width)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        if laidOutWidth != bounds.width {
            stop()
            let rows = lines(for: bounds.width)
            while labels.count < rows.count {
                let l = UILabel()
                l.isUserInteractionEnabled = false
                l.isAccessibilityElement = false
                l.numberOfLines = 1
                l.lineBreakMode = .byClipping
                l.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
                addSubview(l); labels.append(l)
            }
            while labels.count > rows.count { labels.removeLast().removeFromSuperview() }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for (index, row) in rows.enumerated() {
                let l = labels[index]
                l.text = row; l.font = font; l.textColor = color
                let glyphWidth = min(bounds.width, ceil((row as NSString).size(withAttributes: [.font: font]).width) + 1)
                l.bounds = CGRect(x: 0, y: 0, width: glyphWidth, height: lineHeight)
                l.layer.position = CGPoint(x: 0, y: CGFloat(index) * lineHeight + lineHeight / 2)
                l.layer.transform = CATransform3DIdentity
            }
            CATransaction.commit()
            laidOutWidth = bounds.width
        }
        animateIfVisible()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { pending = nil; stop() }
        else { setNeedsLayout() }
    }

    private func animateIfVisible() {
        guard enabled, let date = pending, let window else { return }
        pending = nil
        let age = max(0, Date().timeIntervalSince(date))
        guard age < 0.32 else { return }
        var visible = window.bounds
        var ancestor: UIView? = self
        while let v = ancestor {
            if v.isHidden || v.alpha < 0.01 { return }
            if v is UIScrollView { visible = visible.intersection(v.convert(v.bounds, to: window)) }
            ancestor = v.superview
        }
        let duration = AppTabMotionTiming.duration
        for (index,l) in labels.enumerated() where visible.intersects(l.convert(l.bounds, to: window)) {
            // Bottom-label dip and +17% rebound. Each visual line reaches
            // its peak at a slightly different phase, with a shared end time.
            let offset = min(0.066, Double(index) * 0.018)
            func times(_ base: [Double]) -> [NSNumber] {
                base.map { NSNumber(value: ($0 + offset * sin(.pi * $0 / duration)) / duration) }
            }
            let prior = l.layer.animation(forKey: "preview.protocol.line") != nil ? l.layer.presentation()?.transform : nil
            let remaining=duration-age
            func animation(_ key: String, _ values: [Double], _ base: [Double], from: Double?) -> CAKeyframeAnimation {
                let a = CAKeyframeAnimation(keyPath: key)
                let absolute = times(base).map { $0.doubleValue*duration }
                if let from, let first=absolute.firstIndex(where:{ $0>=age+min(0.105,remaining*0.55) }) {
                    a.values = [from]+Array(values[first...])
                    a.keyTimes = [NSNumber(value:0)]+absolute[first...].map {
                        NSNumber(value:min(1,max(0,($0-age)/remaining)))
                    }
                    a.duration=remaining
                } else {
                    a.values=values; a.keyTimes=times(base); a.duration=duration
                }
                a.timingFunctions = Array(repeating: CAMediaTimingFunction(controlPoints: 1.0/3, 0, 2.0/3, 1), count: (a.values?.count ?? 2)-1)
                a.calculationMode = .linear
                return a
            }
            let group = CAAnimationGroup()
            group.duration = prior == nil ? duration : remaining
            group.animations = [
                animation("transform.scale.x", [1,1,0.90,min(1.17,max(1,Double(bounds.width / max(1,l.bounds.width)))),0.97,1,1], [0,0.07,0.22,0.415,0.55,0.70,0.77], from:prior.map { Double($0.m11) }),
                animation("transform.scale.y", [1,1,0.90,1.10,0.98,1,1], [0,0.07,0.22,0.415,0.55,0.70,0.77], from:prior.map { Double($0.m22) }),
                animation("transform.translation.y",[0,0,0.95,-0.85,0.4,-0.1,0],[0,0.07,0.22,0.415,0.55,0.69,0.77], from:prior.map { Double($0.m42) })
            ]
            group.beginTime = l.layer.convertTime(CACurrentMediaTime()-(prior == nil ? age:0), from: nil)
            l.layer.add(group, forKey: "preview.protocol.line")
        }
    }

    func stop() {
        for l in labels { l.layer.removeAnimation(forKey: "preview.protocol.line") }
    }
}
