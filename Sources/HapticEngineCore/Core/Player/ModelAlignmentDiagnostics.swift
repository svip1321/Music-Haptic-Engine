import Foundation

/// Bounded locally stored diagnostics. Callers supply fixed enums and numeric
/// metrics and safe relative paths. Only explicit original-fallback rows
/// can attach a short lyric excerpt to the locally exported report.
actor ModelAlignmentDiagnostics {
    enum Model: String, Codable, Sendable {
        case existingOnsetCalibration, uvr9482Original, kimVocal2, sofaMandarin, sofaKorean, sofaEnglish, sofaJapanese
    }
    enum Stage: String, Codable, Sendable, CaseIterable {
        case taskLifecycle
        case singingPlaybackCheck
        case singingStemWrite, sharedVocalBlocks, fullVocalTrack, connectedBoundary, anchoredWordRepair, anchoredUniformHighlight, partialWordSaved, midpointBoundaryRepair, terminalOnsetReview, autoAnchorCompletion, supplementContext, linePreflight, smoothedLyricDisplay
        case vocalAudioRead, vocalSignalPreparation, vocalInference, vocalAssembly, vocalScratchWrite
        case download, checksum, load, separation, pronunciation, alignment, timestampValidation, fallback, lineAttempt, headProbe, jointRetry, boundaryRetry, acousticRetry, existingCalibration, songAlignment, alignmentScratchCleanup, taskEnding, checkpointRead, checkpointWrite, longLineWindow, sidecarWrite, sidecarRead, lyricTimingUsed, vocalPointStarted
    }
    enum Outcome: String, Codable, Sendable, CaseIterable {
        case started, completed, skipped, cancelled, failed, deferred
    }
    enum Reason: String, Codable, Sendable, CaseIterable {
        case singingTrial, singingDeckUnavailable, singingRecordingUnavailable, singingRecordingUnreadable
        case singingCacheEmpty, singingNoPairForRecording, singingPairUnreadable, singingDurationMismatch
        case blankLyric, invalidAuthoredTimestamp, duplicateLyricLineID, duplicateAuthoredTimestamp
        case nonSungMetadata, invalidAuthoredWindow, missingPronunciationLexicon
        case reusedVocalBlocks, reusedFullVocalTrack, reusedValidatedLine, supplementBoundsConflict, shortAnchoredWindow, suspectNeighborAnchor, partialWordEvidence
        case noCompleteAudio, noLyrics, unchanged, instrumental, insufficientConfidence, weakBoundaryEvidence
        case insufficientSpace, network, authentication, integrityMismatch, incompatibleModel
        case backgroundPaused, foregroundResumed, userStoppedAlignment, backgroundPermissionGranted
        case invalidTimestamps, runtime, unreadableAudio, notStarted, noStoredMatch, continuedTaskExpiration, legacyTimeExpiration, leftForeground, userStoppedForeground, invalidSourceLine, unsupportedPronunciation, rejectedKoreanTiming, koreanLateOnset, koreanShortSyllable, lateVocalOnset, clippedVocalTail, compressedPronunciation
    }
    enum TimingSource: String, Codable, Sendable, CaseIterable { case modelPriority, authoredFallback }
    struct FailureDetail: Codable, Sendable {
        let domain: String
        let code: Int
        let tileIndex: Int?

        init(_ error: Error, tileIndex: Int? = nil) {
            let native = error as NSError
            // Export the numeric identity, never an NSError description/userInfo or path.
            let safeDomains = ["AVFoundationErrorDomain", "NSOSStatusErrorDomain",
                NSCocoaErrorDomain, NSPOSIXErrorDomain, "CoreAudioErrorDomain", "ONNXRuntime"]
            domain = safeDomains.contains(native.domain) ? native.domain : String(reflecting: type(of: error))
            code = native.code
            self.tileIndex = tileIndex
        }
    }
    /// Local-only stem details; no audio, lyrics, absolute path or account data.
    struct StemDetail: Codable, Sendable {
        let phase: String
        let songTitle: String
        let recordingKey: String
        let attributes: [String: String]
        let metrics: [String: Int64]
    }
    struct StemTrace: Sendable {
        let run: UUID
        let songTitle: String
        let recordingKey: String
        func note(_ phase: String, stage: Stage, outcome: Outcome = .started,
                  reason: Reason? = nil, attributes: [String: String] = [:],
                  metrics: [String: Int64] = [:], error: Error? = nil, tile: Int? = nil) async {
            await ModelAlignmentDiagnostics.shared.record(run: run, model: .kimVocal2,
                stage: stage, outcome: outcome, reason: reason,
                failureDetail: error.map { FailureDetail($0, tileIndex: tile) },
                stemDetail: .init(phase: phase, songTitle: String(songTitle.prefix(160)),
                    recordingKey: recordingKey, attributes: attributes, metrics: metrics))
        }
    }
    struct Entry: Codable, Sendable {
        let time: Date
        let run: UUID
        let model: Model
        let stage: Stage
        let outcome: Outcome
        let reason: Reason?
        let elapsedMs: Int?
        let inputCount: Int?
        let outputCount: Int?
        let relativeTimingFile: String?
        let timingSource: TimingSource?
        let recordingDigestReused: Bool?
        let lyricLineID: Int?
        let mediaStartMs: Int?
        var windowEndMs: Int? = nil
        var failureDetail: FailureDetail? = nil
        var stemDetail: StemDetail? = nil
    }
    struct LinePlan: Codable, Sendable {
        let lineID: Int
        let authoredStartMs: Int
    }
    struct WordEvidence: Codable, Sendable {
        enum Status:String,Codable,Sendable {case matched,partial,unsupported,unknown}
        let index:Int
        let text:String
        let status:Status
        let supportedPhones:Int
        let totalPhones:Int
        let missingPhones:[String]?
        let candidateStartMs:Int?
        let candidateEndMs:Int?
    }
    struct WordEvidenceAttempt:Codable,Sendable {
        let time:Date
        let scope:String
        let fromMs:Int
        let throughMs:Int
        let decoderAccepted:Bool?
        let words:[WordEvidence]
    }
    /// Use only the classifier's observed support from a proposed forced
    /// path. No path means unknown, never that every authored word is missing.
    static func wordEvidence(text:String,phonemes:[String],index:Int,range:Range<Int>,
                             intervals:[SOFAOnsetDecoder.Interval]?,initialMs:Int)->WordEvidence {
        let observed=intervals.map{Dictionary($0.map{($0.phoneIndex,$0)},uniquingKeysWith:{a,_ in a})}
        let matches=range.compactMap{observed?[$0]}.filter(\.acousticallySupported)
        let status:WordEvidence.Status
        if observed==nil {status = .unknown}
        else if matches.count==range.count && !range.isEmpty {status = .matched}
        else if matches.isEmpty {status = .unsupported}
        else {status = .partial}
        let missing:[String]?=observed==nil ? nil:range.enumerated().compactMap {i,p in
            observed?[p]?.acousticallySupported==true ? nil:(i<phonemes.count ? phonemes[i]:"?")
        }
        return .init(index:index,text:String(text.prefix(120)),status:status,supportedPhones:matches.count,totalPhones:range.count,
            missingPhones:missing,candidateStartMs:matches.first.map{initialMs+Int(($0.start*1000).rounded())},
            candidateEndMs:matches.last.map{initialMs+Int(($0.end*1000).rounded())})
    }

    struct LineDetail: Codable, Sendable {
        let lineID: Int
        let authoredStartMs: Int
        var disposition: String
        var sourceLyric:String? = nil
        var wordEvidence:[WordEvidenceAttempt]? = nil
        var pendingWords:[String]? = nil
        var preflightReason: Reason?
        var routedModels: [Model]?
        var unmatchedLanguageParts: [String]?
        var fallbackReason: Reason?
        var fallbackLyric: String?
        var koreanTimingDiagnostic: MusicKoreanTimingSafety.Diagnostic?
        var timingSource: TimingSource?
        var attempts: [Attempt] = []
        var latestWordEvidence:[WordEvidence] {
            var byIndex:[Int:WordEvidence]=[:]
            for attempt in wordEvidence ?? [] {
                if attempt.scope != "local" {byIndex.removeAll(keepingCapacity:true)}
                for word in attempt.words {byIndex[word.index]=word}
            }
            return byIndex.values.sorted{$0.index<$1.index}
        }
    }
    struct Attempt: Codable, Sendable {
        let time: Date
        let stage: Stage
        let outcome: Outcome
        let reason: Reason?
        let inputCount: Int?
        let outputCount: Int?
        let fromMs: Int?
        let throughMs: Int?
        let pairedLineID: Int?
        var elapsedMs: Int? = nil
        var model: Model? = nil
        var failureDetail: FailureDetail? = nil
    }
    struct SongDetail: Codable, Sendable {
        let run: UUID
        let model: Model
        let startedAt: Date
        var songTitle:String? = nil
        var completedAt: Date?
        var result: Outcome
        var failure: Reason?
        var interruption: Reason?
        var persistedCheckpointLineIDs: [Int] = []
        var publishedLineIDs: [Int] = []
        var publishedFallbackLineIDs: [Int]?
        var rows: [LineDetail]
        var uncommittedLineIDs: [Int] {
            let committed = Set(publishedLineIDs).union(publishedFallbackLineIDs ?? [])
            return rows.filter { !committed.contains($0.lineID) }.map(\.lineID)
        }
    }
    struct Export: Codable {
        let schemaVersion: Int
        let exportedAt: Date
        let appVersion: String
        let build: String
        let systemVersion: String
        let entries: [Entry]
        let latestSong: SongDetail?
        let previousSongs: [SongDetail]?
        let unpublishedLineIDs: [Int]?
        // Optional localized dictionary; raw schema identifiers, timings, lyrics and evidence remain unchanged.
        let diagnosticLanguage: String?
        let diagnosticLabels: [String: [String: String]]?
    }

    static let shared = ModelAlignmentDiagnostics()
    private let limit: Int
    private let url: URL
    private var entries: [Entry]?
    private var recentDetail: SongDetail?
    private var olderDetails: [SongDetail]?
    private var detailedIndex: [Int: Int] = [:]
    private var writesPending = 0
    private var detailURL: URL { url.deletingLastPathComponent().appendingPathComponent("latest-song-detail-v1.json") }

    private var olderDetailURL: URL { url.deletingLastPathComponent().appendingPathComponent("recent-song-details-v1.json") }

    private func loadOlderDetails() -> [SongDetail] {
        if let olderDetails { return olderDetails }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let data = try? Data(contentsOf: olderDetailURL)
        let history = data.flatMap { $0.count <= 2_000_000 ? try? d.decode([SongDetail].self, from: $0) : nil } ?? []
        return Array(history.suffix(3))
    }

    init(url: URL? = nil, limit: Int = 300) {
        self.limit = max(1, min(limit, 1_000))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.url = url ?? support
            .appendingPathComponent(HapticEngineIdentity.namespace + "/ModelDiagnostics", isDirectory: true)
            .appendingPathComponent("alignment-events.json")
    }

    func beginSongDetails(run: UUID, model: Model, plans: [LinePlan],songTitle:String?=nil) {
        let reader = JSONDecoder(); reader.dateDecodingStrategy = .iso8601
        let prior = recentDetail ?? (try? Data(contentsOf: detailURL)).flatMap { try? reader.decode(SongDetail.self, from: $0) }
        if let prior, prior.run != run {
            var history = loadOlderDetails().filter { $0.run != prior.run }
            history.append(prior)
            history = Array(history.suffix(3))
            while history.count > 0, let data = try? encoder.encode(history) {
                if data.count <= 2_000_000 {
                    try? data.write(to: olderDetailURL, options: .atomic)
                    break
                }
                history.removeFirst()
            }
            olderDetails = history
        }
        let array = plans.prefix(10_000)
        recentDetail = .init(run: run, model: model, startedAt: .now, songTitle:songTitle.map{String($0.prefix(180))},result: .started,
                             rows: array.map { .init(lineID: $0.lineID, authoredStartMs: $0.authoredStartMs,
                                                     disposition: "notStarted") })
        var counts: [Int: Int] = [:]
        for plan in array { counts[plan.lineID, default: 0] += 1 }
        detailedIndex = [:]
        for (index, plan) in array.enumerated() where counts[plan.lineID] == 1 {
            detailedIndex[plan.lineID] = index
        }
        persistDetail(force: true)
    }

    func prepareSongDetails(run: UUID, validIDs: Set<Int>, plannedIDs: Set<Int>) {
        guard recentDetail?.run == run, let indices = recentDetail?.rows.indices else { return }
        for i in indices {
            guard let id = recentDetail?.rows[i].lineID else { continue }
            if !validIDs.contains(id) || detailedIndex[id] == nil {
                recentDetail?.rows[i].preflightReason = .invalidSourceLine
                recentDetail?.rows[i].disposition = "notEligible"
            } else if !plannedIDs.contains(id) {
                recentDetail?.rows[i].preflightReason = .unsupportedPronunciation
                recentDetail?.rows[i].disposition = "notEligible"
            }
        }
        persistDetail(force: true)
    }

    func notePreflight(run: UUID, lineID: Int, model: Model, routedModels: [Model], reason: Reason?,
                       text: String, unmatchedParts: [String] = []) {
        guard recentDetail?.run == run, let indices = recentDetail?.rows.indices else { return }
        let targets = detailedIndex[lineID].map { [$0] } ?? indices.filter { recentDetail?.rows[$0].lineID == lineID }
        for i in targets {
            recentDetail?.rows[i].sourceLyric=String(text.prefix(240))
            recentDetail?.rows[i].routedModels = routedModels.isEmpty ? [model] : routedModels
            if !unmatchedParts.isEmpty {
                recentDetail?.rows[i].unmatchedLanguageParts = unmatchedParts.prefix(8).map { String($0.prefix(120)) }
            }
            if let reason {
                recentDetail?.rows[i].preflightReason = reason
                recentDetail?.rows[i].fallbackReason = reason
                recentDetail?.rows[i].fallbackLyric = String(text.prefix(240))
                recentDetail?.rows[i].disposition = "notEligible"
                recentDetail?.rows[i].timingSource = .authoredFallback
                let attempt = Attempt(time: .now, stage: .linePreflight, outcome: .skipped, reason: reason,
                                      inputCount: nil, outputCount: nil, fromMs: recentDetail?.rows[i].authoredStartMs,
                                      throughMs: nil, pairedLineID: nil, model: model)
                recentDetail?.rows[i].attempts.append(attempt)
            }
        }
        persistDetail(force: false)
    }

    func noteWordEvidence(run:UUID,lineID:Int,scope:String,fromMs:Int,throughMs:Int,accepted:Bool?,words:[WordEvidence]) {
        guard recentDetail?.run==run,let i=detailedIndex[lineID] else{return}
        var attempts=recentDetail?.rows[i].wordEvidence ?? []
        attempts.append(.init(time:.now,scope:scope,fromMs:fromMs,throughMs:throughMs,decoderAccepted:accepted,words:Array(words.prefix(90))))
        // Retain the bounded latest attempts for a line, including failed
        // acoustic paths rather than only its final authored fallback.
        if attempts.count>8 {attempts.removeFirst(attempts.count-8)}
        recentDetail?.rows[i].wordEvidence=attempts
        persistDetail(force:false)
    }

    func notePartialWords(run:UUID,lineID:Int,words:[String]) {
        guard recentDetail?.run==run,let i=detailedIndex[lineID] else{return}
        recentDetail?.rows[i].pendingWords=words.prefix(90).map{String($0.prefix(120))}
        persistDetail(force:false)
    }

    func songLogs()->[SongDetail] {
        let reader=JSONDecoder();reader.dateDecodingStrategy = .iso8601
        let active=recentDetail ?? (try? Data(contentsOf:detailURL)).flatMap{try? reader.decode(SongDetail.self,from:$0)}
        let previous=loadOlderDetails().filter{$0.run != active?.run}.reversed()
        return (active.map{[$0]} ?? [])+Array(previous)
    }

    func noteKoreanTimingDiagnostic(run: UUID, lineID: Int, diagnostic: MusicKoreanTimingSafety.Diagnostic) {
        guard recentDetail?.run == run, let i = detailedIndex[lineID] else { return }
        recentDetail?.rows[i].koreanTimingDiagnostic = diagnostic
        persistDetail(force: true)
    }

    func noteOriginalFallback(run: UUID, lineID: Int, text: String, reason: Reason) {
        guard recentDetail?.run == run, let i = detailedIndex[lineID] else { return }
        recentDetail?.rows[i].disposition = "originalFallback"
        recentDetail?.rows[i].fallbackReason = reason
        recentDetail?.rows[i].fallbackLyric = String(text.prefix(240))
        recentDetail?.rows[i].timingSource = .authoredFallback
        persistDetail(force: false)
    }

    func checkpointDetails(run: UUID, lineIDs: [Int], resumed: Bool = false) {
        guard recentDetail?.run == run else { return }
        recentDetail?.persistedCheckpointLineIDs = lineIDs.sorted()
        if resumed {
            for id in lineIDs {
                if let i = detailedIndex[id] { recentDetail?.rows[i].disposition = "recoveredCheckpoint" }
            }
        }
        persistDetail(force: true)
    }

    func publishedDetails(run: UUID, lineIDs: [Int], fallbackIDs: [Int] = []) {
        guard recentDetail?.run == run else { return }
        recentDetail?.publishedLineIDs = lineIDs.sorted()
        recentDetail?.publishedFallbackLineIDs = fallbackIDs.sorted()
        persistDetail(force: true)
    }

    private func appendDetail(run: UUID, model: Model, stage: Stage, outcome: Outcome,
                              reason: Reason?, lineID: Int?, inputCount: Int?, outputCount: Int?,
                              fromMs: Int?, throughMs: Int?, pairedLineID: Int?, elapsedMs: Int?, failureDetail: FailureDetail?) {
        if stage == .taskEnding, recentDetail?.model == model, recentDetail?.result == .started {
            recentDetail?.interruption = reason
            persistDetail(force: true)
        }
        guard recentDetail?.run == run else { return }
        if stage == .songAlignment && outcome != .started {
            recentDetail?.result = outcome
            recentDetail?.failure = reason
            recentDetail?.completedAt = .now
            persistDetail(force: true)
        }
        guard let lineID, let i = detailedIndex[lineID], let prior = recentDetail?.rows[i].attempts.count else { return }
        if prior < 64 {
            recentDetail?.rows[i].attempts.append(.init(time: .now, stage: stage, outcome: outcome,
                reason: reason, inputCount: inputCount, outputCount: outputCount, fromMs: fromMs,
                throughMs: throughMs, pairedLineID: pairedLineID, elapsedMs: elapsedMs, model: model, failureDetail: failureDetail))
        }
        let old = recentDetail?.rows[i].disposition
        if stage == .lineAttempt {
            switch outcome {
            case .deferred: break
            case .started: recentDetail?.rows[i].disposition = "processing"
            case .completed: recentDetail?.rows[i].disposition = "validated"
            case .cancelled: recentDetail?.rows[i].disposition = "interrupted"
            default: recentDetail?.rows[i].disposition = "notAligned"
            }
        } else if stage == .partialWordSaved && outcome == .completed {
            recentDetail?.rows[i].disposition="partialWords"
            recentDetail?.rows[i].fallbackReason = .partialWordEvidence
        } else if stage == .jointRetry && outcome == .completed {
            recentDetail?.rows[i].disposition = "validatedJoint"
        } else if old == "processing" && outcome == .cancelled {
            recentDetail?.rows[i].disposition = "interrupted"
        }
        persistDetail(force: false)
    }

    private func persistDetail(force: Bool) {
        writesPending += 1
        guard force || writesPending >= 8, let recentDetail else { return }
        do {
            try FileManager.default.createDirectory(at: detailURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(recentDetail).write(to: detailURL, options: .atomic)
            writesPending = 0
        } catch { }
    }

    func record(run: UUID, model: Model, stage: Stage, outcome: Outcome, reason: Reason? = nil,
                elapsedMs: Int? = nil, inputCount: Int? = nil, outputCount: Int? = nil,
                relativeTimingFile: String? = nil, timingSource: TimingSource? = nil,
                recordingDigestReused: Bool? = nil, lyricLineID: Int? = nil, mediaStartMs: Int? = nil,
                windowEndMs: Int? = nil, pairedLineID: Int? = nil,
                detailRun: UUID? = nil, stageDetailLineID: Int? = nil, failureDetail: FailureDetail? = nil,
                stemDetail: StemDetail? = nil) {
        appendDetail(run: detailRun ?? run, model: model, stage: stage, outcome: outcome, reason: reason,
                    lineID: stageDetailLineID ?? lyricLineID, inputCount: inputCount, outputCount: outputCount,
                    fromMs: mediaStartMs, throughMs: windowEndMs, pairedLineID: pairedLineID, elapsedMs: elapsedMs, failureDetail: failureDetail)
        var next = load()
        next.append(Entry(time: Date(), run: run, model: model, stage: stage, outcome: outcome,
                          reason: reason, elapsedMs: elapsedMs.map { max(0, $0) },
                          inputCount: inputCount.map { max(0, $0) }, outputCount: outputCount.map { max(0, $0) },
                          relativeTimingFile: relativeTimingFile.flatMap {
                              $0.range(of: #"^lyric/aligned/[a-f0-9]{64}-[a-f0-9]{64}\.json$"#, options: .regularExpression) != nil ? $0 : nil
                          }, timingSource: timingSource, recordingDigestReused: recordingDigestReused,
                          lyricLineID: stageDetailLineID ?? lyricLineID, mediaStartMs: mediaStartMs,
                          windowEndMs: windowEndMs, failureDetail: failureDetail, stemDetail: stemDetail))
        if next.count > limit { next.removeFirst(next.count - limit) }
        entries = next
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var target = url
            try encoder.encode(next).write(to: target, options: [.atomic])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? target.setResourceValues(values)
        } catch {
            // Nonessential diagnostics must not break playback or alignment.
        }
    }

    func export(appVersion: String, build: String) throws -> Data {
        let reader = JSONDecoder()
        reader.dateDecodingStrategy = .iso8601
        let onDisk = (try? Data(contentsOf: detailURL)).flatMap { try? reader.decode(SongDetail.self, from: $0) }
        let details = recentDetail ?? onDisk
        let report = Export(schemaVersion: 3, exportedAt: Date(), appVersion: appVersion, build: build,
                            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            entries: load(), latestSong: details, previousSongs: loadOlderDetails(), unpublishedLineIDs: details?.uncommittedLineIDs,
                            diagnosticLanguage: HapticL10n.language.resolved.rawValue,
                            diagnosticLabels: Self.localizedDiagnosticLabels())
        let format = encoder
        format.outputFormatting = (details?.rows.count ?? 0) > 120 ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
        return try format.encode(report)
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private func load() -> [Entry] {
        if let entries { return entries }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), data.count <= 2_000_000,
              let history = try? decoder.decode([Entry].self, from: data) else { return [] }
        let recent = Array(history.suffix(limit))
        entries = recent
        return recent
    }
}


extension ModelAlignmentDiagnostics.Stage {
    var localizedLabel: String { HapticL10n.raw("diagnostic.stage." + rawValue) }
}
extension ModelAlignmentDiagnostics.Outcome {
    var localizedLabel: String { HapticL10n.raw("diagnostic.outcome." + rawValue) }
}
extension ModelAlignmentDiagnostics.TimingSource {
    var localizedLabel: String { HapticL10n.raw("diagnostic.timing." + rawValue) }
}
extension ModelAlignmentDiagnostics.Reason {
    var localizationKey: String {
        switch self {
        case .weakBoundaryEvidence,.insufficientConfidence:return "声学证据不足"
        case .clippedVocalTail:return "句尾截断"
        case .shortAnchoredWindow:return "局部区间不足240毫秒，转为锚点保底"
        case .suspectNeighborAnchor:return "相邻句已保存边界异常，重新核对"
        case .partialWordEvidence:return "保留有证据字，少数发音待补齐"
        case .lateVocalOnset,.koreanLateOnset:return "句首起音偏晚"
        case .compressedPronunciation,.koreanShortSyllable:return "发音时长被压缩"
        case .missingPronunciationLexicon,.unsupportedPronunciation:return "发音词典不支持"
        case .supplementBoundsConflict:return "与前后句边界冲突"
        case .invalidTimestamps:return "时间戳未通过校验"
        case .unreadableAudio:return "人声轨读取失败"
        case .reusedValidatedLine:return "复用已确认行"
        default:return "diagnostic.reason." + rawValue
        }
    }
    var localizedLabel: String { HapticL10n.raw(localizationKey) }
}
extension ModelAlignmentDiagnostics {
    static func localizedScope(_ value: String) -> String {
        switch value {
        case "joint": HapticL10n.raw("连唱")
        case "local": HapticL10n.raw("局部补查")
        case "extended": HapticL10n.raw("扩窗补查")
        case "autoNeighbor": HapticL10n.raw("自动邻句补齐")
        default: HapticL10n.raw("整句")
        }
    }
    static func localizedDiagnosticLabels() -> [String: [String: String]] {
        ["stage": Dictionary(uniqueKeysWithValues: Stage.allCases.map { ($0.rawValue,$0.localizedLabel) }),
         "outcome": Dictionary(uniqueKeysWithValues: Outcome.allCases.map { ($0.rawValue,$0.localizedLabel) }),
         "reason": Dictionary(uniqueKeysWithValues: Reason.allCases.map { ($0.rawValue,$0.localizedLabel) }),
         "timingSource": Dictionary(uniqueKeysWithValues: TimingSource.allCases.map { ($0.rawValue,$0.localizedLabel) }),
         "scope": Dictionary(uniqueKeysWithValues: ["joint","local","extended","autoNeighbor","line","full"].map { ($0,localizedScope($0)) }),
         "disposition": ["validated":"已校验","validatedJoint":"已校验","partialWords":"保留已确认字 · 部分待补齐","originalFallback":"未通过，使用原时间","notAligned":"未对齐","notEligible":"不符合分析条件","recoveredCheckpoint":"复用已保存结果","processing":"处理中","interrupted":"中断","pending":"尚未处理"].mapValues { HapticL10n.raw($0) },
         "wordStatus": ["matched":"发音有证据","partial":"部分音素缺失","unsupported":"未找到匹配证据","unknown":"无法判断"].mapValues { HapticL10n.raw($0) }]
    }
}
