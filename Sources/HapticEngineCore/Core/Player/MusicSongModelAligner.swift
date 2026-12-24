#if os(iOS)
import CryptoKit
import Foundation

/// Manual alignment of one verified local recording. Failed lines stay authored.
actor MusicSongModelAligner {
    enum Failure: Error { case noEligibleLines, nothingAligned, recordingChanged, missingDictionary, invalidDictionary }
    static let englishDictionary = MusicEnglishPronunciation.filename

    /// Use only the original lyric. The explicit choices handle ambiguous
    /// all-kanji Japanese and English written in non-Latin scripts.
    static func language(for lines: [Line]) -> MusicSOFALanguage {
        var kana = 0, hangul = 0, han = 0, latin = 0
        for line in lines.prefix(300) {
            for scalar in line.text.unicodeScalars.prefix(200) {
                switch scalar.value {
                case 0x3041...0x309F, 0x30A1...0x30FF, 0xFF66...0xFF9D: kana += 1
                case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3131...0x318E: hangul += 1
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0x20000...0x323AF: han += 1
                case 65...90, 97...122: latin += 1
                default: break
                }
            }
        }
        if hangul > 0 && hangul >= kana + han && hangul >= max(1, latin / 5) { return .ko }
        if kana > 0 && kana >= hangul && (kana + han) >= max(1, latin / 5) { return .ja }
        if han > 0 && han >= max(1, latin / 4) { return .zh }
        if hangul > kana && hangul * 3 >= latin { return .ko }
        if kana > 0 && (kana + han) * 3 >= latin { return .ja }
        return latin > 0 ? .en : .zh
    }

    struct Line: Codable, Equatable, Sendable {
        let id: Int
        let startMs: Int
        let text: String
        var authoredEndMs: Int? = nil
        // The window hint isn't part of the sidecar source key. This
        // preserves r190-r192 saved results on the exact same recording.
        private enum CodingKeys: String, CodingKey { case id, startMs, text }
    }

    struct Result: Sendable {
        let rows: [Int: [MusicAlignmentSidecar.Word]]
        let language: MusicSOFALanguage
        let relativePath: String?
        let run: UUID
        var recordingDigest: String? = nil
        var totalLines: Int? = nil
        var originalFallback = Set<Int>()
        var isCheckpoint = false
        var continuation: MusicAlignmentSidecar.Setup? = nil

        var isFullyExact: Bool {
            !isCheckpoint && !rows.isEmpty && totalLines == rows.count && originalFallback.isEmpty &&
                rows.values.allSatisfy { $0.allSatisfy { $0.separatedVocalPointsMs == nil } }
        }

        var completedLineCount:Int {rows.values.filter(MusicAlignmentSidecarStore.isConfirmed).count}
        var isFullyCompleted:Bool {
            MusicAlignmentSidecarStore.allRowsCompleted(total:totalLines,rows:Array(rows.values),fallback:originalFallback,isCheckpoint:isCheckpoint)
        }
    }

    private let store = MusicAlignmentSidecarStore()

    static func source(_ recording: URL, lines: [Line]) throws -> MusicAlignmentSidecar.Source {
        .init(recordingSHA256: try MusicAlignmentAudioClip.fingerprint(recording),
              authoredLyricsSHA256: try lyricsFingerprint(lines))
    }

    private static func lyricsFingerprint(_ lines: [Line]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(lines)).map { String(format: "%02x", $0) }.joined()
    }

    private static func authors(lines: [Line], durationMs: Int) -> [MusicAlignmentSidecar.AuthorLine] {
        guard (1...7_200_000).contains(durationMs), (1...10_000).contains(lines.count) else { return [] }
        let sorted = lines.filter { (0..<durationMs).contains($0.startMs) }.sorted { $0.startMs < $1.startMs }
        let countByID = Dictionary(grouping: sorted, by: \.id)
        let countByStart = Dictionary(grouping: sorted, by: \.startMs)
        return sorted.indices.compactMap { index -> MusicAlignmentSidecar.AuthorLine? in
            let line = sorted[index]
            guard countByID[line.id]?.count == 1, countByStart[line.startMs]?.count == 1,
                  MusicAlignmentBadgePolicy.countedLyric(line.text)
            else { return nil }
            let previousStart = index > 0 ? sorted[index-1].startMs : 0
            let nextStart = index+1 < sorted.count ? sorted[index+1].startMs : durationMs
            let earliest = max(previousStart + (index > 0 ? 1 : 0), line.startMs - MusicLyricAlignmentWindow.acousticExtensionMs)
            // A sidecar may accept a verified acoustic tail beyond an authored
            // anchor, but never beyond the next-next anchor or the recording.
            let nextNext = index+2 < sorted.count ? sorted[index+2].startMs : durationMs
            let latest = min(durationMs,nextNext,nextStart+MusicLyricAlignmentWindow.acousticExtensionMs,
                             line.startMs+MusicLyricAlignmentWindow.maximumWindowMs)
            guard latest > max(earliest, line.startMs) else { return nil }
            return .init(id: line.id, text: line.text, earliestMs: earliest, latestMs: latest)
        }
    }

    func cached(recording: URL, lines: [Line], durationMs: Int,
                preferredContinuationModel: MusicVocalModel? = nil) async throws -> Result {
        let lyricsHash = try Self.lyricsFingerprint(lines)
        let run = UUID()
        guard await store.hasCandidate(authoredLyricsSHA256: lyricsHash) else {
            try Task.checkCancellation()
            return .init(rows: [:], language: Self.language(for: lines), relativePath: nil, run: run)
        }
        let verified = try await MusicReplayFingerprint.shared.resolve(recording) { url in
            try MusicAlignmentAudioClip.fingerprint(url)
        }
        let key = MusicAlignmentSidecar.Source(recordingSHA256: verified.digest, authoredLyricsSHA256: lyricsHash)
        let authors = Self.authors(lines: lines, durationMs: durationMs)
        let continuation = await store.continuationSetup(expected: key, authors: authors, durationMs: durationMs,
            preferredSeparatorID: preferredContinuationModel?.separatorID)
        let cached = await store.loadForPlayback(expected: key, authors: authors, durationMs: durationMs,
                                                preferredLanguage: continuation?.language)
        let loaded = cached?.result
        let language = loaded.flatMap { MusicSOFALanguage(rawValue: $0.language) } ?? Self.language(for: lines)
        await ModelAlignmentDiagnostics.shared.record(run: run, model: language.diagnostic,
            stage: cached?.checkpoint == true ? .checkpointRead : .sidecarRead,
            outcome: loaded == nil ? .skipped : .completed, reason: loaded == nil ? .noStoredMatch : nil,
            outputCount: loaded?.rows.count ?? 0, relativeTimingFile: cached?.relativePath ?? MusicAlignmentSidecar.relativePath(key),
            timingSource: loaded?.rows.isEmpty == false ? .modelPriority : .authoredFallback,
            recordingDigestReused: verified.reused)
        return .init(rows: loaded?.rows ?? [:], language: language, relativePath: cached?.relativePath, run: run,
                     totalLines: Self.expectedLines(lines), originalFallback: loaded?.originalFallback ?? [],
                     isCheckpoint: cached?.checkpoint == true, continuation: continuation)
    }

    private static func expectedLines(_ lines: [Line]) -> Int {
        lines.filter { MusicAlignmentBadgePolicy.countedLyric($0.text) }.count
    }

    private static func needsTerminalReview(_ words:[MusicAlignmentSidecar.Word])->Bool {
        guard words.count>=2,MusicAlignmentSidecarStore.isConfirmed(words),let last=words.last,last.terminalReviewed != true,
              last.anchoredUniformStartMs==nil else{return false}
        let previous=words[words.count-2]
        guard previous.anchoredUniformStartMs==nil else{return false}
        return MusicLyricAlignmentWindow.terminalPairNeedsReview(previousDuration:previous.endMs-previous.startMs,
            lastDuration:last.endMs-last.startMs,gap:last.startMs-previous.endMs)
    }

    func run(recording: URL, lines: [Line], durationMs: Int, directory: URL, language: MusicSOFALanguage, vocalModel: MusicVocalModel,
             intent: MusicAlignmentSidecarStore.Intent = .resume,songTitle:String?=nil,
             waitForForeground: @escaping @Sendable () async throws -> Void = { try Task.checkCancellation() },
             progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> Result {
        let log = ModelAlignmentDiagnostics.shared
        let job = UUID()
        let started = ContinuousClock.now
        let model = language.diagnostic
        await log.beginSongDetails(run: job, model: model,
                                   plans: lines.map { .init(lineID: $0.id, authoredStartMs: $0.startMs) },songTitle:songTitle)
        await log.record(run: job, model: model, stage: .songAlignment, outcome: .started, inputCount: lines.count)
        do {
            try await waitForForeground()
            let authorList = Self.authors(lines: lines, durationMs: durationMs)
            let invalidLines = lines.filter { (0..<durationMs).contains($0.startMs) }
            let idOccurrences = Dictionary(grouping: invalidLines, by: \.id)
            let timeOccurrences = Dictionary(grouping: invalidLines, by: \.startMs)
            func excludedReason(_ line: Line) -> ModelAlignmentDiagnostics.Reason {
                if line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .blankLyric }
                if !(0..<durationMs).contains(line.startMs) { return .invalidAuthoredTimestamp }
                if (idOccurrences[line.id]?.count ?? 0) > 1 { return .duplicateLyricLineID }
                if (timeOccurrences[line.startMs]?.count ?? 0) > 1 { return .duplicateAuthoredTimestamp }
                if line.text.range(of: #"^\s*(?:男声|女声|合唱|全体|男|女|合|众)\s*[:：]"#,
                                   options: .regularExpression) != nil { return .nonSungMetadata }
                return .invalidAuthoredWindow
            }
            let authoredStarts = Dictionary(lines.map { ($0.id, $0.startMs) }, uniquingKeysWith: { first, _ in first })
            let byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let sorted = lines.filter { (0..<durationMs).contains($0.startMs) }.sorted { $0.startMs < $1.startMs }
            var nextStart: [Int: Int] = [:]
            for (a, b) in zip(sorted, sorted.dropFirst()) { nextStart[a.id] = b.startMs }

            let key = try Self.source(recording, lines: lines)
            let previousSidecar = await store.load(expected: key, authors: authorList, durationMs: durationMs)
            let separatorID = vocalModel.separatorID
            let currentSeparatorSidecar = previousSidecar.flatMap { $0.separatorID == separatorID ? $0 : nil }
            let seed: MusicAlignmentSidecarStore.Loaded?
            switch intent {
            case .restart: seed = nil
            case .resume: seed = currentSeparatorSidecar?.language == language.rawValue ? currentSeparatorSidecar : nil
            case .supplement:
                seed = await store.supplementalBase(expected: key, language: language.rawValue,
                    authors: authorList, durationMs: durationMs)
            }
            let sameLanguageRows = seed?.rows ?? [:]
            let savedCheckpoint: MusicAlignmentSidecarStore.Loaded?
            if case .restart = intent { savedCheckpoint = nil }
            else {
                savedCheckpoint = await store.checkpointResult(expected: key, language: language.rawValue,
                    separatorID: separatorID, authors: authorList, durationMs: durationMs)
            }
            let recovered = savedCheckpoint?.rows ?? [:]
            let setup = MusicAlignmentSidecar.Setup(source: key, language: language.rawValue,
                separatorID: separatorID, sofaModelSHA256: language.fingerprint.model)
            let oldSetup = await store.continuationSetup(expected: key, authors: authorList, durationMs: durationMs)
            let isLanguageCorrection = oldSetup.map { $0.language != language.rawValue } ?? false
            if oldSetup == nil || oldSetup?.separatorID != separatorID || isLanguageCorrection {
                try? await store.rememberSetup(setup, replacing: true)
            }
            // A song job owns one verified human-only analysis track. It
            // never exports a singing pair or overwrites an existing pair.
            let inference = MusicAlignmentInference(vocalModel: vocalModel, waitForForeground: waitForForeground)
            var encounteredLocalVocalFailure = false
            let total = Self.expectedLines(lines)
            if let seed, total > 0, sameLanguageRows.count == total, seed.originalFallback.isEmpty,
               sameLanguageRows.values.allSatisfy(MusicAlignmentSidecarStore.isConfirmed),
               !sameLanguageRows.values.contains(where:Self.needsTerminalReview),
               previousSidecar?.language == language.rawValue,
               previousSidecar?.rows == sameLanguageRows {
                let path = MusicAlignmentSidecar.relativePath(key)
                await progress(985, 1000)
                await log.publishedDetails(run: job, lineIDs: Array(sameLanguageRows.keys))
                await log.record(run: job, model: model, stage: .songAlignment, outcome: .completed,
                                 reason: .reusedValidatedLine, outputCount: sameLanguageRows.count,
                                 relativeTimingFile: path, timingSource: .modelPriority)
                await progress(1000, 1000)
                return .init(rows: sameLanguageRows, language: language, relativePath: path, run: job,
                             recordingDigest: key.recordingSHA256, totalLines: total, continuation: setup)
            }
            // run() is entered only from a new manual request. The foreground
            // gate resumes the same worker, so it cannot retry a failed row.
            let priorResults = sameLanguageRows.merging(recovered) { first, retry in
                MusicAlignmentSidecarStore.isConfirmed(first) ? first : retry
            }
            var confirmed = priorResults.filter { MusicAlignmentSidecarStore.isConfirmed($0.value) }
            var attemptedFallback = (savedCheckpoint?.originalFallback ?? []).union(seed?.originalFallback ?? [])
            let neighbors = Dictionary(sorted.indices.map { index in
                (sorted[index].id, (
                    before: index > 0 ? sorted[index - 1].id : nil,
                    after: index + 1 < sorted.count ? sorted[index + 1].id : nil
                ))
            }, uniquingKeysWith: { first, _ in first })

            // Load the verified English lexicon once, only when a line needs it.
            var english: [String: [String]]?
            func groups(_ text: String, _ language: MusicSOFALanguage) -> [MusicAlignmentInference.Group]? {
                if language == .en, english == nil {
                    english = (try? Self.loadEnglishDictionary(directory)) ?? [:]
                }
                guard let result = Self.pronunciation(text, language: language, english: english ?? [:]),
                      result.map(\.text).joined() == text else { return nil }
                return result
            }
            typealias Segment = MusicAlignmentInference.LanguageSegment
            struct RomanVocabulary:Decodable {let language:String;let vocabularySize:Int;let phonemes:[String:Int]}
            var vocabularies:[MusicSOFALanguage:Set<String>]=[:]
            func allowedPhones(_ raw:String,_ phones:[String])->Bool {
                guard let lang=MusicSOFALanguage(rawValue:raw) else{return false}
                if vocabularies[lang]==nil {
                    let url=directory.appendingPathComponent("SOFA-\(raw)-config.json")
                    if let data=try? Data(contentsOf:url),data.count<=65_536,
                       (try? MusicModelAssets.verify(url:url,bytes:data.count,sha:lang.fingerprint.config))==true,
                       let cfg=try? JSONDecoder().decode(RomanVocabulary.self,from:data),cfg.language==raw,
                       (2...256).contains(cfg.vocabularySize) {
                        vocabularies[lang]=Set(cfg.phonemes.filter{(1..<cfg.vocabularySize).contains($0.value)}.keys)
                    } else {vocabularies[lang]=[]}
                }
                return phones.allSatisfy{vocabularies[lang]?.contains($0)==true}
            }
            func adaptiveRoman(_ text:String)->[Segment]? {
                if english==nil {english=(try? Self.loadEnglishDictionary(directory)) ?? [:]}
                guard let units=MusicRomanVocalization.units(text,primary:language.rawValue,english:english ?? [:],vocabulary:allowedPhones,allowTypoRepair:true) else{return nil}
                var result:[Segment]=[]
                for unit in units {
                    guard let selected=MusicSOFALanguage(rawValue:unit.language) else{return nil}
                    let group=MusicAlignmentInference.Group(text:unit.text,phonemes:unit.phones,joinsPriorDisplayWord:unit.joinsPriorDisplayWord)
                    if let last=result.last,last.language==selected {result[result.count-1] = .init(language:selected,groups:last.groups+[group])}
                    else {result.append(.init(language:selected,groups:[group]))}
                }
                return result
            }
            func merged(_ parts:[Segment])->[Segment] {
                var combined:[Segment]=[]
                for segment in parts {
                    if let last=combined.last,last.language==segment.language {
                        combined[combined.count-1] = .init(language:last.language,groups:last.groups+segment.groups)
                    } else {combined.append(segment)}
                }
                return combined
            }
            func projected(_ original:String,_ segments:[Segment])->[Segment]? {
                let all=segments.flatMap(\.groups)
                guard let pieces=MusicPronunciationAdaptation.originalPieces(original,normalizedParts:all.map(\.text)) else{return nil}
                var cursor=0;var result:[Segment]=[]
                for segment in segments {
                    var repaired:[MusicAlignmentInference.Group]=[]
                    for g in segment.groups {
                        repaired.append(.init(text:pieces[cursor],phonemes:g.phonemes,startOffsets:g.startOffsets,joinsPriorDisplayWord:g.joinsPriorDisplayWord));cursor+=1
                    }
                    result.append(.init(language:segment.language,groups:repaired))
                }
                return result
            }
            func vocabularyAllows(_ parts:[Segment])->Bool {
                parts.allSatisfy{segment in segment.groups.allSatisfy{allowedPhones(segment.language.rawValue,$0.phonemes)}}
            }
            func resolve(_ text:String,_ preferred:MusicSOFALanguage,allowHanAlternate:Bool=true)->[Segment]? {
                if let direct=groups(text,preferred) {return [.init(language:preferred,groups:direct)]}
                if preferred == .en,let repaired=adaptiveRoman(text) {return repaired}
                for variant in MusicPronunciationAdaptation.normalizedVariants(text,language:preferred.rawValue) {
                    if let g=groups(variant,preferred),
                       let rebuilt=projected(text,[.init(language:preferred,groups:g)]),vocabularyAllows(rebuilt) {return rebuilt}
                    if preferred == .en,let roman=adaptiveRoman(variant),let restored=projected(text,roman),vocabularyAllows(restored) {return restored}
                }
                // Only failed Han-only fragments can try another model.
                if allowHanAlternate,MusicPronunciationAdaptation.hanOnly(text) {
                    let alternate:MusicSOFALanguage=preferred == .ja ? .zh:.ja
                    if alternate != preferred,let repaired=resolve(text,alternate,allowHanAlternate:false),vocabularyAllows(repaired) {return repaired}
                }
                return nil
            }
            typealias PartialPlan=(author:MusicAlignmentSidecar.AuthorLine,segments:[Segment],gaps:[MusicPronunciationAdaptation.Gap])
            var partialPlans:[Int:PartialPlan]=[:]
            var unmatched: [Int: [String]] = [:]
            var proposed: [Int: [MusicSOFALanguage]] = [:]
            let windows = authorList.compactMap { author -> (MusicAlignmentSidecar.AuthorLine, [Segment])? in
                let spans=Self.languageSpans(author.text,primary:language)
                proposed[author.id]=spans.map(\.language)
                // Preserve established original path and ruby annotations.
                if spans.count<=1,spans.first?.language != .en,let same=groups(author.text,language) {
                    return (author,[.init(language:language,groups:same)])
                }
                var pieces:[(text:String,lang:MusicSOFALanguage,segments:[Segment]?)]=[]
                for span in spans {
                    if let resolved=resolve(span.text,span.language) {
                        pieces.append((span.text,span.language,resolved));continue
                    }
                    for fragment in MusicPronunciationAdaptation.phraseFragments(span.text) {
                        if let result=resolve(fragment,span.language) {pieces.append((fragment,span.language,result))}
                        else if span.language != .en,fragment.count<=120 {
                            // A single unreadable CJK grapheme must not
                            // suppress all the known neighboring words.
                            // Bounded longest-prefix probes run only after
                            // the complete phrase and normalization failed.
                            let chars=Array(fragment)
                            var offset=0,budget=64
                            while offset<chars.count {
                                var found=false
                                let maxLength=min(20,chars.count-offset)
                                for length in stride(from:maxLength,through:1,by:-1) {
                                    guard budget>0 else{break};budget-=1
                                    let part=String(chars[offset..<(offset+length)])
                                    if let valid=resolve(part,span.language) {
                                        pieces.append((part,span.language,valid));offset+=length;found=true;break
                                    }
                                }
                                if !found {
                                    let count=budget>0 ? 1:chars.count-offset
                                    let part=String(chars[offset..<(offset+count)])
                                    unmatched[author.id,default:[]].append(span.language.rawValue+": "+part)
                                    pieces.append((part,span.language,nil));offset+=count
                                }
                            }
                        } else {
                            unmatched[author.id,default:[]].append(span.language.rawValue+": "+fragment)
                            pieces.append((fragment,span.language,nil))
                        }
                    }
                }
                if !pieces.isEmpty,pieces.map({$0.text}).joined()==author.text,
                   pieces.allSatisfy({$0.segments != nil}) {
                    return (author,merged(pieces.compactMap({$0.segments}).flatMap{$0}))
                }
                if let same=resolve(author.text,language) {return (author,same)}
                var known:[Segment]=[],gaps:[MusicPronunciationAdaptation.Gap]=[]
                var count=0,knownChars=0,totalChars=0
                for piece in pieces {
                    let size=piece.text.filter{!$0.isWhitespace}.count;totalChars+=size
                    if let part=piece.segments {known.append(contentsOf:part);count+=part.flatMap(\.groups).count;knownChars+=size}
                    else if let last=gaps.last,last.at==count {
                        gaps[gaps.count-1] = .init(at:count,text:last.text+piece.text)
                    } else {gaps.append(.init(at:count,text:piece.text))}
                }
                if count>=2,knownChars*5>=totalChars*3,!gaps.isEmpty,gaps.count<=4,
                   pieces.map({$0.text}).joined()==author.text {
                    partialPlans[author.id]=(author,merged(known),gaps)
                }
                return nil
            }.sorted { left, right in
                func order(_ segments: [Segment]) -> String {
                    if segments.count == 1, segments[0].language == language { return "" }
                    return Set(segments.map { $0.language.rawValue }).sorted().joined()
                }
                let l = order(left.1), r = order(right.1)
                return l == r ? left.0.earliestMs < right.0.earliestMs : l < r
            }
            // Only revisit a saved neighbor when its large drift actually
            // steals the usable clip of an unresolved adjacent row.
            var suspect=Set<Int>()
            for window in windows where confirmed[window.0.id]==nil {
                let id=window.0.id
                guard let line=byID[id],let following=neighbors[id]?.after,let nextLine=byID[following] else{continue}
                let prior=neighbors[id]?.before
                let conflict=MusicLyricAlignmentWindow.suspectNeighbors(authored:line.startMs,nextAuthored:nextLine.startMs,
                    groupCount:window.1.flatMap(\.groups).count,previousEnd:prior.flatMap{confirmed[$0]?.last?.endMs},nextStart:confirmed[following]?.first?.startMs)
                if conflict.previous,let prior {suspect.insert(prior)}
                if conflict.next {suspect.insert(following)}
            }
            // Suspect boundaries alone are no longer verified. Every other
            // completed row stays immutable and is reused directly.
            suspect.formIntersection(windows.map{$0.0.id})
            for id in suspect {
                confirmed.removeValue(forKey:id)
                await log.record(run:job,model:model,stage:.supplementContext,outcome:.deferred,reason:.suspectNeighborAnchor,lyricLineID:id)
            }
            await log.prepareSongDetails(run: job, validIDs: Set(authorList.map(\.id)),
                                         plannedIDs: Set(windows.map { $0.0.id }).union(partialPlans.keys))
            let planned = Set(windows.map { $0.0.id }).union(partialPlans.keys)
            var fallback = Set(authorList.map(\.id)).subtracting(planned).union(attemptedFallback).union(partialPlans.keys.filter{confirmed[$0]==nil})
            let chosen = Dictionary(uniqueKeysWithValues: windows.map { ($0.0.id, $0.1.map(\.language)) })
                .merging(partialPlans.mapValues{$0.segments.map(\.language)}){first,_ in first}
            // Persist rows excluded before inference, even when a later
            // song starts before the user exports the diagnostics.
            for line in lines {
                let routed = chosen[line.id] ?? proposed[line.id] ?? [language]
                let reason: ModelAlignmentDiagnostics.Reason?
                if planned.contains(line.id) { reason = nil }
                else if fallback.contains(line.id) {
                    reason = routed.contains(.en) && english?.isEmpty == true
                        ? .missingPronunciationLexicon : .unsupportedPronunciation
                } else { reason = excludedReason(line) }
                await log.notePreflight(run: job, lineID: line.id, model: routed.first?.diagnostic ?? model,
                    routedModels: routed.map(\.diagnostic), reason: reason, text: line.text,
                    unmatchedParts: partialPlans[line.id] != nil || reason != nil ? (unmatched[line.id] ?? []):[])
            }
            var rows: [MusicAlignmentSidecar.Row] = []
            var retained = Dictionary(uniqueKeysWithValues: priorResults.filter{!suspect.contains($0.key)}.map {
                ($0.key, MusicAlignmentSidecar.Row(lineID: $0.key, words: $0.value))
            })
            if !recovered.isEmpty {
                await log.checkpointDetails(run: job, lineIDs: Array(recovered.keys), resumed: true)
                await log.record(run: job, model: model, stage: .checkpointRead, outcome: .completed,
                                 outputCount: recovered.count)
            }
            func checkpoint(_ snapshot: [Int: MusicAlignmentSidecar.Row]) async {
                guard !snapshot.isEmpty || !attemptedFallback.isEmpty else { return }
                let partial = MusicAlignmentSidecar(schemaVersion: 1, source: key, language: language.rawValue,
                    rows: Array(snapshot.values), totalLines: Self.expectedLines(lines),
                    authoredFallbackLineIDs: attemptedFallback.sorted(), separatorID: separatorID)
                do {
                    try await store.saveCheckpoint(partial, authors: authorList, durationMs: durationMs)
                    let usable = partial.acceptedRows(expected: key, authors: authorList, durationMs: durationMs)
                    await log.checkpointDetails(run: job, lineIDs: Array(usable.keys))
                } catch {
                    await log.record(run: job, model: model, stage: .checkpointWrite, outcome: .failed,
                                     reason: .runtime, failureDetail: .init(error))
                }
            }
            await progress(0,1000)
            let preparationEnd=MusicAlignmentRingProgress.vocalPreparationEnd
            // Do not compute human audio for a completely confirmed song
            // or for lines with no valid pronunciation plan.
            var terminalReviewIDs=Set(windows.compactMap{window in
                confirmed[window.0.id].flatMap{Self.needsTerminalReview($0) ? window.0.id:nil}
            })
            if windows.contains(where:{confirmed[$0.0.id]==nil}) || partialPlans.keys.contains(where:{confirmed[$0]==nil}) {
                try await inference.prepareAlignmentVocal(recording:recording,directory:directory,
                    digest:key.recordingSHA256,run:job) { done,total in
                    guard total>0 else{return}
                    await progress(min(preparationEnd,done*preparationEnd/total),1000)
                }
            } else if !terminalReviewIDs.isEmpty {
                if (try? await inference.useExistingAlignmentVocal(recording:recording,digest:key.recordingSHA256)) != true {
                    terminalReviewIDs.removeAll()
                }
            }
            await progress(preparationEnd,1000)
            let lineBudget=900-preparationEnd
            // Select a joint decode before either row runs. Confirmed rows
            // stay untouched; if joint decoding fails, each unresolved row
            // receives at most one bounded vocal-only repair.
            let windowByID=Dictionary(uniqueKeysWithValues:windows.map{($0.0.id,$0)})
            var attempted=Set<Int>()
            var jointFailed=Set<Int>()
            // Cache the strongest already-decoded/locally-repaired candidate
            // when a reliable sentence-exterior anchor is not available yet.
            // A later successful neighbor can unlock it without a full decode.
            typealias PendingLocal=(output:MusicAlignmentInference.Output,author:MusicAlignmentSidecar.AuthorLine,segments:[Segment],previous:Int?,next:Int?)
            var pendingLocal:[Int:PendingLocal]=[:]
            var pendingReason:[Int:ModelAlignmentDiagnostics.Reason]=[:]
            typealias EdgePair=(previous:Int?,next:Int?)
            var firstEdges:[Int:EdgePair]=[:]
            var lastRecoveryEdges:[Int:EdgePair]=[:]
            func reliablePrevious(_ id:Int)->Int? {
                neighbors[id]?.before.flatMap{retained[$0]?.words.last}.flatMap{$0.isReliableBoundary ? $0.endMs:nil}
            }
            func reliableNext(_ id:Int)->Int? {
                neighbors[id]?.after.flatMap{retained[$0]?.words.first}.flatMap{$0.isReliableBoundary ? $0.startMs:nil}
            }
            func covered(_ o:MusicAlignmentInference.Output)->Int {
                o.words.indices.filter{o.words[$0].partialWordEstimate != true && (o.supported.contains($0) || o.words[$0].anchoredUniformStartMs != nil || o.words[$0].midpointAdjusted==true)}.count
            }
            func validLocal(_ o:MusicAlignmentInference.Output)->Bool {
                !o.words.isEmpty && o.words.indices.allSatisfy { i in
                    let w=o.words[i]
                    if w.partialWordEstimate==true {return false}
                    if w.anchoredUniformStartMs != nil {return true}
                    if w.separatedVocalPointsMs != nil {return true}
                    return o.supported.contains(i) && (w.endMs-w.startMs>=18 || w.endMs-w.startMs>=max(10,o.frameMs*2))
                }
            }
            for (i, window) in windows.enumerated() {
                try await waitForForeground()
                let (a, segments) = window
                if firstEdges[a.id]==nil {firstEdges[a.id]=(reliablePrevious(a.id),reliableNext(a.id))}
                let groups = segments.flatMap(\.groups)
                let rowLanguage = segments.count == 1 ? segments[0].language : language
                if attempted.contains(a.id) {
                    await progress(preparationEnd+(i+1)*lineBudget/windows.count,1000)
                    continue
                }
                attempted.insert(a.id)
                if let prior=retained[a.id], confirmed[a.id] != nil {
                    var reused=prior
                    if terminalReviewIDs.contains(a.id),prior.words.count==groups.count,let last=prior.words.last {
                        let candidate=MusicAlignmentInference.Output(words:prior.words,run:job,supported:Set(prior.words.indices),frameMs:5)
                        do {
                            let fixed=try await inference.refineAnchoredWords(candidate,recording:recording,segments:segments,directory:directory,
                                diagnosticRun:job,diagnosticLineID:a.id,externalEnd:last.endMs,terminalOnly:true)
                            if MusicAlignmentSidecarStore.isConfirmed(fixed.words),fixed.words.map(\.text).joined()==a.text,
                               let final=fixed.words.last,final.endMs<=last.endMs,
                               final.startMs<last.startMs-20 || final.anchoredUniformStartMs != nil {
                                reused = .init(lineID:a.id,words:fixed.words)
                            }
                        } catch {if Task.isCancelled || error is CancellationError {throw error}}
                        var checked=reused.words
                        if !checked.isEmpty {checked[checked.count-1]=checked[checked.count-1].markingTerminalReviewed()}
                        reused = .init(lineID:a.id,words:checked)
                        retained[a.id]=reused
                        await log.record(run:job,model:model,stage:.terminalOnsetReview,outcome:.completed,lyricLineID:a.id)
                        await checkpoint(retained)
                    }
                    rows.append(reused)
                    await log.record(run: job, model: model, stage: .lineAttempt, outcome: .completed,
                                     reason: .reusedValidatedLine, outputCount: reused.words.count,
                                     timingSource: .modelPriority, lyricLineID: a.id,
                                     mediaStartMs: reused.words.first?.startMs)
                    await progress(preparationEnd+(i+1)*lineBudget/windows.count,1000)
                    continue
                }
                if let prior=retained[a.id],prior.words.count==groups.count,prior.words.contains(where:{$0.partialWordEstimate==true}) {
                    var candidate=MusicAlignmentInference.Output(words:prior.words,run:job,
                        supported:Set(prior.words.indices.filter{(prior.words[$0].separatedVocalPointsMs==nil || prior.words[$0].midpointAdjusted==true) && prior.words[$0].partialWordEstimate != true}),frameMs:5)
                    let previous=reliablePrevious(a.id)
                    let next=reliableNext(a.id)
                    do {
                        let fixed=try await inference.refineAnchoredWords(candidate,recording:recording,segments:segments,directory:directory,
                            diagnosticRun:job,diagnosticLineID:a.id,externalStart:previous,externalEnd:next)
                        if fixed.words.map(\.text).joined()==a.text,let first=fixed.words.first,let last=fixed.words.last,
                           first.startMs>=max(a.earliestMs,previous ?? a.earliestMs),last.endMs<=min(a.latestMs,next ?? a.latestMs) {candidate=fixed}
                    } catch {if Task.isCancelled || error is CancellationError {throw error}}
                    let row=MusicAlignmentSidecar.Row(lineID:a.id,words:candidate.words)
                    rows.append(row);retained[a.id]=row;fallback.remove(a.id);attemptedFallback.remove(a.id)
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,timingSource:.modelPriority,lyricLineID:a.id)
                    if !MusicAlignmentSidecarStore.isConfirmed(row.words) {
                        await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:a.id)
                        await log.notePartialWords(run:job,lineID:a.id,words:row.words.filter{$0.partialWordEstimate==true}.map(\.text))
                    }
                    await checkpoint(retained)
                    await progress(preparationEnd+(i+1)*lineBudget/windows.count,1000)
                    continue
                }
                // For adjacent monolingual lines, acoustic energy at the
                // shared timestamp can justify one combined phone sequence.
                // Mixed-language rows continue through the existing mixed
                // decoder with the same whole-song human-only samples.
                if !jointFailed.contains(a.id),segments.count==1,let lineA=byID[a.id],let nextID=neighbors[a.id]?.after,
                   let bWindow=windowByID[nextID],bWindow.1.count==1,bWindow.1[0].language==rowLanguage,
                   let lineB=byID[nextID],confirmed[nextID]==nil,!attempted.contains(nextID),
                   lineB.startMs-lineA.startMs<=6_000,
                   groups.count+bWindow.1[0].groups.count<=90,
                   groups.reduce(0,{$0+$1.phonemes.count+1})+bWindow.1[0].groups.reduce(0,{$0+$1.phonemes.count+1})<=599 {
                    let b=bWindow.0,bGroups=bWindow.1[0].groups
                    let afterB=neighbors[b.id]?.after
                    let nextAfterB=min(nextStart[b.id] ?? durationMs,reliableNext(b.id) ?? durationMs)
                    let previousEnd=reliablePrevious(a.id)
                    let continuous=try await inference.continuousVoice(recording:recording,around:lineB.startMs)
                    if let joint=MusicLyricAlignmentWindow.connectedPlan(aStart:lineA.startMs,bStart:lineB.startMs,
                        earliestA:previousEnd == nil ? max(a.earliestMs,lineA.startMs-MusicLyricAlignmentWindow.headProbeLookbackMs):a.earliestMs,bLatest:b.latestMs,nextAfterB:nextAfterB,duration:durationMs,
                        previousVerifiedEnd:previousEnd,groupsA:groups.count,groupsB:bGroups.count,crossesVoice:continuous) {
                        attempted.insert(b.id)
                        if firstEdges[b.id]==nil {firstEdges[b.id]=(reliablePrevious(b.id),reliableNext(b.id))}
                        await log.record(run:job,model:rowLanguage.diagnostic,stage:.connectedBoundary,outcome:.started,
                            inputCount:groups.count+bGroups.count,lyricLineID:a.id,mediaStartMs:joint.from,
                            windowEndMs:joint.through,pairedLineID:b.id)
                        for row in [a,b] {
                            await log.record(run:job,model:model,stage:.lineAttempt,outcome:.started,lyricLineID:row.id,
                                             mediaStartMs:joint.from,windowEndMs:joint.through,pairedLineID:row.id==a.id ? b.id:a.id)
                        }
                        do {
                            let result=try await inference.align(recording:recording,startMs:joint.from,endMs:joint.through,
                                groups:groups+bGroups,language:rowLanguage,directory:directory,
                                longLine:joint.isLongGap ? joint:nil,authoredEndMs:lineB.authoredEndMs,
                                nextStartMs:nextStart[b.id] == nil ? nil:nextAfterB,diagnosticRun:job,diagnosticLineID:a.id,authoredStartMs:lineA.startMs,
                                diagnosticPairedLineID:b.id,diagnosticFirstCount:groups.count,allowLocalRepair:true)
                            guard result.words.count==groups.count+bGroups.count else{throw MusicAlignmentInference.Failure.noAlignment}
                            var rawA=result;rawA.words=Array(result.words.prefix(groups.count));rawA.supported=Set(result.supported.filter{$0<groups.count})
                            var rawB=result;rawB.words=Array(result.words.dropFirst(groups.count));rawB.supported=Set(result.supported.filter{$0>=groups.count}.map{$0-groups.count})
                            if covered(rawA)*2>=rawA.words.count {pendingLocal[a.id]=(rawA,a,segments,previousEnd,rawB.words.first?.startMs)}
                            if covered(rawB)*2>=rawB.words.count {pendingLocal[b.id]=(rawB,b,bWindow.1,rawA.words.last?.endMs,reliableNext(b.id))}
                            var fixedA=try await inference.refineAnchoredWords(rawA,recording:recording,segments:segments,
                                directory:directory,diagnosticRun:job,diagnosticLineID:a.id,
                                externalStart:previousEnd,externalEnd:rawB.supported.contains(0) ? rawB.words.first?.startMs:nil)
                            var fixedB=try await inference.refineAnchoredWords(rawB,recording:recording,segments:bWindow.1,
                                directory:directory,diagnosticRun:job,diagnosticLineID:b.id,
                                externalStart:fixedA.supported.contains(groups.count-1) || fixedA.words.last?.anchoredUniformStartMs != nil ? fixedA.words.last?.endMs:nil,
                                externalEnd:reliableNext(b.id))
                            // Both adjacent words have actual support. A
                            // small overlap is an editable boundary, not a
                            // reason to discard either decoded lyric row.
                            if let last=fixedA.words.last,let first=fixedB.words.first,last.endMs>first.startMs,
                               fixedA.supported.contains(groups.count-1),fixedB.supported.contains(0),
                               let pair=MusicAlignmentSidecar.Word.splitOverlap(last,first) {
                                fixedA.words[fixedA.words.count-1]=pair.0;fixedB.words[0]=pair.1
                                await log.record(run:job,model:model,stage:.midpointBoundaryRepair,outcome:.completed,lyricLineID:a.id,
                                    mediaStartMs:first.startMs,windowEndMs:last.endMs,pairedLineID:b.id)
                            }
                            let wordsA=fixedA.words,wordsB=fixedB.words
                            if covered(fixedA)*2>=wordsA.count {pendingLocal[a.id]=(fixedA,a,segments,previousEnd,rawB.words.first?.startMs)}
                            if covered(fixedB)*2>=wordsB.count {pendingLocal[b.id]=(fixedB,b,bWindow.1,fixedA.words.last?.endMs,reliableNext(b.id))}
                            guard wordsA.map(\.text).joined()==a.text,wordsB.map(\.text).joined()==b.text,
                                  MusicAlignmentSidecarStore.isConfirmed(wordsA),MusicAlignmentSidecarStore.isConfirmed(wordsB),
                                  validLocal(fixedA),validLocal(fixedB),
                                  let firstA=wordsA.first,let endA=wordsA.last,let firstB=wordsB.first,let endB=wordsB.last,
                                  MusicLyricAlignmentWindow.acceptsConnectedBoundary(aStart:firstA.startMs,aEnd:endA.endMs,
                                    bStart:firstB.startMs,bEnd:endB.endMs,earliestA:a.earliestMs,latestA:a.latestMs,
                                    earliestB:b.earliestMs,latestB:b.latestMs,authoredA:lineA.startMs,authoredB:lineB.startMs,plan:joint)
                            else{throw MusicAlignmentInference.Failure.supplementBoundsConflict}
                            if rowLanguage == .ko {
                                let aSupport=fixedA.supported
                                let bSupport=fixedB.supported
                                guard (wordsA.contains(where:{$0.anchoredUniformStartMs != nil}) || MusicKoreanTimingSafety.accepts(wordsA,authoredStart:lineA.startMs) ||
                                        MusicKoreanTimingSafety.acceptsEvidence(wordsA,authoredStart:lineA.startMs,supported:aSupport,modelFrameMs:result.frameMs)),
                                      (wordsB.contains(where:{$0.anchoredUniformStartMs != nil}) || MusicKoreanTimingSafety.accepts(wordsB,authoredStart:lineB.startMs) ||
                                        MusicKoreanTimingSafety.acceptsEvidence(wordsB,authoredStart:lineB.startMs,supported:bSupport,modelFrameMs:result.frameMs))
                                else{throw MusicAlignmentInference.Failure.weakBoundaryEvidence}
                            }
                            // Verify the same sidecar acceptance rules before
                            // either row is committed; never publish half of
                            // an acoustically ambiguous shared boundary.
                            let pairRows=[MusicAlignmentSidecar.Row(lineID:a.id,words:wordsA),.init(lineID:b.id,words:wordsB)]
                            let validation=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:pairRows,separatorID:separatorID)
                            guard validation.acceptedRows(expected:key,authors:[a,b],durationMs:durationMs).count==2 else {
                                throw MusicAlignmentInference.Failure.supplementBoundsConflict
                            }
                            for row in pairRows {
                                rows.append(row);retained[row.lineID]=row
                                fallback.remove(row.lineID);attemptedFallback.remove(row.lineID)
                                await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,
                                    outputCount:row.words.count,timingSource:.modelPriority,lyricLineID:row.lineID,
                                    mediaStartMs:row.words.first?.startMs,windowEndMs:row.words.last?.endMs)
                            }
                            await checkpoint(retained)
                            await log.record(run:job,model:rowLanguage.diagnostic,stage:.connectedBoundary,outcome:.completed,
                                outputCount:pairRows.count,lyricLineID:a.id,pairedLineID:b.id)
                        } catch {
                            if Task.isCancelled || error is CancellationError {throw error}
                            let reason:ModelAlignmentDiagnostics.Reason
                            switch error {
                            case MusicAlignmentInference.Failure.missingAsset,MusicAlignmentInference.Failure.invalidAsset,
                                 MusicAlignmentInference.Failure.load:
                                if rowLanguage==language {throw error}
                                reason = .integrityMismatch
                            case let issue as MusicAlignmentInference.Failure:
                                if case let .boundary(boundary)=issue {reason=boundary.diagnosticReason}
                                else if case .supplementBoundsConflict=issue {reason = .supplementBoundsConflict}
                                else {reason = .weakBoundaryEvidence}
                            case MusicAlignmentAudioClip.Failure.emptyAudio,MusicSingingStems.Failure.invalidTile:
                                reason = .unreadableAudio
                            default: throw error
                            }
                            // One targeted single-row repair after a joint boundary failure.
                            // Neither row is marked as solved until verified.
                            jointFailed.insert(a.id);jointFailed.insert(b.id)
                            attempted.remove(b.id)
                            await log.record(run:job,model:rowLanguage.diagnostic,stage:.connectedBoundary,outcome:.failed,
                                reason:reason,lyricLineID:a.id,pairedLineID:b.id)
                        }
                        if !jointFailed.contains(a.id) {
                            await progress(preparationEnd+(i+1)*lineBudget/windows.count,1000)
                            continue
                        }
                    }
                }
                var from: Int?
                var through: Int?
                let startedLine = ContinuousClock.now
                do {
                    guard let line = byID[a.id] else { throw MusicAlignmentInference.Failure.invalidInput }
                    let next = nextStart[a.id] ?? durationMs
                    let references = neighbors[a.id]
                    // Use confirmed neighbors, including the rows just verified
                    // in this run. Never move or rerun their timestamps.
                    let previousEdge=reliablePrevious(a.id)
                    let nextEdge=reliableNext(a.id)
                    guard let base=MusicLyricAlignmentWindow.plan(start:line.startMs,previous:a.earliestMs,
                         next:next,duration:durationMs,authoredEnd:line.authoredEndMs) else {
                        throw MusicAlignmentInference.Failure.invalidInput
                    }
                    let floor=max(a.earliestMs,previousEdge ?? a.earliestMs)
                    let nextNext=references?.after.flatMap{nextStart[$0]} ?? durationMs
                    let pendingCeiling=nextStart[a.id] == nil ? a.latestMs : MusicLyricAlignmentWindow.protectedNextBoundary(next:next,following:nextNext)
                    let ceiling=min(a.latestMs,nextEdge ?? pendingCeiling)
                    let quietHead=try await inference.quietBoundary(recording:recording,target:line.startMs-160,
                        minimum:max(floor,line.startMs-MusicLyricAlignmentWindow.headProbeLookbackMs),maximum:min(line.startMs,ceiling))
                    var quietTail=try await inference.quietBoundary(recording:recording,target:next,
                        minimum:max(line.startMs+240,next-300),maximum:ceiling)
                    if base.isLongGap {
                        let probeFrom=max(floor,line.startMs-160)
                        let probeEnd=min(ceiling,probeFrom+MusicLyricAlignmentWindow.maximumWindowMs)
                        if probeEnd>probeFrom,let measured=try await inference.measuredVocalTail(recording:recording,from:probeFrom,through:probeEnd,authoredStart:line.startMs) {
                            quietTail=min(quietTail ?? ceiling,measured)
                        }
                    }
                    let repairingJoint=jointFailed.contains(a.id)
                    guard let plan=MusicLyricAlignmentWindow.contextualPlan(base:base,earliest:a.earliestMs,latest:ceiling,
                        previousEnd:previousEdge,nextStart:nextEdge,quietHead:quietHead,quietTail:quietTail,repair:repairingJoint,repairHead:previousEdge != nil) else {
                        throw MusicAlignmentInference.Failure.supplementBoundsConflict
                    }
                    from=plan.from;through=plan.through
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.started,
                        inputCount:groups.count,lyricLineID:a.id,mediaStartMs:plan.from,windowEndMs:plan.through)
                    if quietHead != nil || quietTail != nil {
                        await log.record(run:job,model:model,stage:.supplementContext,outcome:.completed,
                            lyricLineID:a.id,mediaStartMs:plan.from,windowEndMs:plan.through)
                    }
                    let separationProgress: @Sendable (Int, Int) async -> Void = { done, total in
                        guard total>0 else{return}
                        await progress(preparationEnd+(i*total*5+done*4)*lineBudget/(windows.count*total*5),1000)
                    }
                    func solve(_ clip:MusicLyricAlignmentWindow.Plan,realEdge:Bool,repair:Bool) async throws -> MusicAlignmentInference.Output {
                        let guardAnchor=realEdge ? nil:nextStart[a.id]
                        let decoded:MusicAlignmentInference.Output
                        if segments.count>1 {
                            decoded=try await inference.alignMixed(recording:recording,startMs:clip.from,endMs:clip.through,
                                segments:segments,directory:directory,longLine:clip.isLongGap ? clip:nil,nextStartMs:guardAnchor,
                                diagnosticRun:job,diagnosticLineID:a.id,authoredStartMs:line.startMs,diagnosticScope:repair ? "extended":"line",allowLocalRepair:true,separationProgress:separationProgress)
                        } else {
                            decoded=try await inference.align(recording:recording,startMs:clip.from,endMs:clip.through,
                                groups:groups,language:rowLanguage,directory:directory,longLine:clip.isLongGap ? clip:nil,
                                authoredEndMs:line.authoredEndMs,nextStartMs:guardAnchor,diagnosticRun:job,
                                diagnosticLineID:a.id,authoredStartMs:line.startMs,diagnosticScope:repair ? "extended":"line",allowLocalRepair:true,separationProgress:separationProgress)
                        }
                        // First/last weak pronunciations go through the wider
                        // row-context route. Internal unclear words get a
                        // local clip between reliable adjacent words instead.
                        // Preserve the candidate even when local correction
                        // throws; don't lose its already supported phonemes.
                        if covered(decoded)*2>=decoded.words.count && (pendingLocal[a.id].map{covered(decoded)>covered($0.output)} ?? true) {
                            pendingLocal[a.id]=(decoded,a,segments,previousEdge,nextEdge)
                        }
                        let outerStart=quietHead ?? previousEdge
                        let outerEnd=quietTail ?? nextEdge
                        let output=try await inference.refineAnchoredWords(decoded,recording:recording,segments:segments,
                            directory:directory,diagnosticRun:job,diagnosticLineID:a.id,
                            externalStart:outerStart.map{max(clip.from,$0)},externalEnd:outerEnd.map{min(clip.through,$0)})
                        if covered(output)*2>=output.words.count && (pendingLocal[a.id].map{covered(output)>covered($0.output)} ?? true) {
                            pendingLocal[a.id]=(output,a,segments,previousEdge,nextEdge)
                        }
                        let solidStart=output.supported.contains(0) || output.words.first?.anchoredUniformStartMs != nil
                        let solidEnd=output.supported.contains(groups.count-1) || output.words.last?.anchoredUniformStartMs != nil
                        if !solidStart {throw MusicAlignmentInference.Failure.boundary(.lateHead)}
                        if !solidEnd {throw MusicAlignmentInference.Failure.boundary(.clippedTail)}
                        guard output.words.map(\.text).joined()==a.text,let first=output.words.first,let last=output.words.last,
                              first.startMs>=max(floor,clip.from),last.endMs<=min(ceiling,clip.through),
                              output.words.count==groups.count else {throw MusicAlignmentInference.Failure.noAlignment}
                        if repair || realEdge {
                            guard MusicAlignmentSidecarStore.isConfirmed(output.words),
                                  solidStart,solidEnd else {
                                throw MusicAlignmentInference.Failure.weakBoundaryEvidence
                            }
                        }
                        // Candidates that failed an early duration/endpoint
                        // gate have now had their opportunity for local repair.
                        // Publish only supported or safely bracketed placements;
                        // never treat an uncorrected squeezed word as exact.
                        if !validLocal(output) {throw MusicAlignmentInference.Failure.weakBoundaryEvidence}
                        // A word pressed onto a clip edge can be truncated even
                        // when forced alignment returned its written text.
                        let actualEnd=output.clipEndMs>0 ? output.clipEndMs:clip.through
                        let atHead=first.startMs<=clip.from+30
                        let atTail=last.endMs>=actualEnd-40
                        // On a measured quiet interval or a verified neighboring
                        // endpoint the boundary itself is acceptable. At a hard
                        // cap, reject a word still intersecting continuous voice.
                        let safeHead=quietHead.map{abs($0-clip.from)<=2} == true || previousEdge==clip.from || clip.from==0
                        let safeTail=quietTail.map{abs($0-actualEnd)<=2} == true || nextEdge.map{abs($0-actualEnd)<=2} == true || actualEnd>=durationMs
                        if atHead && !safeHead {
                            let crossing=try await inference.continuousVoice(recording:recording,around:clip.from)
                            if clip.from>floor || crossing {throw MusicAlignmentInference.Failure.boundary(.lateHead)}
                        }
                        if atTail && !safeTail {
                            let crossing=try await inference.continuousVoice(recording:recording,around:actualEnd)
                            if actualEnd<ceiling || crossing {throw MusicAlignmentInference.Failure.boundary(.clippedTail)}
                        }
                        return output
                    }
                    let result:MusicAlignmentInference.Output
                    do {
                        result=try await solve(plan,realEdge:quietTail != nil || nextEdge != nil || repairingJoint,repair:repairingJoint)
                    } catch {
                        guard !Task.isCancelled,!repairingJoint,let failure=error as? MusicAlignmentInference.Failure else{throw error}
                        switch failure {
                        case .noAlignment,.weakBoundaryEvidence,.boundary,.unreliableLongLine,.koreanLate,.koreanShort: break
                        default: throw error
                        }
                        // If a tail failed, do not pull in unrelated audio
                        // from the preceding lyric; head and tail extend separately.
                        let repairHead:Bool
                        let repairTail:Bool
                        switch failure {
                        case .boundary(.lateHead),.koreanLate:repairHead=true;repairTail=false
                        case .boundary(.clippedTail):repairHead=false;repairTail=true
                        default:repairHead=previousEdge != nil;repairTail=true
                        }
                        guard let extra=MusicLyricAlignmentWindow.contextualPlan(base:plan,earliest:a.earliestMs,latest:ceiling,
                            previousEnd:previousEdge,nextStart:nextEdge,quietHead:nil,quietTail:nil,repair:true,repairHead:repairHead,repairTail:repairTail),
                            extra.from<plan.from || extra.through>plan.through || quietTail==nil && nextEdge==nil
                        else {throw error}
                        from=extra.from;through=extra.through
                        await log.record(run:job,model:rowLanguage.diagnostic,stage:.boundaryRetry,outcome:.started,
                            lyricLineID:a.id,mediaStartMs:extra.from,windowEndMs:extra.through)
                        do {
                            result=try await solve(extra,realEdge:true,repair:true)
                            await log.record(run:job,model:rowLanguage.diagnostic,stage:.boundaryRetry,outcome:.completed,
                                outputCount:result.words.count,lyricLineID:a.id,mediaStartMs:extra.from,windowEndMs:extra.through)
                        } catch {
                            await log.record(run:job,model:rowLanguage.diagnostic,stage:.boundaryRetry,outcome:Task.isCancelled ? .cancelled:.failed,
                                reason:Task.isCancelled ? nil:.weakBoundaryEvidence,lyricLineID:a.id,mediaStartMs:extra.from,windowEndMs:extra.through)
                            throw error
                        }
                    }
                    do {
                        let verified = if let previous = retained[a.id], !MusicAlignmentSidecarStore.isConfirmed(result.words) {
                            previous
                        } else { MusicAlignmentSidecar.Row(lineID: a.id, words: result.words) }
                        rows.append(verified)
                        retained[a.id] = verified
                        attemptedFallback.remove(a.id)
                        fallback.remove(a.id)
                        await checkpoint(retained)
                        await log.record(run: job, model: model, stage: .lineAttempt, outcome: .completed,
                                         outputCount: result.words.count, timingSource: .modelPriority,
                                         lyricLineID: a.id, mediaStartMs: result.words.first?.startMs,
                                         windowEndMs: result.words.last?.endMs)
                        if plan.isLongGap {
                            await log.record(run: job, model: model, stage: .longLineWindow, outcome: .completed,
                                             outputCount: result.words.count, timingSource: .modelPriority,
                                             lyricLineID: a.id, mediaStartMs: line.startMs)
                        }
                    }
                } catch {
                    let reason: ModelAlignmentDiagnostics.Reason?
                    switch error {
                    case let local as MusicAlignmentInference.LocalVocalFailure:
                        encounteredLocalVocalFailure = true
                        reason = local.reason
                    case MusicAlignmentInference.Failure.weakBoundaryEvidence, MusicAlignmentInference.Failure.exhaustedAcousticRetry: reason = .weakBoundaryEvidence
                    case MusicAlignmentInference.Failure.unreliableLongLine: reason = .insufficientConfidence
                    case let MusicAlignmentInference.Failure.boundary(issue): reason = issue.diagnosticReason
                    case MusicAlignmentInference.Failure.noAlignment: reason = .invalidTimestamps
                    case MusicAlignmentInference.Failure.inference: reason = .runtime
                    case MusicAlignmentInference.Failure.supplementBoundsConflict: reason = .supplementBoundsConflict
                    case MusicAlignmentInference.Failure.koreanLate: reason = .koreanLateOnset
                    case MusicAlignmentInference.Failure.koreanShort: reason = .koreanShortSyllable
                    case MusicAlignmentInference.Failure.invalidInput: reason = .incompatibleModel
                    case MusicAlignmentAudioClip.Failure.emptyAudio, MusicAlignmentAudioClip.Failure.invalidWindow:
                        reason = .unreadableAudio
                    case MusicAlignmentInference.Failure.missingAsset where rowLanguage != language || segments.count > 1,
                         MusicAlignmentInference.Failure.invalidAsset where rowLanguage != language || segments.count > 1,
                         MusicAlignmentInference.Failure.load where rowLanguage != language || segments.count > 1:
                        reason = .integrityMismatch
                    default: reason = nil
                    }
                    let cancelled = Task.isCancelled || error is CancellationError
                    let d = startedLine.duration(to: .now).components
                    await log.record(run: job, model: model, stage: .lineAttempt,
                                     outcome: cancelled ? .cancelled : .failed,
                                     reason: cancelled ? nil : (reason ?? .runtime),
                                     elapsedMs: Int(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000),
                                     inputCount: groups.count, timingSource: !cancelled && reason != nil ? .authoredFallback : nil,
                                     lyricLineID: a.id, mediaStartMs: from, windowEndMs: through)
                    if cancelled || reason == nil { throw error }
                    if let reason {pendingReason[a.id]=reason}
                    fallback.insert(a.id)
                    attemptedFallback.insert(a.id)
                    await checkpoint(retained)
                    await log.noteOriginalFallback(run: job, lineID: a.id, text: a.text, reason: reason ?? .runtime)
                }
                await progress(preparationEnd+(i+1)*lineBudget/windows.count,1000)
            }
            // Keep an already located row when its only conflict is an
            // overlap between two supported word edges. Apply local midpoint
            // changes to neighboring rows only after all sidecars validate.
            let authorsByID=Dictionary(authorList.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
            for id in sorted.map(\.id) where fallback.contains(id) {
                guard let pending=pendingLocal[id],!pending.output.words.isEmpty else{continue}
                var candidate=pending.output
                var modified:[MusicAlignmentSidecar.Row]=[]
                var changed=false
                if let previousID=neighbors[id]?.before,let previous=retained[previousID],let left=previous.words.last,
                   let right=candidate.words.first,left.endMs>right.startMs,candidate.supported.contains(0) {
                    guard let pair=MusicAlignmentSidecar.Word.splitOverlap(left,right) else{continue}
                    var words=previous.words;words[words.count-1]=pair.0;candidate.words[0]=pair.1
                    modified.append(.init(lineID:previousID,words:words));changed=true
                }
                if let nextID=neighbors[id]?.after,let next=retained[nextID],let right=next.words.first,
                   let left=candidate.words.last,left.endMs>right.startMs,candidate.supported.contains(candidate.words.count-1) {
                    guard let pair=MusicAlignmentSidecar.Word.splitOverlap(left,right) else{continue}
                    var words=next.words;words[0]=pair.1;candidate.words[candidate.words.count-1]=pair.0
                    modified.append(.init(lineID:nextID,words:words));changed=true
                }
                guard changed else{continue}
                if !validLocal(candidate) || !MusicAlignmentSidecarStore.isConfirmed(candidate.words) {
                    let author=pending.author
                    let priorEnd=neighbors[id]?.before.flatMap{neighborID in (modified.first{$0.lineID==neighborID} ?? retained[neighborID])?.words.last?.endMs}
                    let afterStart=neighbors[id]?.after.flatMap{neighborID in (modified.first{$0.lineID==neighborID} ?? retained[neighborID])?.words.first?.startMs}
                    do {
                        guard let saved=try await inference.preservePartialWords(candidate,recording:recording,
                            floor:max(author.earliestMs,priorEnd ?? author.earliestMs),ceiling:min(author.latestMs,afterStart ?? author.latestMs)) else{continue}
                        candidate=saved
                    } catch {if Task.isCancelled || error is CancellationError {throw error};continue}
                }
                let row=MusicAlignmentSidecar.Row(lineID:id,words:candidate.words)
                let items=modified+[row]
                let checked=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:items,separatorID:separatorID)
                let authors=items.compactMap{authorsByID[$0.lineID]}
                guard checked.acceptedRows(expected:key,authors:authors,durationMs:durationMs).count==items.count else{continue}
                for fixed in items {
                    rows.removeAll{$0.lineID==fixed.lineID};rows.append(fixed);retained[fixed.lineID]=fixed
                    fallback.remove(fixed.lineID);attemptedFallback.remove(fixed.lineID)
                }
                await log.record(run:job,model:model,stage:.midpointBoundaryRepair,outcome:.completed,outputCount:items.count,lyricLineID:id)
                await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,timingSource:.modelPriority,lyricLineID:id)
                if !MusicAlignmentSidecarStore.isConfirmed(row.words) {
                    await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:id)
                    await log.notePartialWords(run:job,lineID:id,words:row.words.filter{$0.partialWordEstimate==true}.map(\.text))
                }
                await checkpoint(retained)
            }
            // A preceding/current row may have failed before its following
            // line was solved. Revisit only its still-uncertain words using
            // newly confirmed outer anchors, never re-run its full model.
            for id in sorted.map(\.id) {
                guard fallback.contains(id),let pending=pendingLocal[id] else{continue}
                try await waitForForeground()
                let previous=reliablePrevious(id)
                let next=reliableNext(id)
                guard MusicLyricAlignmentWindow.gainedReliableAnchor(previous:previous,next:next,oldPrevious:pending.previous,oldNext:pending.next) else{continue}
                lastRecoveryEdges[id]=(previous,next)
                let author=pending.author
                let floor=max(author.earliestMs,previous ?? author.earliestMs), ceiling=min(author.latestMs,next ?? author.latestMs)
                guard floor<ceiling else{continue}
                do {
                    let fixed=try await inference.refineAnchoredWords(pending.output,recording:recording,segments:pending.segments,directory:directory,
                        diagnosticRun:job,diagnosticLineID:id,externalStart:previous.map{max(floor,$0)},externalEnd:next.map{min(ceiling,$0)})
                    guard validLocal(fixed),MusicAlignmentSidecarStore.isConfirmed(fixed.words),fixed.words.map(\.text).joined()==author.text,
                          let first=fixed.words.first,let last=fixed.words.last,first.startMs>=floor,last.endMs<=ceiling else{continue}
                    let row=MusicAlignmentSidecar.Row(lineID:id,words:fixed.words)
                    let checked=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:[row],separatorID:separatorID)
                    guard checked.acceptedRows(expected:key,authors:[author],durationMs:durationMs).count==1 else{continue}
                    rows.removeAll{$0.lineID==id};rows.append(row);retained[id]=row
                    fallback.remove(id);attemptedFallback.remove(id)
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,
                        timingSource:.modelPriority,lyricLineID:id,mediaStartMs:first.startMs,windowEndMs:last.endMs)
                    await checkpoint(retained)
                } catch {if Task.isCancelled || error is CancellationError {throw error}}
            }
            // A few uncertain words must not discard a mostly verified line.
            // Save bounded candidate words with their own pending flag and
            // real attack points, without promoting them to confirmed anchors.
            for id in sorted.map(\.id) where fallback.contains(id) {
                guard let pending=pendingLocal[id] else{continue}
                try await waitForForeground()
                let author=pending.author
                let previous=reliablePrevious(id)
                let next=reliableNext(id)
                let originalNext=nextStart[id] ?? durationMs
                let following=neighbors[id]?.after.flatMap{nextStart[$0]} ?? durationMs
                let cap=nextStart[id] == nil ? author.latestMs:MusicLyricAlignmentWindow.protectedNextBoundary(next:originalNext,following:following)
                let floor=max(author.earliestMs,previous ?? author.earliestMs),ceiling=min(author.latestMs,next ?? cap)
                guard floor<ceiling else{continue}
                let forceUncertain:Set<Int>
                switch pendingReason[id] {
                case .clippedVocalTail:forceUncertain=[max(0,pending.output.words.count-1)]
                case .lateVocalOnset,.koreanLateOnset:forceUncertain=[0]
                default:forceUncertain=[]
                }
                do {
                    let saved:MusicAlignmentInference.Output
                    // When all words are supported and a former neighbor
                    // conflict has been removed, keep the already decoded
                    // row directly. No second word recognition is needed.
                    if forceUncertain.isEmpty,validLocal(pending.output),MusicAlignmentSidecarStore.isConfirmed(pending.output.words),
                       let first=pending.output.words.first,let last=pending.output.words.last,first.startMs>=floor,last.endMs<=ceiling {
                        saved=pending.output
                    } else {
                        guard let partial=try await inference.preservePartialWords(pending.output,recording:recording,floor:floor,ceiling:ceiling,forceUncertain:forceUncertain) else{continue}
                        saved=partial
                    }
                    guard saved.words.map(\.text).joined()==author.text else{continue}
                    let row=MusicAlignmentSidecar.Row(lineID:id,words:saved.words)
                    let checked=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:[row],separatorID:separatorID)
                    guard checked.acceptedRows(expected:key,authors:[author],durationMs:durationMs).count==1 else{continue}
                    rows.removeAll{$0.lineID==id};rows.append(row);retained[id]=row
                    fallback.remove(id);attemptedFallback.remove(id)
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,timingSource:.modelPriority,lyricLineID:id)
                    if !MusicAlignmentSidecarStore.isConfirmed(row.words) {
                        await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:id)
                        await log.notePartialWords(run:job,lineID:id,words:row.words.filter{$0.partialWordEstimate==true}.map(\.text))
                    }
                    await checkpoint(retained)
                } catch {if Task.isCancelled || error is CancellationError{throw error}}
            }
            // A pair of partial rows can deadlock: the left terminal word
            // waits for the right head, which waits for the left tail. Use
            // the nearest reliable *interior* words on both sides together.
            // Also retry a genuinely blocked entirely missing right row
            // with just the preceding terminal pronunciation, not the
            // entire previously completed row or another separator pass.
            func part(_ segments:[Segment],_ range:Range<Int>)->[Segment] {
                var offset=0;var out:[Segment]=[]
                for segment in segments {
                    let lo=max(0,range.lowerBound-offset),hi=min(segment.groups.count,range.upperBound-offset)
                    if lo<hi {out.append(.init(language:segment.language,groups:Array(segment.groups[lo..<hi])))}
                    offset+=segment.groups.count
                }
                return out
            }
            func localUniformAnchors(_ words:[MusicAlignmentSidecar.Word])->[MusicAlignmentSidecar.Word] {
                guard let first=words.first,let original=first.anchoredUniformStartMs,original<first.startMs else{return words}
                return words.map{$0.anchoredUniformStartMs==original ? $0.reanchoringUniform(to:first.startMs):$0}
            }
            for leftID in sorted.map(\.id) {
                guard let rightID=neighbors[leftID]?.after,let left=retained[leftID],
                      let lWindow=windowByID[leftID],let rWindow=windowByID[rightID],
                      let rightLine=byID[rightID],left.words.count==lWindow.1.flatMap(\.groups).count else{continue}
                let right=retained[rightID],rightCount=rWindow.1.flatMap(\.groups).count
                let missing=right==nil && (left.words.last?.isReliableBoundary==true) &&
                    (left.words.last?.endMs ?? 0)>rightLine.startMs+240
                guard right != nil || missing,right.map({$0.words.count==rightCount}) ?? true,
                      missing || !MusicAlignmentSidecarStore.isConfirmed(left.words) ||
                      right.map({!MusicAlignmentSidecarStore.isConfirmed($0.words)})==true else{continue}
                let leftReliable=left.words.map(\.isReliableBoundary)
                let rightReliable=right?.words.map(\.isReliableBoundary) ?? Array(repeating:false,count:rightCount)
                guard let ranges=MusicLyricAlignmentWindow.seamRange(leftReliable:leftReliable,rightReliable:rightReliable,lateMissingRight:missing),
                      ranges.left.lowerBound>0 else{continue}
                let from=left.words[ranges.left.lowerBound-1].endMs
                let through:Int
                if let right {through=right.words[ranges.right.upperBound].startMs}
                else if let next=reliableNext(rightID) {through=min(rWindow.0.latestMs,next)}
                else {continue}
                guard from<through,through-from<=MusicLyricAlignmentWindow.maximumWindowMs,
                      !missing || from<=rightLine.startMs+240 else{continue}
                let leftPart=part(lWindow.1,ranges.left),rightPart=part(rWindow.1,ranges.right)
                try await waitForForeground()
                await log.record(run:job,model:model,stage:.connectedBoundary,outcome:.started,
                    inputCount:ranges.left.count+ranges.right.count,lyricLineID:leftID,mediaStartMs:from,windowEndMs:through,pairedLineID:rightID)
                do {
                    guard let solved=try await inference.repairBracketedSeam(recording:recording,segments:leftPart+rightPart,directory:directory,
                            from:from,through:through,split:ranges.left.count,allowUniform:!missing,diagnosticRun:job,diagnosticLineID:rightID),
                          solved.words.count==ranges.left.count+ranges.right.count else{
                        await log.record(run:job,model:model,stage:.connectedBoundary,outcome:.failed,reason:.weakBoundaryEvidence,
                            lyricLineID:leftID,mediaStartMs:from,windowEndMs:through,pairedLineID:rightID)
                        continue
                    }
                    let leftWords=Array(left.words.prefix(ranges.left.lowerBound))+Array(solved.words.prefix(ranges.left.count))
                    let rightPrefix=localUniformAnchors(Array(solved.words.dropFirst(ranges.left.count)))
                    let rightWords=rightPrefix+(right.map{Array($0.words.dropFirst(ranges.right.upperBound))} ?? [])
                    guard leftWords.map(\.text).joined()==lWindow.0.text,rightWords.map(\.text).joined()==rWindow.0.text,
                          MusicLyricAlignmentWindow.seamFits(leftEnd:leftWords.last?.endMs,rightStart:rightWords.first?.startMs,
                            leftLatest:lWindow.0.latestMs,rightEarliest:rWindow.0.earliestMs) else{continue}
                    let pair=[MusicAlignmentSidecar.Row(lineID:leftID,words:leftWords),.init(lineID:rightID,words:rightWords)]
                    let validation=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:pair,separatorID:separatorID)
                    guard validation.acceptedRows(expected:key,authors:[lWindow.0,rWindow.0],durationMs:durationMs).count==2 else{continue}
                    for row in pair {
                        rows.removeAll{$0.lineID==row.lineID};rows.append(row);retained[row.lineID]=row
                        fallback.remove(row.lineID);attemptedFallback.remove(row.lineID)
                        await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,
                            timingSource:.modelPriority,lyricLineID:row.lineID,mediaStartMs:row.words.first?.startMs,windowEndMs:row.words.last?.endMs)
                        if !MusicAlignmentSidecarStore.isConfirmed(row.words) {
                            await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:row.lineID)
                            await log.notePartialWords(run:job,lineID:row.lineID,words:row.words.filter{$0.partialWordEstimate==true}.map(\.text))
                        }
                    }
                    await log.record(run:job,model:model,stage:.connectedBoundary,outcome:.completed,outputCount:pair.count,
                        lyricLineID:leftID,mediaStartMs:from,windowEndMs:through,pairedLineID:rightID)
                    await checkpoint(retained)
                } catch {
                    if Task.isCancelled || error is CancellationError {throw error}
                    await log.record(run:job,model:model,stage:.connectedBoundary,outcome:.failed,reason:.weakBoundaryEvidence,
                        lyricLineID:leftID,mediaStartMs:from,windowEndMs:through,pairedLineID:rightID)
                }
            }
            // First alignment, explicit restart, and supplement all reach
            // this same completion stage. A partially aligned line may have
            // an individually reliable first or last word. Use that newly
            // published edge, rather than waiting for another button press.
            await progress(910,1000)
            let unresolved=sorted.map(\.id).filter{id in
                guard windowByID[id] != nil else{return false}
                return retained[id].map{!MusicAlignmentSidecarStore.isConfirmed($0.words)} ?? true
            }
            var autoAttempted=Set<Int>()
            for id in unresolved+Array(unresolved.reversed()) {
                guard !autoAttempted.contains(id),let window=windowByID[id],let line=byID[id],
                      retained[id].map({!MusicAlignmentSidecarStore.isConfirmed($0.words)}) ?? true else{continue}
                let prior=reliablePrevious(id),next=reliableNext(id)
                let old=lastRecoveryEdges[id] ?? firstEdges[id] ?? (nil,nil)
                guard MusicLyricAlignmentWindow.gainedReliableAnchor(previous:prior,next:next,oldPrevious:old.previous,oldNext:old.next) else{continue}
                let author=window.0,segments=window.1,groups=segments.flatMap(\.groups)
                let originalNext=nextStart[id] ?? durationMs
                let following=neighbors[id]?.after.flatMap{nextStart[$0]} ?? durationMs
                let cap=nextStart[id] == nil ? author.latestMs:MusicLyricAlignmentWindow.protectedNextBoundary(next:originalNext,following:following)
                let floor=max(author.earliestMs,prior ?? author.earliestMs),ceiling=min(author.latestMs,next ?? cap)
                guard floor<ceiling else{continue}
                autoAttempted.insert(id)
                try await waitForForeground()
                await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.started,lyricLineID:id,mediaStartMs:floor,windowEndMs:ceiling)
                do {
                    let before=retained[id]
                    let fixed:MusicAlignmentInference.Output?
                    if let before,before.words.count==groups.count {
                        // Existing partial words: never decode the whole line
                        // again. Its known words provide internal anchors.
                        let candidate=MusicAlignmentInference.Output(words:before.words,run:job,
                            supported:Set(before.words.indices.filter{before.words[$0].isReliableBoundary}),frameMs:5)
                        fixed=try await inference.refineAnchoredWords(candidate,recording:recording,segments:segments,directory:directory,
                            diagnosticRun:job,diagnosticLineID:id,externalStart:prior,externalEnd:next)
                    } else if let candidate=pendingLocal[id]?.output,
                              let first=candidate.words.first,let last=candidate.words.last,first.startMs>=floor,last.endMs<=ceiling {
                        fixed=try await inference.refineAnchoredWords(candidate,recording:recording,segments:segments,directory:directory,
                            diagnosticRun:job,diagnosticLineID:id,externalStart:prior,externalEnd:next)
                    } else {
                        // No usable candidate was previously produced (often
                        // a too-short clip). Only this missing row gets one
                        // fresh SOFA read of the same complete vocal track.
                        let start=max(floor,line.startMs-MusicLyricAlignmentWindow.headProbeLookbackMs)
                        var end=min(ceiling,start+MusicLyricAlignmentWindow.maximumWindowMs)
                        if end-start>MusicLyricAlignmentWindow.shortWindowMs,
                           let tail=try await inference.measuredVocalTail(recording:recording,from:start,through:end,authoredStart:line.startMs) {end=min(end,tail)}
                        guard end-start>=240,end>line.startMs else {continue}
                        let plan=MusicLyricAlignmentWindow.Plan(from:start,through:end,authoredStart:line.startMs,
                            isLongGap:end-start>MusicLyricAlignmentWindow.shortWindowMs,hasAuthoredEnd:false)
                        fixed=try await inference.completeMissingRow(recording:recording,segments:segments,directory:directory,plan:plan,
                            previous:prior,next:next,diagnosticRun:job,diagnosticLineID:id)
                    }
                    guard let fixed,fixed.words.map(\.text).joined()==author.text else{continue}
                    let result:MusicAlignmentInference.Output
                    if validLocal(fixed),MusicAlignmentSidecarStore.isConfirmed(fixed.words),let first=fixed.words.first,let last=fixed.words.last,
                       first.startMs>=floor,last.endMs<=ceiling {result=fixed}
                    else if let partial=try await inference.preservePartialWords(fixed,recording:recording,floor:floor,ceiling:ceiling) {result=partial}
                    else {continue}
                    let oldKnown=before?.words.filter(\.isReliableBoundary).count ?? 0
                    let newKnown=result.words.filter(\.isReliableBoundary).count
                    guard newKnown>oldKnown || MusicAlignmentSidecarStore.isConfirmed(result.words) else{continue}
                    let row=MusicAlignmentSidecar.Row(lineID:id,words:result.words)
                    let check=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:[row],separatorID:separatorID)
                    guard check.acceptedRows(expected:key,authors:[author],durationMs:durationMs).count==1 else{continue}
                    rows.removeAll{$0.lineID==id};rows.append(row);retained[id]=row
                    fallback.remove(id);attemptedFallback.remove(id)
                    await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.completed,outputCount:newKnown,lyricLineID:id)
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:row.words.count,timingSource:.modelPriority,lyricLineID:id)
                    if !MusicAlignmentSidecarStore.isConfirmed(row.words) {
                        await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:id)
                        await log.notePartialWords(run:job,lineID:id,words:row.words.filter{$0.partialWordEstimate==true}.map(\.text))
                    }
                    await checkpoint(retained)
                } catch {
                    if Task.isCancelled || error is CancellationError{throw error}
                    await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                }
                await progress(910+45*autoAttempted.count/max(1,unresolved.count),1000)
            }
            // Known pronunciation fragments use the already prepared vocal.
            // Unknown text is pending only if real acoustic anchors bound it.
            for id in sorted.map(\.id) {
                guard let partial=partialPlans[id],confirmed[id]==nil,let line=byID[id] else{continue}
                let author=partial.author,prior=reliablePrevious(id),next=reliableNext(id)
                let floor=max(author.earliestMs,prior ?? max(0,line.startMs-MusicLyricAlignmentWindow.headProbeLookbackMs))
                let originalNext=nextStart[id] ?? durationMs
                let ceiling=min(author.latestMs,next ?? originalNext,floor+MusicLyricAlignmentWindow.maximumWindowMs)
                guard ceiling-floor>=240,ceiling>line.startMs else{continue}
                let plan=MusicLyricAlignmentWindow.Plan(from:floor,through:ceiling,authoredStart:line.startMs,
                    isLongGap:ceiling-floor>MusicLyricAlignmentWindow.shortWindowMs,hasAuthoredEnd:false)
                try await waitForForeground()
                await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.started,lyricLineID:id,mediaStartMs:floor,windowEndMs:ceiling)
                await log.record(run:job,model:model,stage:.lineAttempt,outcome:.started,lyricLineID:id,mediaStartMs:floor,windowEndMs:ceiling)
                do {
                    guard let fixed=try await inference.completeMissingRow(recording:recording,segments:partial.segments,directory:directory,plan:plan,
                        previous:prior,next:next,diagnosticRun:job,diagnosticLineID:id),
                        fixed.words.count==partial.segments.flatMap(\.groups).count,
                        fixed.supported.count>=2,fixed.supported.count*5>=fixed.words.count*3,
                        fixed.words.indices.allSatisfy({fixed.words[$0].partialWordEstimate != true && (fixed.supported.contains($0) || fixed.words[$0].anchoredUniformStartMs != nil || fixed.words[$0].midpointAdjusted==true)}) else{
                        await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                        await log.record(run:job,model:model,stage:.lineAttempt,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                        continue
                    }
                    var words=fixed.words;var insertions:[(Int,MusicAlignmentSidecar.Word)]=[]
                    let marks=fixed.words.map{(start:$0.startMs,end:$0.endMs)}
                    for gap in partial.gaps {
                        guard (gap.at==0 || fixed.supported.contains(gap.at-1)),
                              (gap.at==fixed.words.count || fixed.supported.contains(gap.at)),
                              let span=MusicPronunciationAdaptation.gapBounds(at:gap.at,known:marks,previous:prior,next:next),
                              span.from>=floor,span.through<=ceiling else{break}
                        insertions.append((gap.at,.init(text:gap.text,startMs:span.from,endMs:span.through,
                            separatedVocalPointsMs:[],anchoredUniformStartMs:span.from,partialWordEstimate:true)))
                    }
                    guard insertions.count==partial.gaps.count else{
                        await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                        await log.record(run:job,model:model,stage:.lineAttempt,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                        continue
                    }
                    for item in insertions.reversed(){words.insert(item.1,at:item.0)}
                    let row=MusicAlignmentSidecar.Row(lineID:id,words:words)
                    let check=MusicAlignmentSidecar(schemaVersion:1,source:key,language:language.rawValue,rows:[row],separatorID:separatorID)
                    guard check.acceptedRows(expected:key,authors:[author],durationMs:durationMs).count==1 else{continue}
                    let oldKnown=retained[id]?.words.filter(\.isReliableBoundary).count ?? 0
                    guard words.filter(\.isReliableBoundary).count>oldKnown else{continue}
                    rows.removeAll{$0.lineID==id};rows.append(row);retained[id]=row
                    fallback.remove(id);attemptedFallback.remove(id)
                    await log.record(run:job,model:model,stage:.lineAttempt,outcome:.completed,outputCount:words.count,timingSource:.modelPriority,lyricLineID:id)
                    await log.record(run:job,model:model,stage:.partialWordSaved,outcome:.completed,reason:.partialWordEvidence,lyricLineID:id)
                    await log.notePartialWords(run:job,lineID:id,words:partial.gaps.map(\.text))
                    await checkpoint(retained)
                } catch {
                    if Task.isCancelled || error is CancellationError {throw error}
                    await log.record(run:job,model:model,stage:.autoAnchorCompletion,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                        await log.record(run:job,model:model,stage:.lineAttempt,outcome:.failed,reason:.weakBoundaryEvidence,lyricLineID:id)
                }
            }
            await checkpoint(retained)
            try await waitForForeground()
            try await waitForForeground()
            await progress(MusicAlignmentRingProgress.savingStart, 1000)
            // Keep the same mandatory full post-alignment verification, then
            // remember it for the very first replay of this unchanged recording.
            let post = try await MusicReplayFingerprint.shared.resolve(recording, forceRead: true) { url in
                try MusicAlignmentAudioClip.fingerprint(url)
            }
            guard post.digest == key.recordingSHA256 else { throw Failure.recordingChanged }
            // A retry must not lose already verified lines for the same source/language.
            let newIDs = Set(rows.map(\.lineID))
            rows += retained.values.filter { !newIDs.contains($0.lineID) }
            // A failed manual test must not replace an audible previous result.
            if rows.isEmpty, encounteredLocalVocalFailure { throw MusicAlignmentInference.Failure.inference }
            if rows.isEmpty, isLanguageCorrection || previousSidecar?.rows.isEmpty == false { throw Failure.nothingAligned }
            try await waitForForeground()
            let persistedFallback = fallback.subtracting(rows.map(\.lineID))
            let result = MusicAlignmentSidecar(schemaVersion: 1, source: key, language: language.rawValue, rows: rows,
                                               totalLines: Self.expectedLines(lines), authoredFallbackLineIDs: persistedFallback.sorted(),
                                               separatorID: separatorID)
            let path = MusicAlignmentSidecar.relativePath(key)
            await progress(985, 1000)
            try await waitForForeground()
            do {
                try await store.save(result, authors: authorList, durationMs: durationMs)
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    await log.record(run: job, model: model, stage: .sidecarWrite, outcome: .failed,
                                     reason: .runtime, failureDetail: .init(error))
                }
                throw error
            }
            await log.record(run: job, model: model, stage: .sidecarWrite, outcome: .completed, relativeTimingFile: path)
            guard let reread = await store.load(expected: key, authors: authorList, durationMs: durationMs) else {
                throw Failure.nothingAligned
            }
            let readback = reread.rows
            await log.publishedDetails(run: job, lineIDs: Array(readback.keys),
                                       fallbackIDs: Array(reread.originalFallback))
            if !readback.isEmpty { try? await store.rememberSetup(setup, replacing: true) }
            await store.clearCheckpoint(source: key, language: language.rawValue, separatorID: separatorID)
            await log.record(run: job, model: model, stage: .sidecarRead, outcome: .completed,
                             outputCount: readback.count, relativeTimingFile: path, timingSource: .modelPriority)
            await inference.releaseAssets()
            let d = started.duration(to: .now).components
            await log.record(run: job, model: model, stage: .songAlignment, outcome: .completed,
                             elapsedMs: Int(Double(d.seconds)*1000 + Double(d.attoseconds)/1e15),
                             inputCount: authorList.count, outputCount: readback.count)
            return .init(rows: readback, language: language, relativePath: path, run: job, recordingDigest: key.recordingSHA256,
                         totalLines: Self.expectedLines(lines), originalFallback: reread.originalFallback,
                         continuation: setup)
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            let why: ModelAlignmentDiagnostics.Reason
            switch error {
            case Failure.noEligibleLines: why = .noLyrics
            case Failure.missingDictionary, Failure.invalidDictionary: why = .incompatibleModel
            case Failure.recordingChanged: why = .unreadableAudio
            case Failure.nothingAligned: why = .invalidTimestamps
            case MusicSingingStems.Failure.insufficientSpace: why = .insufficientSpace
            default: why = .runtime
            }
            await log.record(run: job, model: model, stage: .songAlignment, outcome: cancelled ? .cancelled : .failed,
                             reason: cancelled ? nil : why)
            throw error
        }
    }

    /// Text-script routing, not audio transcription. Han-only spans inherit
    /// Japanese in a Japanese song (or next to kana), never from the singer's name.
    static func languageSpans(_ text: String, primary: MusicSOFALanguage) -> [(text: String, language: MusicSOFALanguage)] {
        enum Script { case kana, han, hangul, latin, neutral }
        func script(_ character: Character) -> Script {
            // Route compatibility/full-width characters by their actual
            // script while keeping the stored lyric grapheme unchanged.
            for scalar in String(character).precomposedStringWithCompatibilityMapping.unicodeScalars {
                switch scalar.value {
                case 0x3041...0x30FF, 0xFF66...0xFF9F: return .kana
                case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3131...0x318E: return .hangul
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return .han
                case 65...90, 97...122: return .latin
                default: continue
                }
            }
            return .neutral
        }
        let characters = Array(text)
        let scripts = characters.map(script)
        var parts: [(text: String, language: MusicSOFALanguage)] = []
        var prefix = ""
        var runBegin = 0
        while runBegin < scripts.count {
            // A Han/kana run can include whitespace and punctuation but
            // stops at Latin/Hangul. This keeps Japanese words together.
            var end = runBegin
            while end < scripts.count && scripts[end] != .latin && scripts[end] != .hangul { end += 1 }
            let kana = end > runBegin && scripts[runBegin..<end].contains(.kana)
            if end == runBegin { end += 1 }
            for index in runBegin..<end {
                let character = characters[index]
                let selected: MusicSOFALanguage
                switch scripts[index] {
                case .kana: selected = .ja
                case .han: selected = (kana || primary == .ja) ? .ja : .zh
                case .hangul: selected = .ko
                case .latin: selected = .en
                case .neutral:
                    if parts.isEmpty { prefix.append(character) }
                    else { parts[parts.count - 1].text.append(character) }
                    continue
                }
                if parts.last?.language == selected { parts[parts.count - 1].text.append(character) }
                else { parts.append((prefix + String(character), selected)); prefix = "" }
            }
            runBegin = end
        }
        return parts
    }

    private static func pronunciation(_ text: String, language: MusicSOFALanguage,
                                      english: [String: [String]]) -> [MusicAlignmentInference.Group]? {
        switch language {
        case .zh: return MusicMandarinPronunciation.units(text)?.map { .init(text: $0.text, phonemes: $0.phones) }
        case .ja: return MusicJapanesePronunciation.units(text)?.map { .init(text: $0.text, phonemes: $0.phones, startOffsets: $0.moraStartPhoneOffsets) }
        case .ko: return MusicKoreanPronunciation.units(text)?.map { .init(text: $0.text, phonemes: $0.phones) }
        case .en: return MusicEnglishPronunciation.units(text, dictionary: english)?.map {
            .init(text: $0.text, phonemes: $0.phones, joinsPriorDisplayWord: $0.joinsPriorDisplayWord)
        }
        }
    }

    private static func loadEnglishDictionary(_ directory: URL) throws -> [String: [String]] {
        let url = directory.appendingPathComponent(englishDictionary)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missingDictionary }
        guard try MusicModelAssets.verify(url: url, bytes: MusicEnglishPronunciation.expectedBytes,
                                          sha: MusicEnglishPronunciation.expectedSHA) else { throw Failure.invalidDictionary }
        let raw = try String(contentsOf: url, encoding: .utf8)
        let result = MusicEnglishPronunciation.parseDictionary(raw)
        guard !result.isEmpty else { throw Failure.invalidDictionary }
        return result
    }
}
#endif
