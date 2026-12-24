import SwiftUI
import Combine

/// FM only draws the current track, active FM mode and transport state.
/// Progress, lyrics and other service publications do not redraw its large
/// blurred background and artwork during a press.
@MainActor
private final class FMDisplayState:ObservableObject {
    struct Snapshot:Equatable {
        let track:Track?
        let fm:Bool
        let playing:Bool
        let loading:Bool
    }
    @Published private(set) var snapshot:Snapshot
    private var subscription:AnyCancellable?
    private var queued=false
    init() {
        snapshot=Self.read(PlayerService.shared)
        subscription=PlayerService.shared.objectWillChange.sink { [weak self] _ in
            guard let self,!self.queued else{return}
            self.queued=true
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                self.queued=false
                let next=Self.read(PlayerService.shared)
                if self.snapshot != next {self.snapshot=next}
            }
        }
    }
    private static func read(_ player:PlayerService)->Snapshot {
        let fm=player.isFMMode
        return .init(track:fm ? player.currentTrack:nil,fm:fm,
                     playing:fm && player.isPlaying,loading:fm && player.showsPlaybackLoading)
    }
}

/// 私人漫游 — immersive personal FM page.
struct FMView: View {
    private let player=PlayerService.shared
    @StateObject private var display=FMDisplayState()
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin
    @Environment(\.colorScheme) private var colorScheme

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        ZStack {
            backdrop
            if account.hasAuthCookie {
                content
            } else {
                loginPrompt
            }
        }
        .navigationTitle("漫游")
        .compatHiddenToolbarBackground()
    }

    private var track: Track? {
        display.snapshot.track
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            Platform.windowBackgroundColor
            if let cover = track?.album.picUrl?.resizedImageURL(384) {
                CachedAsyncImage(url: cover)
                    .scaledToFill()
                    .blur(radius: 80)
                    .opacity(colorScheme == .dark ? 0.45 : 0.3)
                    .saturation(1.4)
            }
            LinearGradient(
                colors: [.clear, Platform.windowBackgroundColor.opacity(0.6)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(AppAnimation.smooth, value: track?.id)
    }

    // MARK: - Content

    private var content: some View {
        GeometryReader { geo in
            let maxDim: CGFloat = isPhone ? 240 : 300
            let coverDimension = max(110, min(maxDim, min(geo.size.width - 48, geo.size.height * 0.38)))
            let spacing: CGFloat = isPhone && geo.size.height < 520 ? Theme.Spacing.control : Theme.Spacing.section

            VStack(spacing: spacing) {
                Spacer()

                ZStack {
                    if let cover = track?.album.picUrl?.resizedImageURL(768) {
                        CachedAsyncImage(url: cover)
                            .frame(width: coverDimension, height: coverDimension)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
                    } else {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.quaternary.opacity(0.4))
                            .frame(width: coverDimension, height: coverDimension)
                            .overlay(
                                Image(systemName: "wave.3.right.circle")
                                    .font(
                                        .system(
                                            size: max(32, coverDimension * 0.25),
                                            weight: .light
                                        )
                                    )
                                    .foregroundStyle(.tertiary)
                            )
                    }
                }
                .scaleEffect(display.snapshot.playing ? 1 : 0.94)
                .animation(AppAnimation.bouncy, value: display.snapshot.playing)
                .appPageElementMotion(.card)

                VStack(spacing: Theme.Spacing.small) {
                    HStack(spacing: Theme.Spacing.small) {
                        Text(track?.name ?? HapticL10n.string( "私人漫游"))
                            .font(isPhone && geo.size.height < 520 ? Theme.Typography.cardTitle : Theme.Typography.detailTitle)
                            .lineLimit(1)
                        if track?.fee == 1 {
                            VIPBadge()
                        }
                    }
                    .appPageNativePairLine(0,key:"fm:\(track?.name ?? ""):\(track?.fee ?? 0):\(geo.size.height < 520)",leading:true)
                    Text(track?.artistNames ?? HapticL10n.string( "根据你的口味漫游好音乐"))
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .appPageNativePairLine(1,key:"fm-artist:\(track?.artistNames ?? "")")
                }
                .appPageElementMotion(.rowText, pairedText: true)
                .frame(maxWidth: 420)

                if display.snapshot.fm {
                    controls
                } else {
                    Button {
                        player.startFM()
                    } label: {
                        Label("开始漫游", systemImage: "wave.3.right")
                            .font(Theme.Typography.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, Theme.Spacing.page)
                            .padding(.vertical, Theme.Spacing.control)
                            .background(Theme.accentGradient, in: Capsule())
                            .shadow(color: Theme.accent.opacity(0.35), radius: 10, y: 3)
                    }
                    .buttonStyle(.pressable).appPageControlMotion()
                }

                Spacer()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.Spacing.group) {
            Button {
                player.fmTrash()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
                    .appPageNativeControlMotion("fm-trash")
            }
            .buttonStyle(.pressable)
            .help("不喜欢，换一首")

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Theme.accentGradient)
                        .frame(width: 64, height: 64)
                        .shadow(color: Theme.accent.opacity(0.4), radius: 12, y: 4)
                    if display.snapshot.loading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: display.snapshot.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                            .modifier(PlayerSymbolTransition(symbol: display.snapshot.playing ? "pause.fill" : "play.fill"))
                    }
                }
            }
            .buttonStyle(.pressable).appPageControlMotion()

            Button {
                player.fmNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
                    .appPageNativeControlMotion("fm-next")
            }
            .buttonStyle(.pressable)
            .help("下一首")

            if let track {
                LikeButton(trackID: track.id, size: 16)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
            }
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: Theme.Spacing.component) {
            Image(systemName: "wave.3.right.circle")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tertiary)
            Text("登录后开启私人漫游")
                .font(Theme.Typography.cardTitle)
            Text("网易云会根据你的听歌口味推荐音乐")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
            Button("登录") { openLogin() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent).appPageControlMotion()
        }
    }
}
