import CryptoKit
import Foundation

/// A verified recording revision and its unchanged authored lyric input both
/// have to match before any app consumer can reuse a model timing result.
struct MusicAlignmentSidecar: Codable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        let recordingSHA256: String
        let authoredLyricsSHA256: String
    }
    /// Durable input plan, separate from partial or published timings.
    struct Setup: Codable, Equatable, Sendable {
        let source: Source
        let language: String
        let separatorID: String?
        let sofaModelSHA256: String?
    }

    struct Word: Codable, Equatable, Sendable {
        let text: String
        let startMs: Int
        let endMs: Int
        let joinsPriorDisplayWord: Bool?
        let interiorStartsMs: [Int]?
        // nil denotes older or fully model-timed lyrics. A non-nil value
        // replaces all authored/model point taps for this display-only word.
        let separatedVocalPointsMs: [Int]?
        // Non-nil only for visually uniform, acoustically bracketed words.
        // All words in one group carry the same exact bracket start.
        let anchoredUniformStartMs:Int?
        // A partly located word is kept for display but never treated as a
        // confirmed edge or a completed correction on subsequent runs.
        let partialWordEstimate:Bool?
        let midpointAdjusted:Bool?
        let terminalReviewed:Bool?

        init(text: String, startMs: Int, endMs: Int, joinsPriorDisplayWord: Bool? = nil, interiorStartsMs: [Int]? = nil, separatedVocalPointsMs: [Int]? = nil, anchoredUniformStartMs:Int?=nil,partialWordEstimate:Bool?=nil,midpointAdjusted:Bool?=nil,terminalReviewed:Bool?=nil) {
            self.text = text
            self.startMs = startMs
            self.endMs = endMs
            self.joinsPriorDisplayWord = joinsPriorDisplayWord
            self.interiorStartsMs = interiorStartsMs
            self.separatedVocalPointsMs = separatedVocalPointsMs
            self.anchoredUniformStartMs=anchoredUniformStartMs
            self.partialWordEstimate=partialWordEstimate
            self.midpointAdjusted=midpointAdjusted
            self.terminalReviewed=terminalReviewed
        }

        /// A uniform group may span two lyric rows during repair. Each
        /// stored row must begin its own contiguous display group.
        func reanchoringUniform(to anchor:Int)->Self {
            guard anchoredUniformStartMs != nil else{return self}
            return .init(text:text,startMs:startMs,endMs:endMs,joinsPriorDisplayWord:joinsPriorDisplayWord,
                         interiorStartsMs:interiorStartsMs,separatedVocalPointsMs:separatedVocalPointsMs,
                         anchoredUniformStartMs:anchor,partialWordEstimate:partialWordEstimate,
                         midpointAdjusted:midpointAdjusted,terminalReviewed:terminalReviewed)
        }

        func markingTerminalReviewed()->Self {
            .init(text:text,startMs:startMs,endMs:endMs,joinsPriorDisplayWord:joinsPriorDisplayWord,
                  interiorStartsMs:interiorStartsMs,separatedVocalPointsMs:separatedVocalPointsMs,
                  anchoredUniformStartMs:anchoredUniformStartMs,partialWordEstimate:partialWordEstimate,
                  midpointAdjusted:midpointAdjusted,terminalReviewed:true)
        }
        /// An independently completed edge remains useful even if another
        /// word in this same line is pending. Never use a visual-only pending
        /// estimate as an anchor for a different sentence.
        var isReliableBoundary:Bool {
            partialWordEstimate != true && (separatedVocalPointsMs==nil || anchoredUniformStartMs != nil || midpointAdjusted==true)
        }
        var canShareMidpoint:Bool {
            partialWordEstimate != true && anchoredUniformStartMs==nil &&
                (separatedVocalPointsMs==nil || midpointAdjusted==true)
        }
        static func splitOverlap(_ left:Self,_ right:Self)->(Self,Self)? {
            guard left.canShareMidpoint,right.canShareMidpoint,
                  let mid=MusicLyricAlignmentWindow.overlapMidpoint(leftStart:left.startMs,leftEnd:left.endMs,
                                                                    rightStart:right.startMs,rightEnd:right.endMs) else{return nil}
            func adjust(_ word:Self,start:Int,end:Int)->Self {
                // A changed visual boundary must not fabricate an acoustic
                // attack. Preserve already observed points still in range.
                let points=word.separatedVocalPointsMs ?? ([word.startMs]+(word.interiorStartsMs ?? []))
                return .init(text:word.text,startMs:start,endMs:end,joinsPriorDisplayWord:word.joinsPriorDisplayWord,
                    separatedVocalPointsMs:Array(points.filter{start<=$0 && $0<end}.prefix(24)),midpointAdjusted:true)
            }
            return (adjust(left,start:left.startMs,end:mid),adjust(right,start:mid,end:right.endMs))
        }
        static func appendResolvingOverlap(_ word:Self,to words:inout [Self],leftSupported:Bool,rightSupported:Bool)->Bool {
            guard let prior=words.last,prior.endMs>word.startMs else{words.append(word);return true}
            guard leftSupported,rightSupported,let adjusted=splitOverlap(prior,word) else{return false}
            words[words.count-1]=adjusted.0;words.append(adjusted.1);return true
        }
        static func displayWords(_ words: [Self]) -> [Self] {
            var output: [Self] = []
            for word in words {
                if let prior=output.last, let anchor=word.anchoredUniformStartMs,prior.anchoredUniformStartMs==anchor {
                    output.removeLast()
                    output.append(.init(text:prior.text+word.text,startMs:prior.startMs,endMs:word.endMs,anchoredUniformStartMs:anchor,partialWordEstimate:prior.partialWordEstimate==true || word.partialWordEstimate==true ? true:nil))
                } else if word.joinsPriorDisplayWord == true,word.anchoredUniformStartMs==nil,word.partialWordEstimate != true,
                          let prior=output.last,prior.anchoredUniformStartMs==nil,prior.partialWordEstimate != true {
                    output.removeLast()
                    output.append(.init(text: prior.text + word.text, startMs: prior.startMs, endMs: word.endMs))
                } else { output.append(word) }
            }
            return output
        }
    }
    struct Row: Codable, Equatable, Sendable {
        let lineID: Int
        let words: [Word]
    }
    struct AuthorLine: Sendable {
        let id: Int
        let text: String
        let earliestMs: Int
        let latestMs: Int
    }
    let schemaVersion: Int
    let source: Source
    let language: String
    let rows: [Row]
    var totalLines: Int? = nil
    var authoredFallbackLineIDs: [Int]? = nil
    /// Optional to keep schema-v1 files from older releases readable.
    var separatorID: String? = nil
    // Kept as the historical default; callers capture the selected separator per job.
    static let activeSeparatorID = "kim-vocal-2-v1"
    static let original9482SeparatorID = "uvr-9482-v1"
    static let supportedSeparatorIDs = [activeSeparatorID, original9482SeparatorID]

    static func validSeparatorID(_ id: String?) -> Bool {
        id.map(supportedSeparatorIDs.contains) ?? true // pre-separator files
    }

    static func relativePath(_ source: Source) -> String {
        "lyric/aligned/" + source.recordingSHA256 + "-" + source.authoredLyricsSHA256 + ".json"
    }

    func acceptedRows(expected: Source, authors: [AuthorLine], durationMs: Int) -> [Int: [Word]] {
        guard schemaVersion == 1, source == expected, Self.validDigest(source.recordingSHA256),
              Self.validDigest(source.authoredLyricsSHA256), ["zh", "ko", "en", "ja"].contains(language),
              durationMs > 0, rows.count <= 10_000 else { return [:] }
        let originals = Dictionary(grouping: authors, by: \.id)
        let duplicates = Dictionary(grouping: rows, by: \.lineID)
        var accepted: [Int: [Word]] = [:]
        for row in rows {
            guard duplicates[row.lineID]?.count == 1, let exact = originals[row.lineID], exact.count == 1,
                  let author = exact.first, (1...300).contains(row.words.count),
                  row.words.map(\.text).joined() == author.text else { continue }
            var previous = max(0, author.earliestMs)
            var valid = true
            var activeUniform:Int?;var seenUniform=Set<Int>()
            let ceiling = min(durationMs, author.latestMs)
            for word in row.words {
                if word.text.isEmpty || word.startMs < previous || word.endMs <= word.startMs || word.endMs > ceiling {
                    valid = false
                    break
                }
                if word.partialWordEstimate==true || word.midpointAdjusted==true {
                    guard word.separatedVocalPointsMs != nil,word.interiorStartsMs==nil else{valid=false;break}
                }
                if let anchor=word.anchoredUniformStartMs {
                    guard word.separatedVocalPointsMs != nil,word.interiorStartsMs==nil else{valid=false;break}
                    if activeUniform==anchor {
                        guard word.startMs==previous else{valid=false;break}
                    } else {
                        guard anchor==word.startMs,!seenUniform.contains(anchor) else{valid=false;break}
                        activeUniform=anchor;seenUniform.insert(anchor)
                    }
                } else {activeUniform=nil}
                if let points = word.separatedVocalPointsMs {
                    guard word.interiorStartsMs == nil, points.count <= 24,
                          points == Array(Set(points)).sorted(),
                          points.allSatisfy({ word.startMs <= $0 && $0 < word.endMs })
                    else { valid = false; break }
                }
                if let starts = word.interiorStartsMs {
                    guard starts.count <= 24 else { valid = false; break }
                    var prior = word.startMs
                    for start in starts {
                        if start <= prior || start >= word.endMs { valid = false; break }
                        prior = start
                    }
                    if !valid { break }
                }
                previous = word.endMs
            }
            if valid { accepted[row.lineID] = row.words }
        }
        return accepted
    }

    func acceptedOriginalFallback(expected: Source, authors: [AuthorLine], accepted: [Int: [Word]]) -> Set<Int> {
        guard schemaVersion == 1, source == expected,
              ["zh", "ko", "en", "ja"].contains(language),
              let ids = authoredFallbackLineIDs, ids.count <= 10_000 else { return [] }
        return Set(ids).intersection(authors.map(\.id)).subtracting(accepted.keys)
    }

    static func validDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Shared badge identity and stale-read gate. A live job or a more recent
/// authoritative status can never be replaced by an old asynchronous read.
enum MusicAlignmentBadgePolicy {
    static func identity(provider:String,trackID:Int,localPath:String?)->String {
        localPath.map{"local:"+$0} ?? "provider:"+provider+":"+String(trackID)
    }
    static func acceptsRead(started:UInt,current:UInt,hasJob:Bool)->Bool {
        !hasJob && started==current
    }
    static func countedLyric(_ text:String)->Bool {
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        text.range(of:#"^\s*(?:男声|女声|合唱|全体|男|女|合|众)\s*[:：]"#,options:.regularExpression)==nil
    }
}

actor MusicAlignmentSidecarStore {
    enum Failure: Error { case invalidSource, emptyResult }
    private let root: URL
    init(root: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.root = root ?? docs.appendingPathComponent("lyric/aligned", isDirectory: true)
    }

    private func address(_ source: MusicAlignmentSidecar.Source) throws -> URL {
        guard MusicAlignmentSidecar.validDigest(source.recordingSHA256),
              MusicAlignmentSidecar.validDigest(source.authoredLyricsSHA256) else { throw Failure.invalidSource }
        return root.appendingPathComponent(source.recordingSHA256 + "-" + source.authoredLyricsSHA256 + ".json")
    }

    private func setupAddress(_ source: MusicAlignmentSidecar.Source) throws -> URL {
        let name = try address(source).lastPathComponent
        return root.appendingPathComponent(".setup-v1", isDirectory: true).appendingPathComponent(name)
    }

    private func readSetup(_ source: MusicAlignmentSidecar.Source) -> MusicAlignmentSidecar.Setup? {
        guard let file = try? setupAddress(source),
              let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let size = attrs.fileSize, (1...4096).contains(size),
              let data = try? Data(contentsOf: file),
              let plan = try? JSONDecoder().decode(MusicAlignmentSidecar.Setup.self, from: data),
              plan.source == source, ["zh", "ja", "ko", "en"].contains(plan.language),
              MusicAlignmentSidecar.validSeparatorID(plan.separatorID),
              plan.sofaModelSHA256.map(MusicAlignmentSidecar.validDigest) ?? true else { return nil }
        return plan
    }

    func continuationSetup(expected: MusicAlignmentSidecar.Source, authors: [MusicAlignmentSidecar.AuthorLine],
                           durationMs: Int, preferredSeparatorID: String? = nil) -> MusicAlignmentSidecar.Setup? {
        guard MusicAlignmentSidecar.validSeparatorID(preferredSeparatorID) else { return nil }
        let remembered = readSetup(expected)
        func matches(_ id: String?) -> Bool { preferredSeparatorID == nil || preferredSeparatorID == id }
        if let sealed = load(expected: expected, authors: authors, durationMs: durationMs),
           matches(sealed.separatorID) {
            if let remembered, remembered.language == sealed.language, remembered.separatorID == sealed.separatorID {
                return remembered
            }
            return .init(source: expected, language: sealed.language, separatorID: sealed.separatorID, sofaModelSHA256: nil)
        }
        if let remembered, matches(remembered.separatorID) { return remembered }
        // Discover older/partial work only when one exact separator/language
        // candidate can be resumed; never synthesize a plan from mixed files.
        let separators: [String?] = preferredSeparatorID.map { [$0] }
            ?? (MusicAlignmentSidecar.supportedSeparatorIDs.map(Optional.some) + [nil])
        let found = ["zh", "ja", "ko", "en"].flatMap { language in
            separators.compactMap { separator in
                checkpointResult(expected: expected, language: language, separatorID: separator,
                                 authors: authors, durationMs: durationMs)
            }
        }
        guard found.count == 1, let checkpoint = found.first else { return nil }
        return .init(source: expected, language: checkpoint.language, separatorID: checkpoint.separatorID, sofaModelSHA256: nil)
    }

    func rememberSetup(_ setup: MusicAlignmentSidecar.Setup, replacing: Bool = false) throws {
        guard ["zh", "ja", "ko", "en"].contains(setup.language),
              MusicAlignmentSidecar.validSeparatorID(setup.separatorID),
              setup.sofaModelSHA256.map(MusicAlignmentSidecar.validDigest) ?? true else { throw Failure.invalidSource }
        let file = try setupAddress(setup.source)
        if !replacing, readSetup(setup.source) != nil { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(setup).write(to: file, options: .atomic)
    }

    /// An exact lyric digest is part of every sidecar filename. A definite
    /// miss avoids reading any audio bytes, without lowering hit validation.
    func hasCandidate(authoredLyricsSHA256: String) -> Bool {
        guard MusicAlignmentSidecar.validDigest(authoredLyricsSHA256) else { return false }
        let suffix = "-" + authoredLyricsSHA256 + ".json"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            // When enumeration is unavailable, leave the exact lookup path intact.
            return FileManager.default.fileExists(atPath: root.path)
        }
        if names.contains(where: { $0.utf8.count == 134 && $0.hasSuffix(suffix) }) { return true }
        let setupDir = root.appendingPathComponent(".setup-v1", isDirectory: true)
        if let setups = try? FileManager.default.contentsOfDirectory(atPath: setupDir.path),
           setups.contains(where: { $0.utf8.count == 134 && $0.hasSuffix(suffix) }) { return true }
        let checkpoints = root.appendingPathComponent(".checkpoints-v1", isDirectory: true)
        let inProgress = (try? FileManager.default.contentsOfDirectory(atPath: checkpoints.path)) ?? []
        let tags = MusicAlignmentSidecar.supportedSeparatorIDs.map { $0 + "-" } + [""]
        let prefixes = ["zh", "ja", "ko", "en"].flatMap { language in
            tags.map { language + "-" + $0 }
        }
        return inProgress.contains { name in
            name.hasSuffix(suffix) && prefixes.contains { name.hasPrefix($0) && name.utf8.count == $0.utf8.count + 134 }
        }
    }

    enum Intent: Sendable { case resume, supplement, restart }

    struct Loaded: Sendable {
        let language: String
        let rows: [Int: [MusicAlignmentSidecar.Word]]
        let originalFallback: Set<Int>
        let separatorID: String?
    }

    func read(expected: MusicAlignmentSidecar.Source, authors: [MusicAlignmentSidecar.AuthorLine],
              durationMs: Int) -> [Int: [MusicAlignmentSidecar.Word]] {
        load(expected: expected, authors: authors, durationMs: durationMs)?.rows ?? [:]
    }

    func load(expected: MusicAlignmentSidecar.Source, authors: [MusicAlignmentSidecar.AuthorLine],
              durationMs: Int) -> Loaded? {
        guard let file = try? address(expected) else { return nil }
        return load(from: file, expected: expected, authors: authors, durationMs: durationMs)
    }

    private func checkpointAddress(_ key: MusicAlignmentSidecar.Source, language: String, separatorID: String?) throws -> URL {
        guard ["zh", "ja", "ko", "en"].contains(language),
              MusicAlignmentSidecar.validSeparatorID(separatorID) else { throw Failure.invalidSource }
        let name = try address(key).lastPathComponent
        let tag = separatorID.map { $0 + "-" } ?? ""
        return root.appendingPathComponent(".checkpoints-v1", isDirectory: true)
            .appendingPathComponent(language + "-" + tag + name)
    }

    func loadCheckpoint(expected: MusicAlignmentSidecar.Source, language: String, separatorID: String? = nil,
                        authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) -> [Int: [MusicAlignmentSidecar.Word]] {
        checkpointResult(expected: expected, language: language, separatorID: separatorID,
                         authors: authors, durationMs: durationMs)?.rows ?? [:]
    }

    func checkpointResult(expected: MusicAlignmentSidecar.Source, language: String, separatorID: String? = nil,
                          authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) -> Loaded? {
        guard let file = try? checkpointAddress(expected, language: language, separatorID: separatorID),
              let loaded = load(from: file, expected: expected, authors: authors, durationMs: durationMs),
              loaded.language == language, loaded.separatorID == separatorID else { return nil }
        return loaded
    }

    // Cross-model handoff is a read of validated rows, never a move of
    // unfinished state into a different model's checkpoint.
    func supplementalBase(expected: MusicAlignmentSidecar.Source, language: String,
                          authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) -> Loaded? {
        if let sealed = load(expected: expected, authors: authors, durationMs: durationMs),
           sealed.language == language { return sealed }
        return (MusicAlignmentSidecar.supportedSeparatorIDs.map(Optional.some) + [nil])
            .compactMap { id -> (Date, Loaded)? in
                guard let file = try? checkpointAddress(expected, language: language, separatorID: id),
                      let found = checkpointResult(expected: expected, language: language, separatorID: id,
                                                   authors: authors, durationMs: durationMs) else { return nil }
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (date ?? .distantPast, found)
            }.max { $0.0 < $1.0 }?.1
    }

    nonisolated static func isConfirmed(_ words: [MusicAlignmentSidecar.Word]) -> Bool {
        !words.isEmpty && words.allSatisfy(\.isReliableBoundary)
    }

    /// Completion is deliberately separate from perfect phoneme precision.
    /// Reliable anchored interpolation and midpoint correction are finished
    /// work. A pending word, unresolved legacy estimate, row fallback, or
    /// unsealed checkpoint keeps the badge unfinished.
    nonisolated static func allRowsCompleted(total:Int?,rows:[[MusicAlignmentSidecar.Word]],fallback:Set<Int>,isCheckpoint:Bool=false)->Bool {
        guard !isCheckpoint,let total,total>0,rows.count==total,fallback.isEmpty else{return false}
        return rows.allSatisfy(isConfirmed)
    }

    /// Durable row snapshots are readable during replay, but are not sealed
    /// full-song results and must never be indexed as a completed badge.
    func loadForPlayback(expected: MusicAlignmentSidecar.Source, authors: [MusicAlignmentSidecar.AuthorLine],
                         durationMs: Int, preferredLanguage: String? = nil, preferredSeparatorID: String? = nil)
        -> (result: Loaded, relativePath: String, checkpoint: Bool)? {
        guard let sealedURL = try? address(expected) else { return nil }
        let sealed = load(from: sealedURL, expected: expected, authors: authors, durationMs: durationMs)
        func updated(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        var best = sealed.map { ($0, MusicAlignmentSidecar.relativePath(expected), false) }
        var latest = sealed == nil ? Date.distantPast : updated(sealedURL)
        let separators: [String]
        if let sealed {
            // A picker change or another separator's partial job cannot replace
            // a published result. Same-separator newer snapshots still work.
            separators = sealed.separatorID.map { [$0] } ?? []
        } else if let preferredSeparatorID {
            separators = MusicAlignmentSidecar.supportedSeparatorIDs.contains(preferredSeparatorID) ? [preferredSeparatorID] : []
        } else {
            separators = MusicAlignmentSidecar.supportedSeparatorIDs
        }
        for language in ["zh", "ja", "ko", "en"] {
            if let activeLanguage = sealed?.language ?? preferredLanguage, language != activeLanguage { continue }
            for id in separators {
                guard let file = try? checkpointAddress(expected, language: language, separatorID: id),
                      FileManager.default.fileExists(atPath: file.path) else { continue }
                let date = updated(file)
                guard date > latest,
                      let found = checkpointResult(expected: expected, language: language, separatorID: id,
                                                   authors: authors, durationMs: durationMs),
                      !found.rows.isEmpty else { continue }
                let missing = Set(authors.map(\.id)).subtracting(found.rows.keys)
                let mixed = Loaded(language: found.language, rows: found.rows,
                                   originalFallback: found.originalFallback.union(missing), separatorID: found.separatorID)
                best = (mixed, "lyric/aligned/.checkpoints-v1/" + file.lastPathComponent, true)
                latest = date
            }
        }
        return best
    }

    func saveCheckpoint(_ result: MusicAlignmentSidecar, authors: [MusicAlignmentSidecar.AuthorLine],
                        durationMs: Int) throws {
        let file = try checkpointAddress(result.source, language: result.language, separatorID: result.separatorID)
        try save(result, to: file, authors: authors, durationMs: durationMs)
    }

    func clearCheckpoint(source: MusicAlignmentSidecar.Source, language: String, separatorID: String? = nil) {
        guard let file = try? checkpointAddress(source, language: language, separatorID: separatorID) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    private func load(from file: URL, expected: MusicAlignmentSidecar.Source,
                      authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) -> Loaded? {
        guard let meta = try? file.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true,
              let size = meta.fileSize, (1...8_000_000).contains(size),
              let bytes = try? Data(contentsOf: file),
              let sidecar = try? JSONDecoder().decode(MusicAlignmentSidecar.self, from: bytes),
              MusicAlignmentSidecar.validSeparatorID(sidecar.separatorID) else { return nil }
        let rows = sidecar.acceptedRows(expected: expected, authors: authors, durationMs: durationMs)
        let fallback = sidecar.acceptedOriginalFallback(expected: expected, authors: authors, accepted: rows)
        return rows.isEmpty && fallback.isEmpty ? nil : Loaded(language: sidecar.language, rows: rows, originalFallback: fallback, separatorID: sidecar.separatorID)
    }

    func save(_ result: MusicAlignmentSidecar, authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) throws {
        let file = try address(result.source)
        guard MusicAlignmentSidecar.validSeparatorID(result.separatorID) else { throw Failure.invalidSource }
        if result.separatorID != nil,
           let previous = load(from: file, expected: result.source, authors: authors, durationMs: durationMs),
           previous.separatorID != result.separatorID {
            // Retain the exact pre-switch JSON outside the normal read path.
            let archive = root.appendingPathComponent(".previous-separator-v1", isDirectory: true)
            let predecessor = previous.separatorID ?? "legacy"
            let backup = archive.appendingPathComponent(predecessor + "-" + file.lastPathComponent)
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: file, to: backup)
            }
        }
        if let previous = load(from: file, expected: result.source, authors: authors, durationMs: durationMs),
           previous.language != result.language {
            let archive = root.appendingPathComponent(".previous-language-v1", isDirectory: true)
            let backup = archive.appendingPathComponent(previous.language + "-" + file.lastPathComponent)
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: file, to: backup)
            }
        }
        try save(result, to: file, authors: authors, durationMs: durationMs)
    }

    private func save(_ result: MusicAlignmentSidecar, to file: URL,
                      authors: [MusicAlignmentSidecar.AuthorLine], durationMs: Int) throws {
        let accepted = result.acceptedRows(expected: result.source, authors: authors, durationMs: durationMs)
        let fallback = result.acceptedOriginalFallback(expected: result.source, authors: authors, accepted: accepted)
        guard !accepted.isEmpty || !fallback.isEmpty else { throw Failure.emptyResult }
        let cleaned = MusicAlignmentSidecar(schemaVersion: 1, source: result.source, language: result.language,
            rows: accepted.sorted(by: { $0.key < $1.key }).map { .init(lineID: $0.key, words: $0.value) },
            totalLines: result.totalLines, authoredFallbackLineIDs: fallback.isEmpty ? nil : fallback.sorted(),
            separatorID: result.separatorID)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(cleaned).write(to: file, options: .atomic)
    }
}

