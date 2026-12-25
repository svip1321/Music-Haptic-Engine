import SwiftUI

private struct MusicLibraryContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = .infinity
}

extension EnvironmentValues {
    var musicLibraryContentWidth: CGFloat {
        get { self[MusicLibraryContentWidthKey.self] }
        set { self[MusicLibraryContentWidthKey.self] = newValue }
    }
}
