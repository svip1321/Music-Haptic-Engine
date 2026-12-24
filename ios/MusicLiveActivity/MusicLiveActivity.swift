import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MusicLiveActivityBundle: WidgetBundle {
    var body: some Widget { MusicLiveActivityWidget() }
}

struct MusicLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MusicLiveStatusAttributes.self) { context in
            HStack(spacing: 13) {
                glyph(context.state, size: 28)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title(context.state)).font(.headline)
                    if let line = subtitle(context.state) {
                        Text(line).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }
                    if let value = context.state.percent, context.state.phase == .downloading {
                        ProgressView(value: Double(value), total: 100).tint(tint(context.state))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .activityBackgroundTint(.black.opacity(0.85))
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { glyph(context.state, size: 25) }
                DynamicIslandExpandedRegion(.trailing) { trailing(context.state).font(.subheadline.monospacedDigit()) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title(context.state)).font(.headline)
                        if let line = subtitle(context.state) {
                            Text(line).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                glyph(context.state, size: 15)
            } compactTrailing: {
                trailing(context.state).font(.caption2.monospacedDigit()).lineLimit(1)
            } minimal: {
                glyph(context.state, size: 15)
            }
            .keylineTint(tint(context.state))
        }
    }

    private func title(_ state: MusicLiveStatusAttributes.ContentState) -> String {
        switch state.phase {
        case .downloading: "正在下载"
        case .downloaded: "下载完成"
        case .cancelled: "已取消下载"
        case .aligned: "歌词对齐完成"
        case .failed: "下载失败"
        case .alignmentFailed: "对齐出错"
        case .alignmentCancelled: "对齐已停止"
        case .playQueued: "已加入播放队列"
        case .alignmentQueued: "已加入对齐队列"
        }
    }

    private func subtitle(_ state: MusicLiveStatusAttributes.ContentState) -> String? {
        if let detail = state.detail { return detail }
        if state.phase == .downloading, state.remaining > 1 { return "还有 \(state.remaining) 项传输" }
        return state.detail
    }

    private func tint(_ state: MusicLiveStatusAttributes.ContentState) -> Color {
        switch state.phase {
        case .downloading, .aligned: Color(red: 1, green: 0.35, blue: 0.40)
        case .downloaded: .green
        case .playQueued, .alignmentQueued: Color(red: 1, green: 0.35, blue: 0.40)
        case .cancelled, .failed, .alignmentFailed, .alignmentCancelled: .gray
        }
    }

    @ViewBuilder private func trailing(_ state: MusicLiveStatusAttributes.ContentState) -> some View {
        if state.phase == .downloading, state.detail != nil {
            Text("已加入")
        } else if state.phase == .playQueued || state.phase == .alignmentQueued {
            Text("已加入")
        } else if state.phase == .downloading, let value = state.percent {
            if #available(iOSApplicationExtension 17.0, *) {
                Text("\(value)%").contentTransition(.numericText())
            } else { Text("\(value)%") }
        } else if state.phase == .cancelled || state.phase == .alignmentCancelled {
            Text("取消")
        } else if state.phase == .failed || state.phase == .alignmentFailed {
            Text("失败")
        } else if state.phase == .downloading {
            Text("下载")
        } else {
            Text("完成")
        }
    }

    @ViewBuilder private func glyph(_ state: MusicLiveStatusAttributes.ContentState, size: CGFloat) -> some View {
        ZStack {
            switch state.phase {
            case .aligned:
                // A compact three-ring completion mark. WidgetKit owns its
                // update animation; do not run a display timer in the island.
                Circle().strokeBorder(tint(state), lineWidth: 1.25)
                Circle().strokeBorder(tint(state).opacity(0.67), lineWidth: 1).padding(size * 0.18)
                Circle().strokeBorder(tint(state).opacity(0.43), lineWidth: 1).padding(size * 0.35)
            case .downloading:
                Circle().strokeBorder(tint(state).opacity(0.3), lineWidth: 1.25)
                if let value = state.percent {
                    Circle().trim(from: 0, to: Double(value) / 100)
                        .stroke(tint(state), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                        .padding(0.6).rotationEffect(.degrees(-90))
                }
                Image(systemName: "arrow.down").font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(tint(state))
            case .playQueued, .alignmentQueued:
                Image(systemName: "plus.circle.fill").resizable().scaledToFit().foregroundStyle(tint(state))
            case .downloaded, .cancelled, .failed, .alignmentFailed, .alignmentCancelled:
                Image(systemName: state.phase == .downloaded ? "checkmark.circle.fill" : (state.phase == .cancelled || state.phase == .alignmentCancelled) ? "xmark.circle" : "exclamationmark.circle")
                    .resizable().scaledToFit().foregroundStyle(tint(state))
            }
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.28), value: state.phase)
        .accessibilityHidden(true)
    }
}
