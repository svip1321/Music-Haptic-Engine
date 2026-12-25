import SwiftUI

struct MusicPointModeRows: View {
    @Environment(\.appThemePalette) private var appThemePalette
    @Binding var mode: MusicHapticMode
    let bedEnabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.locale) private var appLocale
    private var label: String {
        switch mode {
        case .fullMix: "混响模式"
        case .vocal: "仅人声"
        case .accompaniment: "仅伴奏"
        case .bedOnly: bedEnabled ? "仅律动触感" : "已关闭"
        }
    }

    var body: some View {
        HStack {
            Text("音乐触感模式").hapticSettingsInk()
            Spacer()
            ZStack(alignment: .trailing) {
                Text(verbatim:HapticL10n.raw(label,locale:appLocale))
                    .foregroundStyle(isEnabled ? appThemePalette.accent : Color.secondary.opacity(0.5))
                    .hapticSettingsInk(.button)
                    .id(label)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 8)),
                        removal: .opacity.combined(with: .offset(x: -6))))
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: label)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("musicReactiveHapticsMode")
        Toggle(isOn: Binding(get: { mode.vocalPoints }, set: {
            mode = MusicHapticMode(vocal: $0, accompaniment: mode.accompanimentPoints)
        })) { Text("人声触觉").hapticSettingsInk() }
        .accessibilityIdentifier("musicVocalPointHaptics")
        Toggle(isOn: Binding(get: { mode.accompanimentPoints }, set: {
            mode = MusicHapticMode(vocal: mode.vocalPoints, accompaniment: $0)
        })) { Text("伴奏触觉").hapticSettingsInk() }
        .accessibilityIdentifier("musicAccompanimentPointHaptics")
    }
}
