import SwiftUI

struct OfflinePlaybackAlert: ViewModifier {
    let player: PlayerService
    @State private var issue: OfflinePlaybackIssue?
    let onDownloads: () -> Void
    var enabled = true

    init(player: PlayerService, onDownloads: @escaping () -> Void, enabled: Bool = true) {
        self.player = player
        self.onDownloads = onDownloads
        self.enabled = enabled
        _issue = State(initialValue: player.offlineIssue)
    }

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { enabled && issue != nil }, set: {
            if enabled && !$0 { player.offlineIssue = nil }
        }), presenting: enabled ? issue : nil) { issue in
            if issue.kind == .missingTrack {
                Button("播放下一首离线歌曲") { player.playNextAvailableOffline() }
            }
            Button("查看已下载") { player.offlineIssue = nil; onDownloads() }
            Button("取消", role: .cancel) { player.offlineIssue = nil }
        } message: { issue in
            if let name = issue.trackName {
                Text("《\(name)》尚未下载。连接网络后可重试，或播放队列里已下载的歌曲。")
            } else {
                Text("当前队列没有可离线播放的歌曲。连接网络后可继续，或前往已下载查看其他歌曲。")
            }
        }
        .onReceive(player.$offlineIssue) { next in
            guard issue?.id != next?.id else { return }
            issue = next
        }
    }

    private var title: String {
        issue?.kind == .emptyQueue ? HapticL10n.string( "暂无离线歌曲") : HapticL10n.string( "歌曲暂不可离线播放")
    }
}
