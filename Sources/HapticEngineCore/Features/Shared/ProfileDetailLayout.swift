import SwiftUI

struct ProfileDetailPage<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ScenePreservingScrollView() {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) { content() }
        }
        .background(Theme.LikedMusic.background(colorScheme))
    }
}
