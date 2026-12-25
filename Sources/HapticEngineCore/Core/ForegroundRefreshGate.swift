import Foundation

/// An inactive system overlay is not a background transition. A refresh
/// becomes necessary only on first appearance, a true background, or an
/// explicit data mutation. Completion is recorded only after work succeeds.
struct ForegroundRefreshGate {
    private(set) var needsRefresh = true
    private(set) var hasRefreshed = false
    mutating func backgrounded() { needsRefresh = true }
    mutating func invalidated() { needsRefresh = true }
    mutating func completed() { needsRefresh = false; hasRefreshed = true }
    func shouldRefresh(active: Bool) -> Bool { active && needsRefresh }
}
