import Foundation

/// The same job stays alive across changes in its permission to compute.
/// An expired grant never opens again in the background without a return to foreground.
struct MusicAlignmentExecutionPolicy {
    private(set) var inForeground = false
    private(set) var hasLease = false
    private(set) var waitsForForeground = false

    var mayCompute: Bool { inForeground || (hasLease && !waitsForForeground) }

    mutating func foreground() { inForeground = true; waitsForForeground = false }
    mutating func background() { inForeground = false }
    mutating func acquire() { hasLease = true }
    mutating func expire() {
        hasLease = false
        if !inForeground { waitsForForeground = true }
    }
    mutating func release() { hasLease = false }
}

/// A manual alignment owns one worker for its entire lifetime. Block the
/// next work unit if the app cannot run, without throwing away that worker.
@MainActor
final class MusicAlignmentForegroundGate {
    private var active = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    func setActive(_ value: Bool) {
        active = value
        guard value else { return }
        let pending = waiters.values
        waiters.removeAll()
        for continuation in pending { continuation.resume() }
    }

    func wait() async throws {
        while !active {
            try Task.checkCancellation()
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else if active { continuation.resume() }
                    else { waiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor in
                    self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        }
        try Task.checkCancellation()
    }
}

enum MusicAlignmentRingProgress {
    static let savingStart = 960
    static let vocalPreparationEnd = 400

    static func accessibilityStage(for progress: Int, total: Int) -> String {
        guard total == 1000 else { return "准备对齐歌词" }
        if progress >= savingStart { return "正在保存并校验对齐结果" }
        if progress >= 900 {return "正在自动补齐未确认字句"}
        if progress < vocalPreparationEnd { return "正在准备整曲人声" }
        return "正在逐句对齐歌词与触感"
    }
}

/// Read-only milestones of the existing stem writer. Counts represent
/// written blocks, never wall-clock estimates or encroachment on lyric coverage.
enum MusicStemDisplayProgress: Equatable, Sendable {
    case preparing, segments(Int, Int), verifying, finished(Bool)

    var fraction: Double {
        switch self {
        case .preparing: return 0
        case let .segments(done, total): return min(0.97, max(0, Double(done) / Double(max(1, total))))
        case .verifying: return 0.97
        case .finished(let saved): return saved ? 1 : 0.97
        }
    }

    var title: String {
        switch self {
        case .preparing: return "正在准备人声与伴奏"
        case .segments: return "正在生成人声与伴奏"
        case .verifying: return "正在校验人声与伴奏"
        case .finished(let saved): return saved ? "人声与伴奏已保存" : "未生成新双轨"
        }
    }

    var countText: String? {
        if case let .segments(done, total) = self { return "\(done)/\(total) 段" }
        return nil
    }
}


/// One authoritative menu policy, independent of whichever song is playing.
enum MusicStemMenuAction: Equatable, Sendable {
    case generate, pause, pausing, resume, hidden

    static func resolve(active: Bool, pausing: Bool, paused: Bool, canGenerate: Bool) -> Self {
        if pausing { return .pausing }
        if active { return .pause }
        if paused { return .resume }
        return canGenerate ? .generate : .hidden
    }
}
