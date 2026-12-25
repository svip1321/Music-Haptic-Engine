import SwiftUI

/// Read-only local recording quality badge; no account or network query.
struct NowPlayingQualityControl: View {
    @EnvironmentObject private var player: PlayerService
    private var badgeQuality: AudioQuality? {
        if case .quality(let level) = player.audioQualityBadgeState { return AudioQuality(rawValue: level) }
        return player.servedQuality.flatMap(AudioQuality.init(rawValue:))
    }
    private var title: String {
        badgeQuality.map { AudioQualityOption.unifiedTitle(quality: $0) } ?? ""
    }
    var body: some View {
        if !title.isEmpty {
            HStack(spacing: 4) {
                if let badgeQuality,
                          [AudioQuality.lossless, .hires, .jyeffect, .sky, .jymaster].contains(badgeQuality) {
                    QualityWaveMark()
                        .stroke(style: StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round))
                        .frame(width: 15, height: 11)
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.70))
            .padding(.horizontal, 7)
            .frame(height: 21)
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())

            .accessibilityLabel("当前音质")
            .accessibilityValue(title)
            .accessibilityIdentifier("nowPlayingAudioQuality")
        }
    }
}
/// Three flowing strokes identify lossless/high-resolution audio without a
/// disclosure arrow. The mark remains crisp at the compact badge size.
private struct QualityWaveMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width = rect.width * 0.72
        for wave in 0..<3 {
            let offset = CGFloat(wave) * rect.width * 0.14
            for step in 0...32 {
                let t = CGFloat(step) / 32
                let point = CGPoint(
                    x: rect.minX + offset + width * t,
                    y: rect.midY - sin(t * .pi * 2) * rect.height * 0.38
                )
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        return path
    }
}
