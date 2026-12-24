import Foundation
import Testing
@testable import HapticEngineCore

@Suite("Explore chart refresh safety")
@MainActor
struct ExploreChartRefreshTests {
    private func preview(_ id: Int) throws -> HomeViewModel.ToplistPreview {
        let data = Data("{\"id\":\(id),\"name\":\"track\"}".utf8)
        let track = try JSONDecoder().decode(Track.self, from: data)
        return ([track], [id: id + 1], [id: Double(id)])
    }

    private func chart(_ id: Int) throws -> ToplistItem {
        try JSONDecoder().decode(ToplistItem.self, from: Data("{\"id\":\(id),\"name\":\"chart\"}".utf8))
    }

    @Test func warmChartKeepsTracksRanksAndRatiosUntilAValidRetry() async throws {
        let good = try preview(10), new = try preview(20)
        let now = Date()
        var attempts = 0
        let model = HomeViewModel(fetchToplistPreview: { _ in
            attempts += 1
            switch attempts {
            case 1: return good
            case 2: return ([], [10: 999], [10: 999])
            case 3: throw URLError(.notConnectedToInternet)
            default: return new
            }
        }, toplistAccountScope: { _ in "same" })
        await model.loadExploreChartPreview(id: 42, provider: .netease, now: now)
        await model.loadExploreChartPreview(id: 42, provider: .netease, now: now.addingTimeInterval(1799))
        #expect(attempts == 1)
        await model.loadExploreChartPreview(id: 42, provider: .netease, now: now.addingTimeInterval(1801))
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [10])
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.previousRanks == good.previousRanks)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.growthRatios == good.growthRatios)
        await model.loadExploreChartPreview(id: 42, provider: .netease, now: now.addingTimeInterval(1802))
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [10])
        #expect(model.exploreChartFailed(id: 42, provider: .netease))
        await model.loadExploreChartPreview(id: 42, provider: .netease, now: now.addingTimeInterval(1803))
        #expect(attempts == 4)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [20])
        #expect(!model.exploreChartFailed(id: 42, provider: .netease))
    }

    @Test func rapidReturnJoinsChartLoadAfterFirstViewTaskWasCancelled() async throws {
        let good = try preview(10)
        var attempts = 0
        var first: CheckedContinuation<HomeViewModel.ToplistPreview, Error>?
        let model = HomeViewModel(fetchToplistPreview: { _ in
            attempts += 1
            if attempts == 1 { return try await withCheckedThrowingContinuation { first = $0 } }
            return good
        }, toplistAccountScope: { _ in "same" })
        let leaving = Task { await model.loadExploreChartPreview(id: 42, provider: .netease) }
        while first == nil { await Task.yield() }
        leaving.cancel()
        let returning = Task { await model.loadExploreChartPreview(id: 42, provider: .netease) }
        await Task.yield()
        #expect(model.exploreChartPreview(id: 42, provider: .netease) == nil)
        first?.resume(returning: good)
        await returning.value
        await leaving.value
        #expect(attempts == 1)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [10])
    }

    @Test func oldAccountOrWrongProviderCannotSharePreviewAndForceRejectsOlderResponse() async throws {
        let old = try preview(10), new = try preview(20), qq = try preview(30)
        var scope = "A"
        var attempts = 0
        var previous: CheckedContinuation<HomeViewModel.ToplistPreview, Error>?
        let model = HomeViewModel(fetchToplistPreview: { _ in
            attempts += 1
            if attempts == 1 { return try await withCheckedThrowingContinuation { previous = $0 } }
            return MusicProviderContext.shared.current == .qq ? qq : new
        }, toplistAccountScope: { _ in scope })
        let first = Task { await model.loadExploreChartPreview(id: 42, provider: .netease) }
        while previous == nil { await Task.yield() }
        scope = "B"
        await model.loadExploreChartPreview(id: 42, provider: .netease, force: true)
        previous?.resume(returning: old)
        await first.value
        await model.loadExploreChartPreview(id: 42, provider: .qq)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [20])
        #expect(model.exploreChartPreview(id: 42, provider: .qq)?.tracks.map(\.id) == [30])
        scope = "C"
        #expect(model.exploreChartPreview(id: 42, provider: .netease) == nil)
        #expect(model.exploreChartPreview(id: 42, provider: .qq) == nil)
    }

    @Test func warmIndexRejectsEmptyRefreshButNewScopeDoesNotReuseOldIndex() async throws {
        let old = try chart(42), new = try chart(43)
        var scope = "A"
        let model = HomeViewModel(toplistAccountScope: { _ in scope })
        await model.loadToplists(of: [.netease], force: true, fetch: { [old] })
        await model.loadToplists(of: [.netease], force: true, fetch: { [] })
        #expect(model.visibleExploreToplists(of: [.netease]).map(\.chart.id) == [42])
        scope = "B"
        #expect(model.visibleExploreToplists(of: [.netease]).isEmpty)
        #expect(model.isExploreIndexLoading(of: [.netease]))
        await model.loadToplists(of: [.netease], force: true, fetch: { [new] })
        #expect(model.visibleExploreToplists(of: [.netease]).map(\.chart.id) == [43])
    }

    @Test func forcedRefreshSameScopeSupersedesItsPendingPredecessor() async throws {
        let old = try preview(10), fresh = try preview(20)
        var calls = 0
        var pending: CheckedContinuation<HomeViewModel.ToplistPreview, Error>?
        let model = HomeViewModel(fetchToplistPreview: { _ in
            calls += 1
            if calls == 1 { return try await withCheckedThrowingContinuation { pending = $0 } }
            return fresh
        }, toplistAccountScope: { _ in "same" })
        let older = Task { await model.loadExploreChartPreview(id: 42, provider: .netease) }
        while pending == nil { await Task.yield() }
        await model.loadExploreChartPreview(id: 42, provider: .netease, force: true)
        pending?.resume(returning: old)
        await older.value
        #expect(calls == 2)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.map(\.id) == [20])
    }

    @Test func settledColdEmptyIsNotAnUnresolvedPlaceholder() async {
        let model = HomeViewModel(fetchToplistPreview: { _ in ([], [:], [:]) }, toplistAccountScope: { _ in "same" })
        #expect(model.exploreChartPreview(id: 42, provider: .netease) == nil)
        await model.loadExploreChartPreview(id: 42, provider: .netease)
        #expect(model.exploreChartPreview(id: 42, provider: .netease)?.tracks.isEmpty == true)
        #expect(!model.exploreChartFailed(id: 42, provider: .netease))
    }
}
