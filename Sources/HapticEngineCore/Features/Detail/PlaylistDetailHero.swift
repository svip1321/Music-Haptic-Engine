// Adapted from MeloX's PlaylistDetailContent.swift at
// 9c2f87b57b54ddbab76a4a53736f4840719a0947 (GPL-3.0-only).
// Copyright MeloX contributors. See ThirdPartyNotices/MeloX.md.
import SwiftUI

enum InPageSearchPolicy {
    static var isEnabled: Bool {
        #if os(iOS)
        false
        #else
        true
        #endif
    }
}

/// Shared collection header: search above the hero on both iPhone and iPad.
struct PlaylistHeader<Actions: View>: View {
    var phoneLayout = PhonePageLayout()
    private var usesWideDetailHeader: Bool { !phoneLayout.isEnabled }
    let artworkURL: String?
    let title: String
    let subtitle: String
    let avatarURL: String?
    let metadataText: String
    @Binding var filter: String
    @Binding var searchFocused: Bool
    var searchPlaceholder: String = HapticL10n.string( "在歌单中搜索")
    var isLoading = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        Group {
            if usesWideDetailHeader {
                IPadDetailHeader(artworkURL: artworkURL, title: title,
                                     subtitle: subtitle, avatarURL: avatarURL,
                                     metadataText: metadataText, searchText: InPageSearchPolicy.isEnabled ? $filter : nil,
                                     searchFocused: InPageSearchPolicy.isEnabled ? $searchFocused : nil, searchPlaceholder: searchPlaceholder,
                                     isLoading: isLoading, actions: actions)
            } else {
                VStack(spacing: 0) {
                    // Search is static page chrome. Keep its actual geometry rather
                    // than presenting it as the first, cover-like skeleton block.
                    if InPageSearchPolicy.isEnabled {
                        PlaylistSearchBar(text: $filter, isFocused: $searchFocused, placeholder: searchPlaceholder)
                            .disabled(isLoading)
                            .padding(.horizontal, phoneLayout.contentInset)
                            .padding(.top, Theme.Spacing.small)
                    }

                    PlaylistDetailHero(artworkURL: artworkURL, title: title,
                                           subtitle: subtitle, avatarURL: avatarURL,
                                           metadataText: metadataText, isLoading: isLoading,
                                           bottomPadding: 0, actions: actions)
                }
            }
        }
        // The page's stack spacing and the song panel's own inset already separate
        // the header from its rows; pull the rows closer to the actions.
        .padding(.bottom, -Theme.Spacing.small)
    }
}

/// The same search surface above phone heroes and iPad detail headers.
struct PlaylistSearchBar: View {
    @ScaledMetric(relativeTo: .body) private var controlHeight = Theme.Layout.controlHeight
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String = HapticL10n.string( "在歌单中搜索")

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
            PlaylistInlineSearchField(text: $text, isFocused: $isFocused,
                                      placeholder: placeholder)
        }
        .padding(.horizontal, Theme.Spacing.component)
        // A UIKit text field can accept extra vertical space from the
        // scroll header. Give the capsule a concrete control height.
        .frame(height: controlHeight)
        .compatGlass(interactive: true, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playlistSearchBar")
    }
}

/// Collection header with the author avatar and actions.
struct PlaylistDetailHero<Actions: View>: View {
    var phoneLayout = PhonePageLayout()
    private var usesWideDetailHeader: Bool { !phoneLayout.isEnabled }
    let artworkURL: String?
    let title: String
    let subtitle: String
    let avatarURL: String?
    let metadataText: String
    var circularArtwork = false
    var showsAvatar = true
    var isLoading = false
    var bottomPadding: CGFloat = Theme.Spacing.small
    @ViewBuilder var actions: () -> Actions

    @State private var availableWidth: CGFloat = 320
    @ScaledMetric(relativeTo: .title2) private var titleLineHeight: CGFloat = 26
    @ScaledMetric(relativeTo: .title3) private var subtitleLineHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .subheadline) private var metadataLineHeight: CGFloat = 18

    var body: some View {
        if usesWideDetailHeader {
            IPadDetailHeader(artworkURL: artworkURL, title: title,
                                 subtitle: subtitle, avatarURL: avatarURL,
                                 metadataText: metadataText, circularArtwork: circularArtwork,
                                 showsAvatar: showsAvatar, isLoading: isLoading, actions: actions)
        } else {
            phoneHero
        }
    }

    private var phoneHero: some View {
        VStack(spacing: 0) {
            artwork
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
                .appPageElementMotion(.detail)
                #if os(iOS)
                .modifier(CloudCoverArtworkMenu())
                #else
                .accessibilityHidden(true)
                #endif

            Group {
                if isLoading {
                    SkeletonView(cornerRadius: 4)
                        .frame(width: min(availableWidth - 48, 220), height: titleLineHeight)
                } else {
                    AppPageTitleText(title:title,style:.centeredDetail)
                }
            }
            .padding(.top, Theme.Spacing.page)
            .padding(.horizontal, phoneLayout.contentInset)

            HStack(spacing: Theme.Spacing.small) {
                if showsAvatar {
                    Group {
                        if isLoading {
                            SkeletonView(cornerRadius: 12)
                        } else {
                            CachedAsyncImage(url: avatarURL?.resizedImageURL(80), animated: false) {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                    .appPageControlMotion(.rowArtwork,allowed:!isLoading)
                    .accessibilityHidden(true)
                }
                if isLoading {
                    SkeletonView(cornerRadius: 4).frame(width: 112, height: subtitleLineHeight)
                } else {
                    Text(subtitle)
                        .font(Theme.Typography.secondary)
                        .lineLimit(1)
                        // Separate text from the avatar and action controls.
                        // Use the old title's second phase on the same cue.
                        .appPageTitleMotion(line:1,onOwnEntry:true,nativeDetailTitle:subtitle,nativeCaptionStyle:.detailSubtitle)
                }
            }
            .padding(.top, Theme.Spacing.small)
            .padding(.horizontal, phoneLayout.contentInset)

            Group {
                if isLoading {
                    SkeletonView(cornerRadius: 4).frame(width: 180, height: metadataLineHeight)
                } else {
                    Text(metadataText)
                        .font(Theme.Typography.secondary.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        // Third text phase, independent of the nearby play
                        // capsule and the other buttons' own curves.
                        .appPageTitleMotion(line:2,onOwnEntry:true,nativeDetailTitle:metadataText,nativeCaptionStyle:.detailMetadata)
                }
            }
            .padding(.top, Theme.Spacing.small)
            .padding(.horizontal, phoneLayout.contentInset)

            actions()
                .padding(.top, Theme.Spacing.component)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Spacing.section)
        .padding(.bottom, bottomPadding)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { availableWidth = geometry.size.width }
                    .onChange(of: geometry.size.width) { availableWidth = $0 }
            }
        }
    }

    private var artwork: some View {
        let size = min(availableWidth * 0.68, 300)
        return Group {
            if isLoading {
                // Size the skeleton itself, independently of an empty image's proposal.
                SkeletonView(cornerRadius: circularArtwork ? size / 2 : 12)
            } else {
                // Max 300pt on iPhone: 1024px covers 3x display and the
                // largest approved spring scale without decoding 1536px.
                CachedAsyncImage(url: artworkURL?.resizedImageURL(1024), animated: false)
            }
        }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: circularArtwork ? size / 2 : 12,
                                        style: .continuous))
    }
}

/// One tablet layout for every collection/profile hero. Page callers supply
/// content and actions; search placement and bottom alignment live here.
private struct IPadDetailHeader<Actions: View>: View {
    let artworkURL: String?
    let title: String
    let subtitle: String
    let avatarURL: String?
    let metadataText: String
    var circularArtwork = false
    var showsAvatar = true
    var searchText: Binding<String>? = nil
    var searchFocused: Binding<Bool>? = nil
    var searchPlaceholder: String = HapticL10n.string( "在歌单中搜索")
    var isLoading = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        MusicLibraryHeaderLayout(title: title, icon: nil, coverURL: artworkURL,
                                 circularCover: circularArtwork, isLoading: isLoading, usesPlaylistActions: true,
                                 searchText: searchText, searchFocused: searchFocused,
                                 searchPlaceholder: searchPlaceholder) {
            EmptyView()
        } metadata: {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(spacing: Theme.Spacing.small) {
                    if showsAvatar, let avatarURL {
                        CachedAsyncImage(url: avatarURL.resizedImageURL(80), animated: false)
                            .frame(width: 24, height: 24)
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                    }
                    Text(subtitle)
                        .font(Theme.Typography.secondary)
                        .lineLimit(2)
                }
                Text(metadataText)
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            actions()
        }
    }
}

private enum PlaylistActionMetrics {
    static let height = Theme.Layout.detailActionHeight
}

/// Three-button action row with playlist subscription.
struct PlaylistPrimaryActions<More: View>: View {
    var phoneLayout = PhonePageLayout()
    private var usesWideDetailHeader: Bool { !phoneLayout.isEnabled }
    let isSaved: Bool
    let canSave: Bool
    let canPlay: Bool
    let isSaving: Bool
    let onToggleSaved: () -> Void
    let onPlayAll: () -> Void
    var leadingIcon: String? = nil
    var primaryTitle: LocalizedStringKey = "播放"
    var primaryIcon: String? = "play.fill"
    var showsSaveButton = true
    var saveAccessibilityLabel: String? = nil
    var saveAccessibilityIdentifier = "playlistSubscribe"
    var horizontalPadding: CGFloat? = nil
    /// A menu left of the play button.
    var leadingMenu: AnyView? = nil
    @ViewBuilder var more: () -> More

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.control) {
            if showsSaveButton {
                Button(action: onToggleSaved) {
                    detailGlassGlyph(key:"save:\(leadingIcon ?? ""):\(isSaved)") {
                        Group {
                            if let leadingIcon { Image(systemName: leadingIcon) }
                            else { CollectionStarIcon(isSelected: isSaved) }
                        }
                        .font(.title2.weight(.semibold))
                    }
                }
                .disabled(!canSave || isSaving)
                .accessibilityLabel(saveAccessibilityLabel
                    ?? (isSaved ? HapticL10n.string( "取消收藏歌单") : HapticL10n.string( "收藏歌单")))
                .accessibilityIdentifier(saveAccessibilityIdentifier)
            }

            leadingMenu
                #if os(macOS)
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                #endif

            Button(action: onPlayAll) {
                Group {
                    if let primaryIcon {
                        Label(primaryTitle, systemImage: primaryIcon)
                    } else {
                        Text(primaryTitle)
                    }
                }
                    .font(Theme.Typography.cardTitle)
                    .frame(minWidth: 116, maxWidth: .infinity)
                    .frame(height: PlaylistActionMetrics.height)
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .background(colorScheme == .dark ? Color.white : Color.black, in: Capsule())
                    .appPageNativeControlMotion("primary:\(String(reflecting:primaryTitle)):\(primaryIcon ?? "")")
            }
            .disabled(!canPlay)

            more()
                // The menu label owns its independent motion. Do not move
                // the system Menu host as a second animation.
                #if os(macOS)
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                #endif
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(maxWidth: 328)
        .padding(.horizontal, horizontalPadding ?? (usesWideDetailHeader ? 0 : phoneLayout.contentInset))
    }
}

/// Keep the actual system glass live; animate only its base and static
/// glyph independently. The outer Button/Menu retains its original target.
@ViewBuilder
private func detailGlassGlyph<Glyph:View>(key:String,animate:Bool=true,@ViewBuilder glyph:()->Glyph)->some View {
    #if os(iOS)
    if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone,animate {
        ZStack {
            Color.clear.frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
                .compatGlass(interactive:true,in:Circle())
                .appPageControlMotion()
            glyph().foregroundStyle(.primary)
                .frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
                .appPageNativeControlMotion(key)
        }
        .frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
        .contentShape(Circle())
    } else {
        glyph().frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
            .compatGlass(interactive:true,in:Circle())
            .appPageControlMotion(allowed:animate)
            .contentShape(Circle())
    }
    #else
    glyph().frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
        .compatGlass(in:Circle())
        .contentShape(Rectangle())
    #endif
}

struct PlaylistMoreLabel: View {
    var icon = "ellipsis"
    var animate=true

    var body: some View {
        detailGlassGlyph(key:"more:\(icon)",animate:animate) {
            Image(systemName: icon).font(.title2.weight(.semibold))
        }
    }
}

/// The shown history's platform, with the mark covers carry; nil is this device.
struct HistorySourceMenu: View {
    @Binding var selection: MusicProvider?
    let providers: [MusicProvider]
    /// What nil stands for: this device's history, or every platform's cloud.
    var allTitle = HapticL10n.string( "本地")
    var allIcon = "clock.fill"
    var title = HapticL10n.string( "记录来源")
    var accessibilityID = "recentsSourceMenu"

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                Text(allTitle).tag(MusicProvider?.none)
                ForEach(providers) { Text($0.name).tag(MusicProvider?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            if selection == nil && accessibilityID == "cloudSourceMenu" {
                icon.frame(width:PlaylistActionMetrics.height,height:PlaylistActionMetrics.height)
                    .compatGlass(interactive:true,in:Circle())
                    .appPageControlMotion()
            } else {
                detailGlassGlyph(key:"history:\(String(describing:selection)):\(allIcon)") { icon }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(selection?.name ?? allTitle)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var icon: some View {
        if let selection {
            PlatformMark(provider: selection, size: 24)
        } else {
            #if os(iOS)
            if accessibilityID == "cloudSourceMenu" {
                LibraryShortcutAnimatedGlyph(kind: .icloud, pulse: nil)
            } else {
                Image(systemName: allIcon).font(.title2.weight(.semibold))
            }
            #else
            Image(systemName: allIcon).font(.title2.weight(.semibold))
            #endif
        }
    }
}

struct MusicLibraryActionSkeleton: View {
    var phoneLayout = PhonePageLayout()
    private var usesWideDetailHeader: Bool { !phoneLayout.isEnabled }
    var showsSaveButton = true

    var body: some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.control) {
            if showsSaveButton { SkeletonView(cornerRadius: 28).frame(width: 56, height: 56) }
            SkeletonView(cornerRadius: 28).frame(minWidth: 116, maxWidth: .infinity).frame(height: 56)
            SkeletonView(cornerRadius: 28).frame(width: 56, height: 56)
        }
        .frame(maxWidth: 328)
        .padding(.horizontal, usesWideDetailHeader ? 0 : phoneLayout.contentInset)
    }
}
