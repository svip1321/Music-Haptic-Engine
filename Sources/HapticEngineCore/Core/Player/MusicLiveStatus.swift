#if os(iOS)
import ActivityKit
import Foundation
import UIKit

/// One system card for related transfer changes; no lock-screen song names.
/// The system-owned background inference task remains independently cancellable.
@available(iOS 16.2, *)
@MainActor
final class MusicLiveStatus {
    static let shared = MusicLiveStatus()
    private typealias State = MusicLiveStatusAttributes.ContentState
    private let allowed = ActivityAuthorizationInfo()
    private let widgetInstalled = Bundle.main.builtInPlugInsURL.map {
        let url = $0.appendingPathComponent("MusicLiveActivity.appex", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path)
    } ?? false
    private var canShowActivity: Bool { widgetInstalled && allowed.areActivitiesEnabled }
    private var transfers: [UUID: Int] = [:]  // -1 means size is not known
    private var activity: Activity<MusicLiveStatusAttributes>?
    private var last: State?
    private var publishTime: TimeInterval = -.infinity
    private var ending: Task<Void, Never>?
    private var pendingAlignment: (time: Date, rows: Int)?
    private var updateTail: Task<Void, Never>?
    private var queueNotice: String?
    private var noticeExpiry: Task<Void, Never>?

    private func refreshActivityReference() {
        if let current = activity, current.activityState == .dismissed || current.activityState == .ended {
            activity = nil
            last = nil
        }
    }

    @discardableResult func started(_ id: UUID) -> Bool {
        refreshActivityReference()
        guard canShowActivity else { return false }
        if transfers[id] == nil {
            guard transfers.count < 128 else { return activity != nil }
            transfers[id] = -1
        }
        return show(transferState(), force: true)
    }

    func progressed(_ id: UUID, received: Int64, expected: Int64) {
        guard transfers[id] != nil, expected > 0, received >= 0 else { return }
        let value = Int(min(99, max(0, Double(received) / Double(expected) * 100)))
        guard value != transfers[id] else { return }
        transfers[id] = value
        _ = show(transferState(), force: false)
    }

    func finished(_ id: UUID, cancelled: Bool = false, failed: Bool = false, reason: String? = nil) -> Bool {
        refreshActivityReference()
        let tracked = transfers.removeValue(forKey: id) != nil
        guard tracked || transfers.isEmpty else { return false }
        let phase: State.Phase = cancelled ? .cancelled : failed ? .failed : .downloaded
        if !transfers.isEmpty, !failed, !cancelled {
            return show(transferState(), force: true)
        }
        let detail = reason ?? (transfers.isEmpty ? nil : "另有 \(transfers.count) 项正在下载")
        let shown = show(.init(phase: phase, percent: nil, remaining: transfers.count, detail: detail),
                         force: true, alert: true)
        if shown { settle() }
        return shown
    }

    func alignmentCompleted(rowCount: Int) -> Bool {
        guard canShowActivity else { return false }
        guard transfers.isEmpty else {
            pendingAlignment = (.now, rowCount)
            return true
        }
        let shown = show(.init(phase: .aligned, percent: nil, remaining: 0, detail: "对齐 \(rowCount) 行"), force: true, alert: true)
        if shown { settle() } else { pendingAlignment = (.now, rowCount) }
        return shown
    }

    func alignmentStopped(reason: String, cancelled: Bool) -> Bool {
        guard transfers.isEmpty else { return false }
        let phase: State.Phase = cancelled ? .alignmentCancelled : .alignmentFailed
        let shown = show(.init(phase: phase, percent: nil, remaining: 0, detail: reason),
                         force: true, alert: true)
        if shown { settle() }
        return shown
    }

    private func makeAlert(_ state: State) -> AlertConfiguration {
        let title: String
        switch state.phase {
        case .downloaded: title = "下载完成"
        case .cancelled: title = "已取消下载"
        case .failed: title = "下载出错"
        case .aligned: title = "歌词对齐完成"
        case .alignmentFailed: title = "歌词对齐出错"
        case .alignmentCancelled: title = "对齐已停止"
        default: title = "Music 任务进度"
        }
        return .init(title: .init(stringLiteral: title),
                     body: .init(stringLiteral: state.detail ?? "Music"),
                     sound: .named("MusicStatusSilent.wav"))
    }

    func queued(alignmentLanguage: String? = nil) -> Bool {
        guard canShowActivity, UIApplication.shared.applicationState == .active else { return false }
        let label = alignmentLanguage.map { "已加入" + $0 + "对齐队列" } ?? "已加入播放队列"
        if !transfers.isEmpty {
            queueNotice = label
            noticeExpiry?.cancel()
            noticeExpiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(1750)) } catch { return }
                guard let self else { return }
                self.queueNotice = nil
                if self.ending == nil, !self.transfers.isEmpty {
                    _ = self.show(self.transferState(), force: true)
                }
            }
            // Keep a terminal event visible for its own short dismissal window.
            return ending != nil || show(transferState(), force: true)
        }
        let phase: State.Phase = alignmentLanguage == nil ? .playQueued : .alignmentQueued
        let shown = show(.init(phase: phase, percent: nil, remaining: 0, detail: alignmentLanguage.map { $0 + " · 等待对齐" }),
                         force: true)
        if shown { settle() }
        return shown
    }

    func foreground() {
        refreshActivityReference()
        if activity == nil {
            // Close any card left by an earlier process; active transfers can
            // register a current card again when their own jobs resume.
            for stale in Activity<MusicLiveStatusAttributes>.activities {
                Task { await stale.end(nil, dismissalPolicy: .immediate) }
            }
        }
        if !transfers.isEmpty { _ = show(transferState(), force: true) }
        else if let pending = pendingAlignment {
            pendingAlignment = nil
            if Date().timeIntervalSince(pending.time) < 600 { _ = alignmentCompleted(rowCount: pending.rows) }
        } else if activity != nil, last?.phase != .downloading, ending == nil {
            settle()
        }
    }

    private func transferState() -> State {
        let values = transfers.values.filter { $0 >= 0 }
        let percent: Int? = values.count == transfers.count && !values.isEmpty ? values.reduce(0, +) / values.count : nil
        return .init(phase: .downloading, percent: percent, remaining: transfers.count, detail: queueNotice)
    }

    @discardableResult private func show(_ state: State, force: Bool, alert: Bool = false) -> Bool {
        refreshActivityReference()
        guard canShowActivity else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let notification = alert ? makeAlert(state) : nil
        if let activity {
            guard (state != last || alert), force || (ending == nil && now - publishTime >= 1) else { return true }
            if force { ending?.cancel(); ending = nil }
            last = state
            publishTime = now
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(state.phase == .downloading ? 120 : 5))
            let prior = updateTail
            updateTail = Task {
                _ = await prior?.value
                guard activity.activityState != .dismissed, activity.activityState != .ended else { return }
                await activity.update(content, alertConfiguration: notification)
            }
            return true
        }
        guard UIApplication.shared.applicationState == .active else { return false }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(state.phase == .downloading ? 120 : 5))
        do {
            let created = try Activity.request(attributes: MusicLiveStatusAttributes(), content: content, pushType: nil)
            activity = created
            if let notification {
                updateTail = Task { await created.update(content, alertConfiguration: notification) }
            }
            last = state
            publishTime = now
            return true
        } catch { return false }
    }

    private func settle() {
        ending?.cancel()
        ending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(3000)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.ending = nil
            if !self.transfers.isEmpty {
                _ = self.show(self.transferState(), force: true)
                return
            }
            if let pending = self.pendingAlignment {
                self.pendingAlignment = nil
                if Date().timeIntervalSince(pending.time) < 600 {
                    _ = self.alignmentCompleted(rowCount: pending.rows)
                    return
                }
            }
            guard let previous = self.activity else { return }
            self.activity = nil
            self.last = nil
            _ = await self.updateTail?.value
            await previous.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
