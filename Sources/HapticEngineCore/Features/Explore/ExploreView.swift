import SwiftUI
import Combine

/// Only the displayed chart-index fields can invalidate these secondary pages.
/// Preview songs, homepage loading and other model publications are unrelated.
@MainActor
private final class ToplistIndexRefresh: ObservableObject {
    private struct Card:Equatable {
        let id:Int
        let name:String
        let cover:String?
        let frequency:String?
    }
    private struct Snapshot:Equatable {
        let cards:[MusicProvider:[Card]]
        let failures:Set<MusicProvider>
    }
    @Published private(set) var revision:UInt=0
    private var last:Snapshot
    private var taskQueued=false
    private var subscription:AnyCancellable?
    init() {
        last=Self.read()
        subscription=HomeViewModel.aggregateToplists.objectWillChange.sink { [weak self] _ in
            self?.schedule()
        }
    }
    private static func read()->Snapshot {
        let model=HomeViewModel.aggregateToplists
        let providers=AggregateMode.shared.browsingProviders
        var cards:[MusicProvider:[Card]]=[:]
        for provider in providers {
            if let charts=model.scopedToplists(of:provider) {
                cards[provider]=charts.map{.init(id:$0.id,name:$0.name,cover:$0.coverImgUrl,frequency:$0.updateFrequency)}
            }
        }
        return .init(cards:cards,failures:model.failedToplistProviders.intersection(Set(providers)))
    }
    private func schedule() {
        guard !taskQueued else{return}
        taskQueued=true
        DispatchQueue.main.async { [weak self] in
            guard let self else{return}
            self.taskQueued=false
            let snapshot=Self.read()
            guard self.last != snapshot else{return}
            self.last=snapshot;self.revision &+= 1
        }
    }
}

/// Every aggregated platform's charts, one two-row cover shelf per platform.
struct ToplistsView: View {
    @Environment(\.openDestination) private var openDestination
    private let aggregate=AggregateMode.shared
    @StateObject private var browseRefresh=BrowsingPageRefresh(scope:.explore)
    @StateObject private var chartRefresh=ToplistIndexRefresh()
    private let model = HomeViewModel.aggregateToplists

    var body: some View {
        let providers = aggregate.browsingProviders
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: HomeLayout.sectionSpacing) {
                ForEach(providers.filter { $0.supports(.toplists) }) { provider in
                    VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
                        AggregateSectionHeader(provider: provider, title: provider.name) {
                            openDestination(.providerToplists(provider))
                        }
                        content(of: provider, providers: providers)
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Layout.contentInset)
        }
        .navigationTitle("排行榜")
        .panelRefresh(key: "aggregate-toplists:\(providers.map(\.rawValue).joined(separator: "|"))") { force in
            await model.loadToplists(of: providers, force: force)
        }
    }

    @ViewBuilder
    private func content(of provider: MusicProvider, providers: [MusicProvider]) -> some View {
        if let charts = model.scopedToplists(of: provider), !charts.isEmpty {
            HomeCoverShelf(items: charts, cardWidth: HomeLayout.coverSize) { toplist in
                NavigationLink(value: Destination.playlist(toplist.id)) {
                    ToplistCoverCard(toplist: toplist, size: HomeLayout.coverSize,
                                     cornerRadius: HomeLayout.coverCornerRadius).equatable()
                }
                .buttonStyle(.interactiveCard)
            }
        } else if model.failedToplistProviders.contains(provider) {
            ErrorStateView(message: HapticL10n.string( "网络连接失败")) {
                Task { await model.loadToplists(of: providers, force: true) }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        } else if model.scopedToplists(of: provider) == nil {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        } else {
            Text("暂无内容").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }
}

/// A chart as a cover card, titled by its name and update schedule.
struct ToplistCoverCard: View, Equatable {
    let toplist: ToplistItem
    var size: CGFloat = Theme.Layout.cardSize
    var cornerRadius: CGFloat = Theme.Radius.cover
    private let displayedAuthenticationKey=MusicProviderContext.shared.authenticationKey

    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.toplist.id==rhs.toplist.id && lhs.toplist.name==rhs.toplist.name &&
        lhs.toplist.coverImgUrl==rhs.toplist.coverImgUrl && lhs.toplist.updateFrequency==rhs.toplist.updateFrequency &&
        lhs.size==rhs.size && lhs.cornerRadius==rhs.cornerRadius && lhs.displayedAuthenticationKey==rhs.displayedAuthenticationKey
    }
    var body: some View {
        CoverCardBody(coverURL: toplist.coverImgUrl?.resizedImageURL(384), playlistID: toplist.id,
                      title: toplist.name, subtitle: toplist.updateFrequency,
                      size: size, cornerRadius: cornerRadius, reservesTitleSpace: true)
    }
}

/// All charts of one platform, opened from its shelf header on the charts page.
struct ProviderToplistsView: View {
    let provider: MusicProvider
    private let aggregate=AggregateMode.shared
    @StateObject private var browseRefresh=BrowsingPageRefresh(scope:.explore)
    @StateObject private var chartRefresh=ToplistIndexRefresh()
    private let model = HomeViewModel.aggregateToplists

    var body: some View {
        let providers = aggregate.browsingProviders
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                HStack(spacing: Theme.Spacing.control) {
                    PlatformMark(provider: provider, size: 32)
                    AppPageTitleText(title:provider.name,style:.providerDetail)
                }
                if let charts = model.scopedToplists(of: provider), !charts.isEmpty {
                    CardGrid {
                        ForEach(charts) { toplist in
                            NavigationLink(value: Destination.playlist(toplist.id)) {
                                ToplistCoverCard(toplist: toplist).equatable()
                            }
                            .buttonStyle(.cardPress)
                        }
                    }
                } else if model.failedToplistProviders.contains(provider) {
                    ErrorStateView(message: HapticL10n.string( "网络连接失败")) {
                        Task { await model.loadToplists(of: providers, force: true) }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
                PlayerClearanceSpacer()
            }
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.top, Theme.Layout.contentInset)
        }
        .navigationTitle(provider.name)
        .panelRefresh(key: "aggregate-toplists:\(providers.map(\.rawValue).joined(separator: "|"))") { force in
            await model.loadToplists(of: providers, force: force)
        }
    }
}
