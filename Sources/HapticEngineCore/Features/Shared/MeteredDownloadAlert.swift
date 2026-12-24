import SwiftUI

/// Downloads that would run on cellular, a hotspot or Low Data Mode ask once
/// before they start. Menus cannot host an alert, so the request is published
/// here and the window roots present it, the way offline playback issues are.
struct MeteredDownloadPrompt: Identifiable {
    let id = UUID()
    let count: Int
    let constrained: Bool
    let playbackCache: Bool
    let run: (Bool) -> Void
}

/// Shown once, before the first download, to explain allowed sources and
/// the user's responsibility for downloaded content.
struct DownloadNoticePrompt: Identifiable {
    let id = UUID()
    let accept: () -> Void
}

@MainActor
final class MeteredDownloadCenter: ObservableObject {
    static let shared = MeteredDownloadCenter()
    static let noticeAcceptedKey = "downloads.customSourceNoticeAccepted"

    @Published var prompt: MeteredDownloadPrompt?
    @Published var notice: DownloadNoticePrompt?
    @Published var sourceRequest: DownloadSourceRequest?
    /// 音源优选 for the song that is playing; hosted here with the other
    /// presentations menus cannot hold.
    @Published var playbackSourceRequest: DownloadSourceRequest?

    private let defaults: UserDefaults
    private init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var hasAcceptedNotice: Bool { defaults.bool(forKey: Self.noticeAcceptedKey) }

    /// Starts the download right away, or asks first on a metered path. A bulk
    /// download that did not ask was never approved for cellular, so it waits
    /// for Wi-Fi if the device later leaves it; one song never needs approval.
    /// Custom sources are optional; the user confirms these terms once.
    func request(bulk: Bool, count: Int, network: DownloadNetworkState, playbackCache: Bool = false,
                 run: @escaping (Bool) -> Void) {
        if playbackCache {
            confirmNetwork(bulk: bulk, count: count, network: network, playbackCache: true, run: run)
            return
        }
        guard hasAcceptedNotice else {
            notice = DownloadNoticePrompt { [weak self] in
                guard let self else { return }
                self.defaults.set(true, forKey: Self.noticeAcceptedKey)
                self.request(bulk: bulk, count: count, network: network, run: run)
            }
            return
        }
        confirmNetwork(bulk: bulk, count: count, network: network, run: run)
    }

    /// One song: opens automatic and optional custom-source choices.
    /// It uses the same download notice as starting directly.
    func chooseSource(for track: Track) {
        guard hasAcceptedNotice else {
            notice = DownloadNoticePrompt { [weak self] in
                guard let self else { return }
                self.defaults.set(true, forKey: Self.noticeAcceptedKey)
                self.chooseSource(for: track)
            }
            return
        }
        sourceRequest = DownloadSourceRequest(track: track)
    }

    /// Confirm metered bulk use after the download notice has been accepted.
    func confirmNetwork(bulk: Bool, count: Int, network: DownloadNetworkState, playbackCache: Bool = false,
                        run: @escaping (Bool) -> Void) {
        guard network.needsMeteredConfirmation(bulk: bulk) else { run(!bulk); return }
        prompt = MeteredDownloadPrompt(count: count, constrained: network.constrained, playbackCache: playbackCache, run: run)
    }
}

struct MeteredDownloadAlert: ViewModifier {
    @ObservedObject var center = MeteredDownloadCenter.shared
    var enabled = true

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { enabled && center.prompt != nil && center.notice == nil }, set: {
                if enabled && !$0 { center.prompt = nil }
            }), presenting: enabled ? center.prompt : nil) { prompt in
                Button(prompt.playbackCache ? "继续缓存" : "继续下载") { center.prompt = nil; prompt.run(true) }
                Button("等待 Wi-Fi") { center.prompt = nil; prompt.run(false) }
                Button("取消", role: .cancel) { center.prompt = nil }
            } message: { prompt in
                Text(prompt.playbackCache ? "缓存 \(prompt.count) 首歌曲可能消耗较多流量" : "下载 \(prompt.count) 首歌曲可能消耗较多流量")
            }
            // A sibling host, so the two alerts never compete for one view.
            .background(Color.clear.alert("下载说明", isPresented: Binding(get: { enabled && center.notice != nil }, set: {
                if enabled && !$0 { center.notice = nil }
            }), presenting: enabled ? center.notice : nil) { notice in
                Button("同意并下载") {
                    center.notice = nil
                    // Let this alert close before a metered prompt may open.
                    DispatchQueue.main.async { notice.accept() }
                }
                Button("取消", role: .cancel) { center.notice = nil }
            } message: { _ in
                Text(DownloadNotice.text)
            })
            .sheet(item: Binding(get: { enabled ? center.sourceRequest : nil }, set: {
                if enabled, $0 == nil { center.sourceRequest = nil }
            })) { request in
                DownloadSourcePicker(track: request.track)
            }
            .background(Color.clear.sheet(item: Binding(get: { enabled ? center.playbackSourceRequest : nil }, set: {
                if enabled, $0 == nil { center.playbackSourceRequest = nil }
            })) { request in
                PlaybackSourcePicker(track: request.track)
                    .environmentObject(PlayerService.shared)
            })
    }

    private var title: String {
        center.prompt?.constrained == true
            ? HapticL10n.string( "当前已开启低数据模式")
            : HapticL10n.string( "当前正在使用蜂窝网络或个人热点")
    }
}

enum DownloadNotice {
    /// Also shown on the custom sources settings page.
    static var text: String {
        HapticL10n.string( "Music 会优先使用符合条件的完整歌曲缓存，或从当前音乐平台获取可下载的音频。你也可以主动选用已导入的自定义音源。歌曲版权归权利人所有，请按平台条款和相关法律使用，请勿擅自传播。")
    }
}


#if os(iOS)
/// Download status is event-driven, not observed via byte progress, so the rest
/// of the screen does not invalidate while a transfer is running.
@MainActor
final class DownloadCapsuleCenter: ObservableObject {
    static let shared = DownloadCapsuleCenter()

    enum Phase: Equatable {
        case downloading, complete, caching, cached, cacheFailed, downloadFailed, cancelled

        var label: LocalizedStringKey {
            switch self {
            case .downloading: "下载中…"
            case .complete: "下载完成"
            case .caching: "缓存中…"
            case .cached: "缓存完成"
            case .cacheFailed: "缓存失败"
            case .downloadFailed: "下载失败"
            case .cancelled: "已取消"
            }
        }
    }

    @Published private(set) var phase: Phase?
    private var queue: [Phase] = []
    private var shownStarts: Set<UUID> = []
    private var task: Task<Void, Never>?
    private var cachingIDs: Set<UUID> = []

    func started(_ jobID: UUID, playbackCache: Bool = false) {
        // Remember only recent starts; retries and large batches stay bounded.
        if shownStarts.count >= 128 { shownStarts.removeAll(keepingCapacity: true) }
        guard shownStarts.insert(jobID).inserted else { return }
        if playbackCache {
            if cachingIDs.count >= 128 { cachingIDs.removeAll(keepingCapacity: true) }
            cachingIDs.insert(jobID)
        }
        if #available(iOS 16.2, *), MusicLiveStatus.shared.started(jobID) { return }
        enqueue(playbackCache ? .caching : .downloading)
    }

    func completed(_ jobID: UUID, playbackCache: Bool = false) {
        shownStarts.remove(jobID)
        cachingIDs.remove(jobID)
        if #available(iOS 16.2, *), MusicLiveStatus.shared.finished(jobID) { return }
        enqueue(playbackCache ? .cached : .complete)
    }

    func failed(_ jobID: UUID, playbackCache: Bool = false, reason: String? = nil) {
        shownStarts.remove(jobID)
        cachingIDs.remove(jobID)
        if #available(iOS 16.2, *), MusicLiveStatus.shared.finished(jobID, failed: true, reason: reason) { return }
        enqueue(playbackCache ? .cacheFailed : .downloadFailed)
    }

    func cancelled(_ jobID: UUID) {
        shownStarts.remove(jobID)
        let wasCaching = cachingIDs.remove(jobID) != nil
        if wasCaching, cachingIDs.isEmpty {
            queue.removeAll { $0 == .caching }
            if phase == .caching { phase = nil }
        }
        if #available(iOS 16.2, *), MusicLiveStatus.shared.finished(jobID, cancelled: true) { return }
        enqueue(.cancelled)
    }

    private func enqueue(_ next: Phase) {
        guard UIApplication.shared.applicationState == .active else { return }
        if queue.last != next, !(queue.isEmpty && phase == next) {
            if queue.count >= 4 { queue.removeFirst() }
            queue.append(next)
        }
        guard task == nil, !queue.isEmpty else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while !self.queue.isEmpty {
                guard UIApplication.shared.applicationState == .active else { break }
                self.phase = self.queue.removeFirst()
                try? await Task.sleep(for: .milliseconds(1350))
                self.phase = nil
                try? await Task.sleep(for: .milliseconds(260))
            }
            self.queue.removeAll()
            self.task = nil
        }
    }
}

struct DownloadCapsuleOverlay: ViewModifier {
    let enabled: Bool
    @ObservedObject private var center = DownloadCapsuleCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            GeometryReader { geometry in
                // Some hosts already start under the top inset; others fill
                // it. Convert the parked position to the window's coordinates
                // so the entire capsule can start above the physical screen.
                let inset = max(0, geometry.safeAreaInsets.top) + 5
                let parkedGlobalY = max(0, geometry.frame(in: .global).minY + inset)
                let exitOffset = -(parkedGlobalY + 88)
                ZStack(alignment: .top) {
                    if enabled, scenePhase == .active, let phase = center.phase {
                        banner(phase, width: geometry.size.width)
                            .padding(.top, inset)
                            .transition(reduceMotion ? .opacity : .offset(y: exitOffset))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                // Do not clip at the safe-area edge: the capsule needs to
                // travel through the status region to reach its parked spot.
                .animation(reduceMotion ? .easeInOut(duration: 0.14) :
                    (center.phase == nil ? .easeInOut(duration: 0.23) :
                        .spring(response: 0.36, dampingFraction: 0.87)), value: center.phase)
            }
            .allowsHitTesting(false)
        }
    }

    private func banner(_ phase: DownloadCapsuleCenter.Phase, width: CGFloat) -> some View {
        HStack(spacing: 9) {
            if phase == .complete || phase == .cached {
                VerifiedDownloadBadge()
            } else {
                let failure = phase == .cacheFailed || phase == .downloadFailed
                Image(systemName: failure ? "exclamationmark.circle" : phase == .cancelled ? "xmark.circle" : "arrow.down.circle")
                    .foregroundStyle(failure ? Color.red : phase == .cancelled ? Color.secondary : Theme.accent)
            }
            Text(phase.label).foregroundStyle(.primary)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(width: min(260, max(150, (width - 30) * 0.57)))
        .compatGlass(in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
#endif
