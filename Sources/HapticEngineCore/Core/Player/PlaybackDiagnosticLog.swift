#if os(iOS)
import Foundation

/// Test-only bounded in-memory diagnostics. No raw inputs, URLs or credentials.
final class PlaybackDiagnosticLog: @unchecked Sendable {
    static let shared = PlaybackDiagnosticLog()
    static let enabled =
        Bundle.main.object(forInfoDictionaryKey: "HapticEnginePlaybackDiagnosticsEnabled") as? String == "YES"
    enum Phase: String {
        case playbackReady, selected, requestingAddress, receivedAddress, openingDeck, formatProbe,
             audioHTTP, invalidRange, firstFrame, formatTimeout, frameTimeout, engineError, refilling, resumed, prematureEnd, retrySameTrack, holdCurrentTrack, incompleteHTTPBody, cacheHit, cacheMiss, cacheCommitted, cacheIncomplete,
             transportURLError, transportReceivedBytes, transportPendingBytes, transportPressureCount,
             transportPressureMs, transportPressureActiveMs, transportSincePressureResumeMs,
             transportStateAtError, transportSinceBodyMs, transportHadUserPause, decodedBufferAtErrorMs,
             streamProbeHTTP, streamMainHTTP, streamUsesDiskSpool, streamCodecFourCC,
             streamUsesSyntheticMP4Prefix
    }
    private let lock = NSLock()
    private let start = ProcessInfo.processInfo.systemUptime
    private var rows = [String]()
    func add(_ phase: Phase, _ numericStatus: Int? = nil) {
        guard Self.enabled else { return }
        let ms = max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1_000))
        lock.lock()
        defer { lock.unlock() }
        if rows.count >= 240 { rows.removeFirst(32) }
        rows.append("\(ms) ms | \(phase.rawValue)" + (numericStatus.map { " | \($0)" } ?? ""))
    }
    func exportText() -> String {
        lock.lock()
        defer { lock.unlock() }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return (["Music 测试版播放诊断 · build \(build)", "本次运行的脱敏阶段和数字状态。无账号、凭据、歌曲名或链接。", ""] + (rows.isEmpty ? ["尚无播放事件：先点歌复现，再回来导出。"] : rows)).joined(separator: "\n") + "\n"
    }
}
#endif
