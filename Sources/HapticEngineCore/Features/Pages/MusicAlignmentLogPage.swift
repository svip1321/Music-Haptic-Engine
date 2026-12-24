#if os(iOS)
import SwiftUI

/// Hash only stable identities, not large arrays of model diagnostic payloads.
enum HapticSettingsRoute: Hashable {
    case lyricsPairing, modelManagement, alignmentLogs
    case songLog(ModelAlignmentDiagnostics.SongDetail)
    case lineEvidence(UUID, ModelAlignmentDiagnostics.LineDetail)

    enum Key: Hashable {
        case lyricsPairing, modelManagement, alignmentLogs
        case songLog(UUID)
        case lineEvidence(UUID, Int)
    }
    var key: Key {
        switch self {
        case .lyricsPairing: .lyricsPairing
        case .modelManagement: .modelManagement
        case .alignmentLogs: .alignmentLogs
        case .songLog(let song): .songLog(song.run)
        case .lineEvidence(let run, let row): .lineEvidence(run, row.lineID)
        }
    }
    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    @ViewBuilder var page: some View {
        switch self {
        case .lyricsPairing: PreviewLyricsPairingPage()
        case .modelManagement: MusicModelSettingsPage()
        case .alignmentLogs: MusicAlignmentLogPage()
        case .songLog(let song): SongAlignmentLogDetail(song:song)
        case .lineEvidence(_,let row): AlignmentLineEvidenceView(row:row)
        }
    }
}

/// Local-only report viewer. No model run or audio read is triggered by opening logs.
struct MusicAlignmentLogPage:View {
    @Environment(\.locale) private var locale
    @State private var songs:[ModelAlignmentDiagnostics.SongDetail]=[]
    @State private var loading=true
    @State private var exported:URL?
    @State private var exportError=false
    var body:some View {
        let _ = locale
        Form {
            Section {
                PreviewProtocolLineText("这里仅记录歌词中有证据的发音。未确认不等于一定没唱；若整句未形成有效路径，就标记无法判断。日志仅保存在本机。", textStyle:.footnote, ink:.secondary)
                if loading {ProgressView().hapticSettingsInk(.button)}
                else if songs.isEmpty {Text(HapticL10n.raw("暂无对齐记录，请先进行一次歌词对齐。",locale:locale)).hapticSettingsInk().foregroundStyle(.secondary)}
                ForEach(songs,id:\.run) { song in
                    NavigationLink(value:Destination.hapticSettings(.songLog(song))) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(song.songTitle ?? HapticL10n.raw("歌词对齐记录")).hapticSettingsInk().font(.headline)
                            Text(song.startedAt.formatted(Date.FormatStyle(date:.abbreviated,time:.shortened,locale:locale))).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)
                            Text(HapticL10n.string("已保存 \(song.publishedLineIDs.count) 行 · 原时间 \(song.publishedFallbackLineIDs?.count ?? 0) 行 · \(song.rows.count) 行")).hapticSettingsInk()
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.hapticSettingsNavigation()
                }
            } header:{Text(HapticL10n.raw("最近对齐记录",locale:locale))}
            Section {
                Button {Task{await refresh()}} label:{Label(HapticL10n.raw("刷新日志"),systemImage:"arrow.clockwise")}
                Button {Task{await export()}} label:{Label(HapticL10n.raw("生成完整 JSON 日志"),systemImage:"doc.badge.plus")}
                if let exported {ShareLink(item:exported){Label(HapticL10n.raw("分享 JSON 日志"),systemImage:"square.and.arrow.up")}}
                if exportError {Text(HapticL10n.raw("无法生成日志，请重试。",locale:locale)).hapticSettingsInk().foregroundStyle(.red)}
            }
        }
        .hapticSettingsForm()
        .hapticSettingsDetailTitle("歌词对齐日志")
        .task{await refresh()}
        .refreshable{await refresh()}
    }
    private func refresh() async {songs=await ModelAlignmentDiagnostics.shared.songLogs();loading=false}
    private func export() async {
        exportError=false
        do {
            let info=Bundle.main.infoDictionary
            let data=try await ModelAlignmentDiagnostics.shared.export(appVersion:info?["CFBundleShortVersionString"] as? String ?? "?",build:info?["CFBundleVersion"] as? String ?? "?")
            let url=FileManager.default.temporaryDirectory.appendingPathComponent("HapticEngine-Alignment-\(HapticL10n.language.resolved.rawValue)-\(UUID().uuidString.prefix(8)).json")
            try data.write(to:url,options:.atomic);exported=url
        } catch {exportError=true}
    }
}

private struct SongAlignmentLogDetail:View {
    @Environment(\.locale) private var locale
    let song:ModelAlignmentDiagnostics.SongDetail
    @State private var issuesOnly=true
    private var visible:[ModelAlignmentDiagnostics.LineDetail] {
        issuesOnly ? song.rows.filter { row in
            if row.disposition=="partialWords" {return true}
            if song.publishedLineIDs.contains(row.lineID) {return false}
            return Self.hasIssue(row)
        }:song.rows
    }
    private static func hasIssue(_ row:ModelAlignmentDiagnostics.LineDetail)->Bool {
        if ["originalFallback","notAligned","interrupted","notEligible"].contains(row.disposition) {return true}
        return row.wordEvidence?.contains{attempt in attempt.decoderAccepted != true || attempt.words.contains{$0.status != .matched}} ?? false
    }
    var body:some View {
        let _ = locale
        Form {
            Section {Toggle(isOn:$issuesOnly) { Text(HapticL10n.raw("只看未通过和待补齐",locale:locale)).hapticSettingsInk() }
                Text(HapticL10n.string("共 \(visible.count) 行 · \(song.rows.count) 行歌词")).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)}
            if visible.isEmpty {Text(HapticL10n.raw("本次没有记录到异常行。旧版本日志可能没有逐字证据。",locale:locale)).hapticSettingsInk().foregroundStyle(.secondary)}
            ForEach(Array(visible.enumerated()),id:\.offset) {_,row in
                NavigationLink(value:Destination.hapticSettings(.lineEvidence(song.run,row))) {
                    VStack(alignment:.leading,spacing:6) {
                        Text(row.sourceLyric ?? row.fallbackLyric ?? HapticL10n.string("歌词行 \(row.lineID)")).hapticSettingsInk().lineLimit(3)
                        Text(HapticL10n.string("\(AlignmentLineEvidenceView.clock(row.authoredStartMs)) · \(HapticL10n.raw(AlignmentLineEvidenceView.disposition(row.disposition)))")).hapticSettingsInk()
                            .font(.caption).foregroundStyle(.secondary)
                        if let pending=row.pendingWords,!pending.isEmpty,row.wordEvidence?.isEmpty != false {
                            Text(HapticL10n.string("仍待补字：\(pending.joined(separator:"、"))")).hapticSettingsInk().font(.caption).foregroundStyle(.orange)
                        }
                        if let last=row.wordEvidence?.last {
                            let missing=(row.pendingWords ?? row.latestWordEvidence.filter{$0.status == .partial || $0.status == .unsupported}.map(\.text)).joined(separator:"、")
                            if !missing.isEmpty {Text(HapticL10n.string("未充分确认：\(missing)")).hapticSettingsInk().font(.caption).foregroundStyle(.orange).lineLimit(2)}
                            if last.decoderAccepted==nil {Text(HapticL10n.raw("无有效声学路径，无法判断漏字",locale:locale)).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)}
                        }
                    }
                }.hapticSettingsNavigation()
            }
        }
        .hapticSettingsForm()
        .hapticSettingsDetailTitle(song.songTitle ?? HapticL10n.raw("对齐详情"), localizes: false)
    }
}

private struct AlignmentLineEvidenceView:View {
    @Environment(\.locale) private var locale
    let row:ModelAlignmentDiagnostics.LineDetail
    static func clock(_ ms:Int)->String {String(format:"%02d:%02d.%03d",ms/60000,(ms/1000)%60,ms%1000)}
    static func disposition(_ s:String)->String {
        switch s {
        case "validated","validatedJoint":return "已校验"
        case "partialWords":return "保留已确认字 · 部分待补齐"
        case "originalFallback":return "未通过，使用原时间"
        case "notAligned":return "未对齐"
        case "notEligible":return "不符合分析条件"
        case "recoveredCheckpoint":return "复用已保存结果"
        case "processing":return "处理中"
        case "interrupted":return "中断"
        default:return "尚未处理"
        }
    }
    static func status(_ s:ModelAlignmentDiagnostics.WordEvidence.Status)->String {
        switch s{case .matched:return "发音有证据";case .partial:return "部分音素缺失";case .unsupported:return "未找到匹配证据";case .unknown:return "无法判断"}
    }
    static func reason(_ value:ModelAlignmentDiagnostics.Reason)->String { value.localizedLabel }
    var body:some View {
        let _ = locale
        Form {
            Section(HapticL10n.raw("原歌词")) {
                Text(row.sourceLyric ?? row.fallbackLyric ?? HapticL10n.raw("无原文记录")).hapticSettingsInk()
                Text(HapticL10n.string("\(Self.clock(row.authoredStartMs)) · \(HapticL10n.raw(Self.disposition(row.disposition)))")).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)
                if let reason=row.fallbackReason ?? row.preflightReason {Text(Self.reason(reason)).hapticSettingsInk().foregroundStyle(.orange)}
                if let parts=row.unmatchedLanguageParts,!parts.isEmpty {Text(HapticL10n.string("词典未匹配：\(parts.joined(separator:"、"))")).hapticSettingsInk()}
            }
            if row.wordEvidence?.isEmpty != false {
                Section(HapticL10n.raw("逐字证据")) {Text(HapticL10n.raw("此行未记录发音证据（旧日志、未进入模型或推理中断）。不能判断漏了哪个字。 ",locale:locale)).hapticSettingsInk().foregroundStyle(.secondary)}
            } else {
                Section(HapticL10n.raw("最新各字证据汇总")) {
                    let latest=row.latestWordEvidence
                    let good=latest.filter{$0.status == .matched}.map(\.text).joined(separator:"、")
                    let missing=latest.filter{$0.status == .partial || $0.status == .unsupported}.map(\.text).joined(separator:"、")
                    let unknown=latest.filter{$0.status == .unknown}.map(\.text).joined(separator:"、")
                    Text(HapticL10n.string("找到：\(good.isEmpty ? HapticL10n.raw("无明确证据"):good)")).hapticSettingsInk().foregroundStyle(.green)
                    Text(HapticL10n.string("未充分确认：\(missing.isEmpty ? HapticL10n.raw("无明确漏字"):missing)")).hapticSettingsInk().foregroundStyle(.orange)
                    if !unknown.isEmpty {Text(HapticL10n.string("无法判断：\(unknown)")).hapticSettingsInk().foregroundStyle(.secondary)}
                }
            }
            ForEach(Array((row.wordEvidence ?? []).enumerated()),id:\.offset){i,attempt in
                Section(HapticL10n.string("第 \(i+1) 次声学分析 · \(ModelAlignmentDiagnostics.localizedScope(attempt.scope))")) {
                    Text(HapticL10n.string("切片 \(Self.clock(attempt.fromMs))–\(Self.clock(attempt.throughMs))")).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)
                    Text(HapticL10n.raw(attempt.decoderAccepted.map{$0 ? "声学路径通过（仍需最终时间校验）":"声学路径未通过"} ?? "没有有效路径，无法判断")).hapticSettingsInk()
                        .font(.caption).foregroundStyle(.secondary)
                    let good=attempt.words.filter{$0.status == .matched}.map(\.text).joined(separator:"、")
                    let missing=attempt.words.filter{$0.status == .partial || $0.status == .unsupported}.map(\.text).joined(separator:"、")
                    Text(HapticL10n.string("找到：\(good.isEmpty ? HapticL10n.raw("无已确认发音"):good)")).hapticSettingsInk().foregroundStyle(.green)
                    Text(HapticL10n.string("未充分确认：\(missing.isEmpty ? HapticL10n.raw("无明确漏字"):missing)")).hapticSettingsInk().foregroundStyle(.orange)
                    ForEach(Array(attempt.words.enumerated()),id:\.offset) {_,word in
                        VStack(alignment:.leading,spacing:4) {
                            HStack {Text(word.text).hapticSettingsInk();Spacer();Text(HapticL10n.raw(Self.status(word.status))).hapticSettingsInk().font(.caption).foregroundStyle(word.status == .matched ? Color.green:Color.secondary)}
                            if word.status != .unknown {Text(HapticL10n.string("音素证据 \(word.supportedPhones)/\(word.totalPhones)")).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)}
                            if let start=word.candidateStartMs,let end=word.candidateEndMs {Text(HapticL10n.string("候选位置 \(Self.clock(start))–\(Self.clock(end))")).hapticSettingsInk().font(.caption2).foregroundStyle(.secondary)}
                            if let missing=word.missingPhones,!missing.isEmpty {Text(HapticL10n.string("未匹配音素：\(missing.joined(separator:" "))")).hapticSettingsInk().font(.caption2).foregroundStyle(.orange)}
                        }
                    }
                }
            }
            Section(HapticL10n.raw("处理结果与补查")) {
                ForEach(Array(row.attempts.filter{[.lineAttempt,.boundaryRetry,.anchoredWordRepair,.anchoredUniformHighlight,.connectedBoundary,.linePreflight,.partialWordSaved,.midpointBoundaryRepair,.autoAnchorCompletion].contains($0.stage)}.enumerated()),id:\.offset){_,attempt in
                    VStack(alignment:.leading,spacing:4) {
                        Text(HapticL10n.string("\(attempt.stage.localizedLabel) · \(attempt.outcome.localizedLabel)")).hapticSettingsInk().font(.subheadline)
                        if let reason=attempt.reason {Text(Self.reason(reason)).hapticSettingsInk().font(.caption).foregroundStyle(.secondary)}
                    }
                }
            }
        }
        .hapticSettingsForm()
        .hapticSettingsDetailTitle(HapticL10n.string("歌词行 \(row.lineID+1)"))
    }
}
#endif
