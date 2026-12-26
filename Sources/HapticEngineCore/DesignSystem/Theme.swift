import QuartzCore
import SwiftUI
import UIKit

/// Visual scheduler only. A device with 120 Hz may use that cadence; a
/// 60 Hz or power-constrained device remains free to use its native cadence.
/// No animation's elapsed-time math, playback clock or model frame rate changes.
enum AppDisplayMotion {
    static func range(maximumFPS: Int?, heavy: Bool = false,
                      thermal: ProcessInfo.ThermalState = .nominal) -> CAFrameRateRange {
        guard let maximumFPS, maximumFPS > 0 else { return .default }
        let top = Float(maximumFPS)
        let low = min(24, top)
        // Request the device's full native cadence. System ProMotion,
        // Low Power Mode and thermal protection remain in control; the app
        // no longer asks for a reduced cadence on top of those policies.
        return CAFrameRateRange(minimum:low,maximum:top,preferred:top)
    }

    @MainActor static var timelineInterval: TimeInterval? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let maximum = scene?.screen.maximumFramesPerSecond, maximum > 0 else { return nil }
        return 1 / Double(maximum)
    }
}



/// User-selected appearance tint is independent of the window's light/dark mode.
/// RGB values are sRGB. Music red exactly matches the r367 Music design tokens.
enum AppThemePalette: String, CaseIterable, Identifiable {
    case smokePurple, red, mintGreen, mistBlue, rosePink
    static let preferenceKey = "settings.appThemePalette"
    static let initial: Self = .smokePurple
    var id: String { rawValue }
    var alternateIconName: String? {
        switch self {
        case .smokePurple: nil
        case .red: "ThemeRed"
        case .mintGreen: "ThemeGreen"
        case .mistBlue: "ThemeBlue"
        case .rosePink: "ThemeRose"
        }
    }
    var title: String {
        switch self {
        case .smokePurple: "烟紫"
        case .red: "红色"
        case .mintGreen: "浅翠绿"
        case .mistBlue: "雾蓝"
        case .rosePink: "豆沙粉"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        let stored = defaults.string(forKey: preferenceKey)
        // Read the IDs from the prior release, never overwrite an explicit selection.
        if stored == "musicRed" { return .red }
        if stored == "amberOrange" { return .rosePink }
        return stored.flatMap(Self.init(rawValue:)) ?? initial
    }
    func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.preferenceKey) }

    struct RGB: Equatable {
        let r: Double, g: Double, b: Double
        init(_ hex: UInt32) {
            r = Double((hex >> 16) & 255) / 255
            g = Double((hex >> 8) & 255) / 255
            b = Double(hex & 255) / 255
        }
        init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        var color: Color { Color(red: r, green: g, blue: b) }
        func mixed(with other: RGB, fraction: Double) -> RGB {
            RGB(r + (other.r-r)*fraction, g + (other.g-g)*fraction, b + (other.b-b)*fraction)
        }
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c+0.055)/1.055,2.4) }
            return 0.2126*linear(r)+0.7152*linear(g)+0.0722*linear(b)
        }
    }

    var mainRGB: RGB {
        switch self {
        case .smokePurple: RGB(0x907DB6)
        case .red: RGB(0.925,0.286,0.286)
        case .mintGreen: RGB(0x6B9D86)
        case .mistBlue: RGB(0x7293B8)
        case .rosePink: RGB(0xC17D9E)
        }
    }
    var deepRGB: RGB {
        switch self {
        case .smokePurple: RGB(0x735F90)
        case .red: RGB(0.788,0.161,0.161)
        case .mintGreen: RGB(0x407A61)
        case .mistBlue: RGB(0x4A729F)
        case .rosePink: RGB(0x9B4E75)
        }
    }
    var paleRGB: RGB {
        switch self {
        case .smokePurple: RGB(0xC6BDD7)
        case .red: RGB(0.973,0.357,0.357)
        case .mintGreen: RGB(0xC4DCD0)
        case .mistBlue: RGB(0xC2D5E8)
        case .rosePink: RGB(0xE4B9CE)
        }
    }
    func contrast(_ first: RGB, _ second: RGB) -> Double {
        (max(first.luminance,second.luminance)+0.05)/(min(first.luminance,second.luminance)+0.05)
    }
    func textRGB(dark: Bool) -> RGB {
        if !dark { return deepRGB }
        let surface = RGB(0x252528)
        let white = RGB(0xFFFFFF)
        var candidate = mainRGB
        for step in 1...20 where contrast(candidate,surface) < 4.5 {
            candidate = mainRGB.mixed(with:white,fraction: Double(step)/20)
        }
        return candidate
    }
    func textAccent(dark: Bool) -> Color { textRGB(dark:dark).color }
    var accent: Color { mainRGB.color }
    var accentDeep: Color { deepRGB.color }
    var accentGradient: LinearGradient {
        LinearGradient(colors: [paleRGB.color, accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Keep all six band identities and their order; recolor the palette,
    /// not storage sizes or the entry flow. The approved purple tones remain.
    var storageBandRGB: [RGB] {
        if self == .smokePurple {
            return [RGB(0x4B4065),mainRGB,RGB(0xDED3EC),deepRGB,RGB(0xBEABD9),RGB(0xA8A5B7)]
        }
        let white = RGB(0xFFFFFF)
        return [deepRGB.mixed(with: RGB(0x14141A), fraction:0.30), mainRGB,
                mainRGB.mixed(with:white,fraction:0.72),deepRGB,
                mainRGB.mixed(with:white,fraction:0.42),
                mainRGB.mixed(with:RGB(0xAEAFB5),fraction:0.70)]
    }
    var storageBandColors: [Color] { storageBandRGB.map(\.color) }


}
/// Only ask the public API to switch among bundled Icon Composer variants.
/// UI recoloring is synchronous; the OS owns the Home Screen icon transition.
@MainActor
final class AppThemeIconSynchronizer {
    static let shared = AppThemeIconSynchronizer()
    private var pending: AppThemePalette?
    private var changing = false
    private var lastFailure: AppThemePalette?
    private var scheduled = false

    func request(_ palette: AppThemePalette, explicit: Bool = false) {
        pending = palette
        if explicit { lastFailure = nil }
        schedule()
    }
    func resumePending() {
        if pending != nil {schedule()}
    }

    private func schedule() {
        guard !scheduled, !changing else { return }
        scheduled = true
        // Allow the native colour menu to dismiss without blocking the tap.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.reconcile()
        }
    }
    private func reconcile() {
        let app = UIApplication.shared
        guard app.applicationState == .active, app.supportsAlternateIcons,
              !changing, let palette = pending, lastFailure != palette else { return }
        if app.alternateIconName == palette.alternateIconName { pending = nil; return }
        changing = true
        app.setAlternateIconName(palette.alternateIconName) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.changing = false
                if error != nil { self.lastFailure = palette }
                else if self.pending == palette { self.pending = nil }
                if self.pending != nil, self.pending != palette { self.schedule() }
            }
        }
    }
}

private struct AppThemePaletteKey: EnvironmentKey {
    static let defaultValue: AppThemePalette = .initial
}
extension EnvironmentValues {
    var appThemePalette: AppThemePalette {
        get { self[AppThemePaletteKey.self] }
        set { self[AppThemePaletteKey.self] = newValue }
    }
}

/// Design tokens: color, radius, spacing, layout metrics.
enum Theme {
    /// Smoke lavender sampled from the approved storage-bar preview.
    static let accent = AppThemePalette.initial.accent
    static let accentDeep = AppThemePalette.initial.accentDeep

    /// Shared translucent surface for the iPad navigation and playback bars.
    static let barMaterial: Material = .regular

    enum LikedMusic {
        static func background(_ scheme: ColorScheme) -> Color {
            return Color(uiColor: .systemBackground)
        }
        static func groupedBackground(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(white: 0.063) : Color(red: 0.95, green: 0.95, blue: 0.965)
        }
        static func surface(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 0.106, green: 0.106, blue: 0.118) : .white
        }
        static func selection(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 0.15, green: 0.12, blue: 0.20) : Color(red: 0.95, green: 0.93, blue: 0.98)
        }
        static func accent(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 0.78, green: 0.73, blue: 0.89) : Theme.accentDeep
        }
        static let cover = Color(red: 0.43, green: 0.43, blue: 0.45)
    }

    static let accentGradient = LinearGradient(
        colors: [Color(red: 198.0/255, green: 189.0/255, blue: 215.0/255), accentDeep],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    enum Radius {
        static let badge: CGFloat = 4
        static let small: CGFloat = 6
        static let standard: CGFloat = 8
        static let large: CGFloat = 12
        /// Playlist and album covers, matching the home radar cards.
        static let cover: CGFloat = 22
        static let panel: CGFloat = 20
    }

    /// Shared spacing rhythm. Safe-area clearance and optical corrections live
    /// with their owning component rather than being rounded to this scale.
    enum Spacing {
        static let micro: CGFloat = 2
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let control: CGFloat = 12
        static let component: CGFloat = 16
        /// Space within a composed component, independent of page section rhythm.
        static let group: CGFloat = 24
        static let phonePage: CGFloat = 20
        static let page: CGFloat = 24
        static let section: CGFloat = 20
        static let largeSection: CGFloat = 24
        static let discoverySection: CGFloat = 32
    }

    /// iOS follows Dynamic Type; desktop keeps a denser reading rhythm.
    /// Symbol sizes and lyric typography are intentionally separate roles.
    enum Typography {
        static let pageTitle: Font = .largeTitle.bold()
        static let sectionTitle: Font = .title2.weight(.semibold)
        static let detailTitle: Font = .title2.bold()
        static let cardTitle: Font = .headline
        static let body: Font = .body
        static let trackTitle: Font = .body.weight(.medium)
        static let secondary: Font = .subheadline
        static let caption: Font = .footnote
        static let badge: Font = .caption2.weight(.medium)
    }

    enum Layout {
        static var contentInset: CGFloat {
            UIDevice.current.userInterfaceIdiom == .phone ? Spacing.phonePage : Spacing.page
        }
        static let dividedColumnSpacing: CGFloat = 32
        static let emptyStateInset: CGFloat = 40
        static let controlHeight: CGFloat = 44
        static let detailActionHeight: CGFloat = 56
        static let trackRowHeight: CGFloat = 64
        static let trackArtworkSize: CGFloat = 48
        /// Home song shelves pack their rows closer than library lists.
        static let denseTrackRowHeight: CGFloat = 56
        static let denseTrackArtworkSize: CGFloat = 44
        static let trackRowHorizontalInset = Spacing.control
        /// Align row content, including its internal inset, to the page edge.
        static var trackListInset: CGFloat { contentInset - trackRowHorizontalInset }
        /// Every horizontal song shelf uses one column width on Mac, iPad and iPhone:
        /// the width of a 393pt-wide iPhone's column (393 − 2×8 − 20pt peek).
        static let songShelfColumnWidth: CGFloat = 357
        /// Narrow windows shrink the column so it, and the next column's peek, still fit.
        static func songShelfColumnWidth(available: CGFloat, peek: CGFloat) -> CGFloat {
            max(1, min(songShelfColumnWidth, available - peek))
        }
        /// Cover cards everywhere match the home radar cards.
        static let cardSize: CGFloat = 178
        /// Row height for a shelf of cover cards: artwork, then up to two lines
        /// of title and one of subtitle.
        static let coverShelfHeight: CGFloat = cardSize + 96
        static let sidebarWidth: CGFloat = 332
        static let playerBarHeight: CGFloat = 64
        static let playerBarHorizontalMargin: CGFloat = 16
        static let playerBarProgressMinimumWidth: CGFloat = 720
        /// Gap between the floating player bar and the window's bottom edge.
        /// Must match the bar's own `.padding(.bottom,)` in PlayerBar.
        static let playerBarBottomMargin: CGFloat = 10
        /// Bottom inset pages need so scrolled content clears the floating bar.
        static var playerChromeClearance: CGFloat { playerBarHeight + playerBarBottomMargin }
        /// Extra breathing margin for scrollable content clearing chrome.
        static let scrollBreathingMargin: CGFloat = 8

        /// Shared dimensions for the floating iPad playback surface.
        static let iPadPlayerBarHeight = playerBarHeight
        static let iPadPlayerBarHorizontalMargin = playerBarHorizontalMargin
        static let iPadPlayerBarBottomMargin = playerBarBottomMargin
        static let iPadChromeCornerRadius: CGFloat = 26
        static var iPadPlayerChromeClearance: CGFloat {
            iPadPlayerBarHeight + iPadPlayerBarBottomMargin
        }


        enum FloatingChrome {
            /// Total height of GlassTabBar: 56pt content + 2 * 4pt inset.
            static let tabBarHeight: CGFloat = 64
            /// Total height of legacy mini player bar: 44pt button + 2 * 4pt vertical padding.
            static let miniPlayerHeight: CGFloat = 52
            static let horizontalMargin: CGFloat = 12
            /// Spacing between mini player and tab bar in customTabInterface.
            static let barSpacing: CGFloat = 8
            /// Bottom padding under the tab bar.
            static let bottomMargin: CGFloat = 6
            /// Breathing margin ensuring content clears above the floating bars.
            static let extraPadding: CGFloat = 12

            /// Clearance needed when only the tab bar is visible.
            static var tabBarClearance: CGFloat {
                tabBarHeight + bottomMargin + extraPadding
            }

            /// Clearance needed when both mini player and tab bar are visible.
            static var fullChromeClearance: CGFloat {
                miniPlayerHeight + barSpacing + tabBarHeight + bottomMargin + extraPadding
            }
        }
        static let minWindowHeight: CGFloat = 640
        static let defaultWindowWidth: CGFloat = 1200
        static let defaultWindowHeight: CGFloat = 780
    }
}

/// Motion tokens (mirrors kaset's `AppAnimation`).
enum AppAnimation {
    static let quick = Animation.easeOut(duration: 0.15)
    static let standard = Animation.easeInOut(duration: 0.25)
    static let smooth = Animation.easeInOut(duration: 0.35)
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.7)
    static let bouncy = Animation.spring(response: 0.4, dampingFraction: 0.6)
    static let snappy = Animation.spring(response: 0.25, dampingFraction: 0.8)

    /// 左右推入：iPhone 底栏、横屏快捷栏与 Cover Flow 换行共用同一时长和曲线，
    /// SwiftUI 位移、`CATransition` 推入与 Core Animation 换行因此步调一致。
    enum PageSlide {
        static let duration: Double = 0.38
        static var animation: Animation { .timingCurve(0.32, 0.72, 0, 1, duration: duration) }
        static var timing: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1) }
    }

    static let staggerDelay = 0.04
    static let maxStaggerDelay = 0.4

    static func stagger(for index: Int) -> Double {
        min(Double(index) * staggerDelay, maxStaggerDelay)
    }
}

extension View {
    /// `scrollClipDisabled` is iOS 17 / macOS 14; older systems clip normally.
    @ViewBuilder
    func compatScrollClipDisabled() -> some View {
        if #available(iOS 17.0, macOS 14.0, *) { scrollClipDisabled() } else { self }
    }

    /// Hides the toolbar background; `toolbarBackgroundVisibility` is
    /// macOS 15+/iOS 18+, so iOS 17 falls back to `toolbarBackground`.
    @ViewBuilder
    func compatHiddenToolbarBackground() -> some View {
        if #available(iOS 18.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .automatic)
        } else {
            toolbarBackground(.hidden, for: .navigationBar)
        }
    }

    /// Native glass on new systems, with the same fallback recipe across devices.
    func compatGlass(interactive: Bool = false, in shape: some Shape) -> some View {
        modifier(CompatibleGlassSurface(shape: shape, interactive: interactive))
    }
}

private struct CompatibleGlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Platform.windowBackgroundColor, in: shape)
        } else {
            nativeOrLegacy(content)
        }
    }

    @ViewBuilder
    private func nativeOrLegacy(_ content: Content) -> some View {
        #if compiler(<6.2)
        content.modifier(LegacyGlassSurface(shape: shape, interactive: interactive))
        #elseif os(macOS)
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.modifier(LegacyGlassSurface(shape: shape, interactive: interactive))
        }
        #elseif os(iOS)
        if #available(iOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.modifier(LegacyGlassSurface(shape: shape, interactive: interactive))
        }
        #else
        content.modifier(LegacyGlassSurface(shape: shape, interactive: interactive))
        #endif
    }
}
