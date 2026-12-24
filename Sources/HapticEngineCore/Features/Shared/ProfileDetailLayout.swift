import SwiftUI

/// Shared page geometry for artist and account profiles.
struct ProfileDetailLayout: DynamicProperty {
    @Environment(\.horizontalSizeClass) private var sizeClass

    var phoneLayout = PhonePageLayout()
    var isCompact: Bool { phoneLayout.isEnabled }

    var contentInset: CGFloat { phoneLayout.contentInset }
    var sectionSpacing: CGFloat { Theme.Spacing.section }
}

struct ProfileDetailPage<Content: View>: View {
    var artworkBackdropURL: String?
    var usesArtworkBackdrop: Bool
    @ViewBuilder var content: () -> Content
    private var layout = ProfileDetailLayout()
    @Environment(\.colorScheme) private var colorScheme

    init(artworkBackdropURL: String? = nil, usesArtworkBackdrop: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.artworkBackdropURL = artworkBackdropURL
        self.usesArtworkBackdrop = usesArtworkBackdrop
        self.content = content
    }

    @ViewBuilder
    var body: some View {
        let page = ScenePreservingScrollView() {
            VStack(alignment: .leading, spacing: layout.sectionSpacing) {
                content()
            }
        }
        #if os(iOS)
        if !usesArtworkBackdrop {
            // The plain Music Library root must inherit the native tab tint.
            // Even an explicit toolbar scheme matching the app's current
            // scheme switches Liquid Glass selection to monochrome.
            page.background(Theme.LikedMusic.background(colorScheme))
        } else {
            page.modifier(DetailArtworkBackground(artworkURL: artworkBackdropURL, enabled: true))
        }
        #else
        page.modifier(DetailArtworkBackground(artworkURL: artworkBackdropURL, enabled: usesArtworkBackdrop))
        #endif
    }
}

struct ProfileDetailCoverShelf<Content: View>: View {
    let itemCount: Int
    var resetKey: AnyHashable = 0
    var loading = HorizontalPageLoading()
    var circularCover = false
    @ViewBuilder var content: (Int) -> Content
    private var layout = ProfileDetailLayout()

    init(itemCount: Int, resetKey: AnyHashable = 0,
         loading: HorizontalPageLoading = .init(), circularCover: Bool = false,
         @ViewBuilder content: @escaping (Int) -> Content) {
        self.itemCount = itemCount
        self.resetKey = resetKey
        self.loading = loading
        self.circularCover = circularCover
        self.content = content
    }

    var body: some View {
        HorizontalPagingScrollView(itemCount: itemCount, resetKey: resetKey,
                                   loading: loading) { visibleCount in
            HStack(alignment: .top, spacing: Theme.Spacing.component) {
                content(visibleCount)
            }
        } placeholder: {
            HorizontalCardLoadingColumn(width: circularCover ? (layout.isCompact ? 80 : 100) : Theme.Layout.cardSize,
                                        circular: circularCover)
        }
    }
}

/// The circular artist card used by profile shelves.
struct ProfileDetailArtistCardBody: View {
    let artist: ArtistSummary
    private var layout = ProfileDetailLayout()

    init(artist: ArtistSummary) {
        self.artist = artist
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.small) {
            CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256), animated: false)
                .frame(width: layout.isCompact ? 80 : 100, height: layout.isCompact ? 80 : 100)
                .clipShape(Circle())
                .appPageElementMotion(.card)
            Text(artist.name)
                .font(Theme.Typography.cardTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .appPageCardArtistName(artist.name,style:.cardTitle)
        }
        .frame(width: layout.isCompact ? 80 : 100)
        .contentShape(Rectangle())
    }
}
