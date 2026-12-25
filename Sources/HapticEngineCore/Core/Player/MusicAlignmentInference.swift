import Foundation
import AVFoundation
import HapticEngineORT

/// Preview pipeline used with a bounded clip and an already verified
/// pronunciation sequence. It never plays or uploads audio.
actor MusicAlignmentInference {
    enum Failure: Error {
        case koreanLate, koreanShort
        case missingAsset, invalidAsset, invalidInput, load, inference, noAlignment, unreliableLongLine, weakBoundaryEvidence
        case boundary(MusicLyricAlignmentWindow.BoundaryIssue), exhaustedAcousticRetry, supplementBoundsConflict

        var isExplicitEvidenceFailure: Bool {
            if case .exhaustedAcousticRetry = self { return true }
            return false
        }
    }
    struct LocalVocalFailure: Error {
        let reason: ModelAlignmentDiagnostics.Reason
    }
    private struct VocalRuntimeFailure: CustomNSError {
        let code: Int
        static let errorDomain = "ONNXRuntime"
        var errorCode: Int { code }
    }
    struct Group: Sendable {
        let text: String
        let phonemes: [String]
        let startOffsets: [Int]
        let joinsPriorDisplayWord: Bool

        init(text: String, phonemes: [String], startOffsets: [Int] = [0],
             joinsPriorDisplayWord: Bool = false) {
            self.text = text
            self.phonemes = phonemes
            self.startOffsets = startOffsets
            self.joinsPriorDisplayWord = joinsPriorDisplayWord
        }
    }
    struct LanguageSegment: Sendable {
        let language: MusicSOFALanguage
        let groups: [Group]
    }

    struct Output: Sendable {
        var words: [MusicAlignmentSidecar.Word]
        let run: UUID
        var supported: Set<Int> = []
        var frameMs = 0
        var clipEndMs = 0
        var usedAcousticRetry = false
        var nativeFrameDurationMs = 0.0
        var koreanPhoneEvidence: [MusicKoreanTimingSafety.PhoneEvidence] = []
    }
    private struct Config: Decodable {
        let schemaVersion: Int
        let language: String
        let sampleRate: Int
        let hopLength: Int
        let scaleFactor: Int
        let vocabularySize: Int
        let phonemes: [String: Int]
    }

    // This actor is scoped to one user-initiated song job. Reuse its verified
    // native sessions for every line rather than reloading 400 MB each time.
    private final class Assets {
        let directory: URL
        let language: MusicSOFALanguage
        let config: Config
        let vocal: OpaquePointer?
        let alignment: OpaquePointer
        init(directory: URL, language: MusicSOFALanguage, config: Config, uvr: URL?, sofa: URL) throws {
            let vocal:OpaquePointer?
            if let uvr {
                guard let opened=uvr.path.withCString({haptic_engine_ort_open($0)}) else{throw Failure.load}
                vocal=opened
            } else {vocal=nil}
            guard let alignment = sofa.path.withCString({ haptic_engine_ort_open($0) }) else {
                if let vocal {haptic_engine_ort_close(vocal)}
                throw Failure.load
            }
            self.directory = directory
            self.language = language
            self.config = config
            self.vocal = vocal
            self.alignment = alignment
        }

        deinit { haptic_engine_ort_close(alignment); if let vocal {haptic_engine_ort_close(vocal)} }
    }

    private var loadedAssets: Assets?
    // Only this actor's recording. The song job keeps the cache through a
    // background pause and releases it on stop/end. A singing draft, when
    // enabled, spools stereo results to cache instead of retaining large PCM.
    private var vocalRecording: URL?
    private var vocalDirectory: URL?
    private var vocalTiles: [Int: [Float]] = [:]
    private var vocalLRU: [Int] = []
    private var preparedVocal:(recording:URL,track:MusicSingingStems.VocalTrack)?

    private let vocalModel: MusicVocalModel
    private let waitForForeground: @Sendable () async throws -> Void

    init(vocalModel: MusicVocalModel, waitForForeground: @escaping @Sendable () async throws -> Void = { try Task.checkCancellation() }) {
        self.vocalModel = vocalModel
        self.waitForForeground = waitForForeground
    }

    func releaseAssets() {
        loadedAssets = nil
        vocalTiles.removeAll()
        vocalLRU.removeAll()
        vocalRecording = nil
        vocalDirectory = nil
        preparedVocal=nil
    }

    private var singingDraft: MusicSingingStems.Draft?

    func beginSingingStems(recording: URL, digest: String, trace: ModelAlignmentDiagnostics.StemTrace) async throws {
        guard MusicSingingStems.lookup(recordingSHA256: digest, modelSHA256: vocalModel.sha) == nil else {
            await trace.note("reuseVerifiedPair", stage: .singingStemWrite, outcome: .completed)
            return
        }
        var metrics: [String: Int64] = [:]
        if let audio = try? AVAudioFile(forReading: recording) {
            if audio.processingFormat.sampleRate.isFinite {
                metrics["sampleRate"] = Int64(audio.processingFormat.sampleRate)
            }
            metrics["channels"] = Int64(audio.processingFormat.channelCount)
            metrics["sourceFrames"] = audio.length
            metrics["formatID"] = Int64(audio.fileFormat.streamDescription.pointee.mFormatID)
            if let layout = audio.processingFormat.channelLayout { metrics["channelLayoutTag"] = Int64(layout.layoutTag) }
            if let plan = MusicStereoLayout.resolve(format:audio.processingFormat,
                 isFLAC:audio.fileFormat.streamDescription.pointee.mFormatID==kAudioFormatFLAC) {
                metrics["modelChannels"] = 2
                metrics["frontLeftIndex"] = Int64(plan.route.left)
                metrics["frontRightIndex"] = Int64(plan.route.right)
            }
        }
        let parent = MusicSingingStems.directory.deletingLastPathComponent()
        if let values = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage { metrics["availableBytes"] = available }
        await trace.note("draftCreate", stage: .vocalScratchWrite,
                         attributes: ["modelSHA256": vocalModel.sha], metrics: metrics)
        // Preserve the actual error instead of silently treating a failed draft as absent.
        singingDraft = try MusicSingingStems.Draft(digest: digest, modelSHA256: vocalModel.sha, recording: recording)
        if let draft = singingDraft { metrics["outputFrames"] = Int64(draft.frames) }
        await trace.note("draftReady", stage: .vocalScratchWrite, outcome: .completed, metrics: metrics)
    }

    func prepareAlignmentVocal(recording:URL,directory:URL,digest:String,
                               run:UUID,progress:@Sendable (Int,Int) async -> Void) async throws {
        try await waitForForeground()
        preparedVocal=nil
        let log=ModelAlignmentDiagnostics.shared
        let start=ContinuousClock.now
        await log.record(run:run,model:vocalModel.diagnostic,stage:.fullVocalTrack,outcome:.started)
        do {
            let frames=try MusicSingingStems.frameCount(recording:recording)
            if let existing=MusicSingingStems.lookupVocal(recordingSHA256:digest,modelSHA256:vocalModel.sha,expectedFrameCount:Int64(frames)) {
                preparedVocal=(recording,existing)
                await progress(1,1)
                await log.record(run:run,model:vocalModel.diagnostic,stage:.fullVocalTrack,outcome:.completed,
                    reason:.reusedFullVocalTrack,elapsedMs:Self.ms(start),outputCount:frames,recordingDigestReused:true)
                return
            }
            // Analysis makes a human-only artifact. The explicit singing job
            // builds the accompaniment from it later without running UVR again.
            singingDraft=try MusicSingingStems.Draft(digest:digest,modelSHA256:vocalModel.sha,
                                                     recording:recording,analysisOnly:true)
            guard try await finishVocalDraft(recording:recording,directory:directory,digest:digest,progress:progress),
                  let track=MusicSingingStems.lookupVocal(recordingSHA256:digest,modelSHA256:vocalModel.sha,expectedFrameCount:Int64(frames)) else{throw MusicSingingStems.Failure.invalidPair}
            preparedVocal=(recording,track)
            await log.record(run:run,model:vocalModel.diagnostic,stage:.fullVocalTrack,outcome:.completed,
                elapsedMs:Self.ms(start),outputCount:frames,recordingDigestReused:false)
        } catch {
            singingDraft=nil
            let cancelled=Task.isCancelled || error is CancellationError
            let reason:ModelAlignmentDiagnostics.Reason
            if let failure=error as? MusicSingingStems.Failure,case .insufficientSpace=failure{reason = .insufficientSpace}
            else { reason = .runtime }
            await log.record(run:run,model:vocalModel.diagnostic,stage:.fullVocalTrack,
                outcome:cancelled ? .cancelled:.failed,reason:cancelled ? nil:reason,
                elapsedMs:Self.ms(start),failureDetail:.init(error))
            throw error
        }
    }

    /// A cached terminal-word review may never start another UVR pass.
    func useExistingAlignmentVocal(recording:URL,digest:String) async throws->Bool {
        try await waitForForeground()
        let frames=try MusicSingingStems.frameCount(recording:recording)
        guard let existing=MusicSingingStems.lookupVocal(recordingSHA256:digest,modelSHA256:vocalModel.sha,expectedFrameCount:Int64(frames)) else{return false}
        preparedVocal=(recording,existing)
        return true
    }

    func finishSingingStems(recording: URL, directory: URL, digest: String,
                            trace: ModelAlignmentDiagnostics.StemTrace,
                            progress: @Sendable (Int, Int) async -> Void) async throws -> Bool {
        if MusicSingingStems.lookup(recordingSHA256:digest,modelSHA256:vocalModel.sha) != nil{return true}
        return try await finishVocalDraft(recording:recording,directory:directory,digest:digest,trace:trace,progress:progress)
    }

    private func finishVocalDraft(recording:URL,directory:URL,digest:String,
                         trace: ModelAlignmentDiagnostics.StemTrace? = nil,
                         progress:@Sendable (Int,Int) async -> Void) async throws -> Bool {
        var phase = "validateDraft"
        var stage: ModelAlignmentDiagnostics.Stage = .vocalScratchWrite
        var tile: Int?
        var metrics: [String: Int64] = [:]
        do {
        guard let draft=singingDraft,draft.recordingSHA256==digest else{throw MusicSingingStems.Failure.invalidPair}
        defer{singingDraft=nil}
        let length = try MusicSingingStems.frameCount(recording: recording)
        guard length > 0, length == draft.frames else { throw MusicSingingStems.Failure.invalidSource }
        let model = vocalModel.file(in: directory)
        let reusable=draft.analysisOnly ? nil:MusicSingingStems.lookupVocal(recordingSHA256:digest,modelSHA256:vocalModel.sha,expectedFrameCount:Int64(length))
        var ownedSession: OpaquePointer?
        defer { if let ownedSession { haptic_engine_ort_close(ownedSession) } }
        func stereoSession() throws -> OpaquePointer {
            if let loadedAssets,loadedAssets.directory==directory,let vocal=loadedAssets.vocal{return vocal}
            if let ownedSession { return ownedSession }
            guard FileManager.default.fileExists(atPath:model.path) else{throw Failure.missingAsset}
            guard try MusicModelAssets.verify(url: model, bytes: vocalModel.bytes,
                sha: vocalModel.sha) else { throw Failure.invalidAsset }
            guard let opened = model.path.withCString({ haptic_engine_ort_open($0) }) else { throw Failure.load }
            ownedSession = opened
            return opened
        }
        phase = "createCAFWriter"; stage = .vocalScratchWrite
        var writer: MusicSingingStems.Draft.Writer? = try draft.makeWriter()
        var previous: UVRMDXSignal.Stereo?
        let stride = MusicVocalBlockPlan.stride
        let total = (length + stride - 1) / stride
        await progress(0, total)
        for index in 0..<total {
            tile = index
            let window = MusicVocalBlockPlan.readWindow(for: index)
            metrics = ["tileIndex": Int64(index), "tileCount": Int64(total),
                       "windowStartMs": Int64(window.from), "windowEndMs": Int64(window.through),
                       "leadingSamples": Int64(window.leading)]
            phase = "foregroundWait"; stage = .vocalAudioRead
            try await waitForForeground()
            phase = "decodeAudio"
            if let trace { await trace.note(phase, stage: stage, metrics: metrics, tile: tile) }
            let clip = try MusicAlignmentAudioClip.read(recording, startMs: window.from, endMs: window.through,
                                                        minimumSamples: 1)
            let expected = min(stride, length - index * stride)
            let available = clip.left.count - window.leading
            metrics["expectedSamples"] = Int64(expected)
            metrics["availableSamples"] = Int64(available)
            phase = "validateDecodedTile"
            // Non-standard input sample rates may round the seek at most
            // one PCM sample away from the global 44.1 kHz output grid.
            guard available >= expected - 1, available > 0 else { throw MusicSingingStems.Failure.invalidTile }
            let count = min(expected, available)
            if let reusable {
                phase = "reuseVocalRead"; stage = .vocalAudioRead
                let range=index*stride..<(index*stride+expected)
                let vocal=try MusicSingingStems.readVocal(reusable,range:range)
                phase = "appendReusedVocal"; stage = .vocalScratchWrite
                if count<expected {
                    var l=clip.left;var r=clip.right
                    l.append(l.last ?? 0);r.append(r.last ?? 0)
                    try writer?.append(vocalLeft:vocal.left,vocalRight:vocal.right,
                        source:.init(left:l,right:r,startMs:clip.startMs),sourceOffset:window.leading)
                } else {
                    try writer?.append(vocalLeft:vocal.left,vocalRight:vocal.right,source:clip,sourceOffset:window.leading)
                }
                if let trace { await trace.note("tileComplete", stage: .vocalScratchWrite, outcome: .completed,
                                                attributes: ["reuse": "vocal"], metrics: metrics, tile: tile) }
                await progress(index+1,total)
                continue
            }
            let stem: UVRMDXSignal.Stereo
            var reusedTile = false
            if let cached = draft.readTile(index), cached.left.count >= count {
                stem = cached
                reusedTile = true
            } else {
                phase = "verifyAndLoadKim"; stage = .load
                let session = try stereoSession()
                phase = "kimInference"; stage = .vocalInference
                stem = try await Self.separateStereo(left: clip.left, right: clip.right, session: session, model: vocalModel,
                    wait: waitForForeground, progress: nil, sourceOffset: window.leading,
                    outputCount: min(MusicVocalBlockPlan.outputSamples, available))
                try Task.checkCancellation()
                // Commit the full model-specific tile (including the seam overlap) before
                // appending to the throwaway CAF pair.
                phase = "checkpointWrite"; stage = .checkpointWrite
                try draft.writeTile(index, stem)
            }
            phase = "assembleTile"; stage = .vocalAssembly
            let range = (index * stride)..<(index * stride + count)
            var leftTiles = [index: stem.left]
            var rightTiles = [index: stem.right]
            if let previous {
                leftTiles[index - 1] = previous.left
                rightTiles[index - 1] = previous.right
            }
            var left = MusicVocalBlockPlan.assemble(range, tiles: leftTiles)
            var right = MusicVocalBlockPlan.assemble(range, tiles: rightTiles)
            phase = "appendCAF"; stage = .vocalScratchWrite
            if count < expected {
                // Match the original frame count even when the source seek
                // rounded off the very last fractional sample.
                left.append(left.last ?? 0)
                right.append(right.last ?? 0)
                var sourceLeft = clip.left
                var sourceRight = clip.right
                sourceLeft.append(sourceLeft.last ?? 0)
                sourceRight.append(sourceRight.last ?? 0)
                let extended = MusicAlignmentAudioClip(left: sourceLeft, right: sourceRight, startMs: clip.startMs)
                try writer?.append(vocalLeft: left, vocalRight: right, source: extended, sourceOffset: window.leading)
            } else {
                try writer?.append(vocalLeft: left, vocalRight: right, source: clip, sourceOffset: window.leading)
            }
            previous = stem
            if let trace { await trace.note("tileComplete", stage: .vocalScratchWrite, outcome: .completed,
                                            attributes: ["reuse": reusedTile ? "checkpoint" : "inference"], metrics: metrics, tile: tile) }
            await progress(index + 1, total)
        }
        phase = "finalizeCAF"; stage = .vocalScratchWrite
        tile = nil
        metrics = ["tileCount": Int64(total), "outputFrames": Int64(length)]
        if let trace { await trace.note(phase, stage: stage, metrics: metrics) }
        writer = nil // CAF headers must be finalized before atomic publication.
        try await waitForForeground()
        phase = "verifyOriginalFingerprint"; stage = .checksum
        let verified = try await MusicReplayFingerprint.shared.resolve(recording) { url in
            try MusicAlignmentAudioClip.fingerprint(url)
        }
        guard verified.digest == digest else { throw MusicAlignmentAudioClip.Failure.audioChanged }
        phase = "publishCAFPair"; stage = .singingStemWrite
        try draft.publish(frameCount: length)
        phase = "verifyPublishedPair"
        if draft.analysisOnly {
            return MusicSingingStems.lookupVocal(recordingSHA256:digest,modelSHA256:vocalModel.sha) != nil
        }
        let verifiedPair = MusicSingingStems.lookup(recordingSHA256:digest,modelSHA256:vocalModel.sha) != nil
        guard verifiedPair else { throw MusicSingingStems.Failure.invalidPair }
        if let trace { await trace.note(phase, stage: stage, outcome: .completed, metrics: metrics) }
        return true
        } catch {
            if let trace {
                let cancelled = Task.isCancelled || error is CancellationError
                await trace.note(phase, stage: stage, outcome: cancelled ? .cancelled : .failed,
                                 reason: cancelled ? nil : .runtime, metrics: metrics, error: error, tile: tile)
            }
            throw error
        }
    }

    /// No UVR or SOFA execution: a small sample-accurate human-only
    /// window decides whether a proposed timestamp cut crosses voice.
    func continuousVoice(recording:URL,around anchorMs:Int) async throws->Bool {
        guard let preparedVocal,preparedVocal.recording==recording else{return false}
        try await waitForForeground()
        let from=max(0,anchorMs-200),through=anchorMs+200
        let range=MusicVocalBlockPlan.range(startMs:from,endMs:through)
        guard range.lowerBound<Int(preparedVocal.track.frameCount) else{return false}
        let clip=try MusicSingingStems.readVocal(preparedVocal.track,range:range)
        return MusicLyricAlignmentWindow.continuousVocalAcross(clip.mono,
            anchorSample:MusicVocalBlockPlan.sample(anchorMs)-range.lowerBound)
    }

    /// Probe a bounded neighborhood of the original human-only timeline.
    func quietBoundary(recording:URL,target:Int,minimum:Int,maximum:Int) async throws->Int? {
        guard let preparedVocal,preparedVocal.recording==recording,minimum<=maximum else{return nil}
        try await waitForForeground()
        let start=max(0,minimum-200), end=maximum+200
        let range=MusicVocalBlockPlan.range(startMs:start,endMs:end)
        guard range.lowerBound<Int(preparedVocal.track.frameCount) else{return nil}
        let clip=try MusicSingingStems.readVocal(preparedVocal.track,range:range)
        return MusicLyricAlignmentWindow.quietBoundary(clip.mono,clipStart:start,target:target,
                                                       minimum:minimum,maximum:maximum)
    }

    private func logWordEvidence(groups:[Group],ranges:[Range<Int>],intervals:[SOFAOnsetDecoder.Interval]?,
                                 accepted:Bool?,from:Int,through:Int,run:UUID?,lineID:Int?,
                                 pairedLineID:Int?=nil,firstCount:Int?=nil,offset:Int=0,scope:String="line") async {
        guard let run,let lineID,groups.count==ranges.count else{return}
        let log=ModelAlignmentDiagnostics.shared
        let boundary=pairedLineID != nil ? min(groups.count,max(0,firstCount ?? groups.count)):groups.count
        func words(_ sub:Range<Int>,base:Int)->[ModelAlignmentDiagnostics.WordEvidence] {
            sub.map{i in ModelAlignmentDiagnostics.wordEvidence(text:groups[i].text,phonemes:groups[i].phonemes,
                index:i-base+offset,range:ranges[i],intervals:intervals,initialMs:from)}
        }
        await log.noteWordEvidence(run:run,lineID:lineID,scope:pairedLineID != nil ? "joint" : scope,
            fromMs:from,throughMs:through,accepted:accepted,words:words(0..<boundary,base:0))
        if let pairedLineID,boundary<groups.count {
            await log.noteWordEvidence(run:run,lineID:pairedLineID,scope:"joint",fromMs:from,throughMs:through,
                accepted:accepted,words:words(boundary..<groups.count,base:boundary))
        }
    }

    /// Refine already located ambiguous inner words, leaving both surrounding
    /// anchor words byte-for-byte unchanged. No extra UVR pass: align reads
    /// the same prepared complete vocal CAF at exact global sample offsets.
    func refineAnchoredWords(_ original:Output,recording:URL,segments:[LanguageSegment],directory:URL,
                             diagnosticRun:UUID,diagnosticLineID:Int,externalStart:Int?=nil,externalEnd:Int?=nil,terminalOnly:Bool=false,preserveSupported:Bool=false) async throws->Output {
        let groups=segments.flatMap(\.groups)
        guard original.words.count==groups.count,let preparedVocal,preparedVocal.recording==recording else{return original}
        let certain=Set(original.supported.filter{original.words.indices.contains($0) && (original.words[$0].separatedVocalPointsMs==nil || original.words[$0].midpointAdjusted==true) && original.words[$0].partialWordEstimate != true})
            .union(original.words.indices.filter{original.words[$0].anchoredUniformStartMs != nil && original.words[$0].partialWordEstimate != true})
        let spans=MusicLyricAlignmentWindow.anchoredWordRanges(original.words.map{($0.startMs,$0.endMs)},
                    supported:Set(certain),frameMs:original.frameMs,externalStart:externalStart,externalEnd:externalEnd,preserveSupported:preserveSupported)
            .filter{!terminalOnly || $0.indices.upperBound==original.words.count}
        var output=original
        let log=ModelAlignmentDiagnostics.shared
        for (attemptIndex,span) in spans.enumerated() {
            try await waitForForeground()
            var offset=0;var selected:[LanguageSegment]=[]
            for segment in segments {
                let lo=max(0,span.indices.lowerBound-offset)
                let hi=min(segment.groups.count,span.indices.upperBound-offset)
                if lo<hi {selected.append(.init(language:segment.language,groups:Array(segment.groups[lo..<hi])))}
                offset+=segment.groups.count
            }
            guard let first=selected.first else{continue}
            let requested=selected.flatMap(\.groups)
            let plan=MusicLyricAlignmentWindow.Plan(from:span.from,through:span.through,authoredStart:span.from,
                                                   isLongGap:span.through-span.from>12_000,hasAuthoredEnd:false)
            await log.record(run:diagnosticRun,model:first.language.diagnostic,stage:.anchoredWordRepair,outcome:.started,
                inputCount:requested.count,lyricLineID:diagnosticLineID,mediaStartMs:span.from,windowEndMs:span.through)
            do {
                // A 148ms bracket is valid for display but too short for the
                // normal 240ms model entry. Do not reject the entire line.
                if attemptIndex>=8 || MusicLyricAlignmentWindow.shortLocalClip(span.through-span.from) {
                    await log.record(run:diagnosticRun,model:first.language.diagnostic,stage:.anchoredWordRepair,outcome:.deferred,
                        reason:attemptIndex>=8 ? .insufficientConfidence:.shortAnchoredWindow,lyricLineID:diagnosticLineID,mediaStartMs:span.from,windowEndMs:span.through)
                    throw Failure.weakBoundaryEvidence
                }
                var corrected:Output
                if selected.count==1 {
                    corrected=try await align(recording:recording,startMs:span.from,endMs:span.through,groups:requested,
                        language:first.language,directory:directory,longLine:plan.isLongGap ? plan:nil,nextStartMs:nil,
                        diagnosticRun:diagnosticRun,diagnosticLineID:diagnosticLineID,authoredStartMs:span.from,diagnosticOffset:span.indices.lowerBound,diagnosticScope:preserveSupported ? "localSeam":"local",allowLocalRepair:preserveSupported)
                } else {
                    corrected=try await alignMixed(recording:recording,startMs:span.from,endMs:span.through,segments:selected,
                        directory:directory,longLine:plan.isLongGap ? plan:nil,nextStartMs:nil,
                        diagnosticRun:diagnosticRun,diagnosticLineID:diagnosticLineID,authoredStartMs:span.from,diagnosticOffset:span.indices.lowerBound,diagnosticScope:preserveSupported ? "localSeam":"local",allowLocalRepair:preserveSupported,separationProgress:nil)
                }
                if preserveSupported,corrected.supported.count<span.indices.count,
                   let partial=try await preservePartialWords(corrected,recording:recording,floor:span.from,ceiling:span.through,outerAnchorsConfirmed:true) {
                    corrected=partial
                }
                guard corrected.words.map(\.text)==Array(original.words[span.indices]).map(\.text),
                      corrected.words.count==span.indices.count,MusicAlignmentSidecarStore.isConfirmed(corrected.words),
                      (corrected.supported.count==span.indices.count || (preserveSupported && corrected.words.indices.allSatisfy{corrected.supported.contains($0) || corrected.words[$0].anchoredUniformStartMs != nil})),
                      corrected.words.allSatisfy({$0.anchoredUniformStartMs != nil || $0.endMs-$0.startMs>=max(18,corrected.frameMs)}),
                      let start=corrected.words.first?.startMs,let end=corrected.words.last?.endMs,
                      start>=span.from,end<=span.through else{throw Failure.weakBoundaryEvidence}
                output.words.replaceSubrange(span.indices,with:corrected.words)
                output.supported.subtract(span.indices)
                output.supported.formUnion(corrected.supported.map{$0+span.indices.lowerBound})
                await log.record(run:diagnosticRun,model:first.language.diagnostic,stage:.anchoredWordRepair,outcome:.completed,
                    outputCount:corrected.words.count,lyricLineID:diagnosticLineID,mediaStartMs:span.from,windowEndMs:span.through)
            } catch {
                if Task.isCancelled || error is CancellationError {throw error}
                await log.record(run:diagnosticRun,model:first.language.diagnostic,stage:.anchoredWordRepair,outcome:.failed,
                    reason:.weakBoundaryEvidence,lyricLineID:diagnosticLineID,mediaStartMs:span.from,windowEndMs:span.through)
                // Only acoustic uncertainty permits a uniform display
                // fallback; infrastructure or recording errors still fail.
                guard let failure=error as? Failure else{throw error}
                switch failure {
                case .noAlignment,.weakBoundaryEvidence,.exhaustedAcousticRetry,.boundary,.unreliableLongLine,.koreanLate,.koreanShort:break
                case .invalidInput,.inference,.load,.missingAsset,.invalidAsset:break
                default:throw error
                }
                let originals=Array(original.words[span.indices])
                guard let times=MusicLyricAlignmentWindow.uniformWordTimes(weights:originals.map{max(1,$0.text.count)},from:span.from,through:span.through) else{throw Failure.exhaustedAcousticRetry}
                let stereo=try MusicSingingStems.readVocal(preparedVocal.track,
                    range:MusicVocalBlockPlan.range(startMs:span.from,endMs:span.through))
                let attacks=try MusicKoreanTimingSafety.vocalAttacks(stereo.mono,startingMs:span.from)
                let uniform=zip(originals,times).map { word,time in
                    MusicAlignmentSidecar.Word(text:word.text,startMs:time.start,endMs:time.end,
                        joinsPriorDisplayWord:word.joinsPriorDisplayWord,
                        separatedVocalPointsMs:Array(attacks.filter{time.start<=$0 && $0<time.end}.prefix(24)),anchoredUniformStartMs:span.from)
                }
                output.words.replaceSubrange(span.indices,with:uniform)
                // Never mark interpolated words as having precise phonemes.
                output.supported.subtract(span.indices)
                await log.record(run:diagnosticRun,model:first.language.diagnostic,stage:.anchoredUniformHighlight,outcome:.completed,
                    outputCount:uniform.count,lyricLineID:diagnosticLineID,mediaStartMs:span.from,windowEndMs:span.through)
            }
        }
        return output
    }

    /// Save acoustic evidence already located in a candidate even if a few
    /// words cannot be bracketed yet. Unknown words keep only a bounded
    /// display candidate and real vocal attacks; they remain pending.
    func preservePartialWords(_ original:Output,recording:URL,floor:Int,ceiling:Int,
                              forceUncertain:Set<Int>=[],outerAnchorsConfirmed:Bool=false) async throws->Output? {
        let known=original.words.indices.filter{i in
            !forceUncertain.contains(i) && original.words[i].partialWordEstimate != true &&
            (original.supported.contains(i) || original.words[i].anchoredUniformStartMs != nil || original.words[i].midpointAdjusted==true)
        }
        guard let preparedVocal,preparedVocal.recording==recording,!original.words.isEmpty,
              (outerAnchorsConfirmed ? !known.isEmpty : known.count>=2 && known.count*2>=original.words.count),
              known.allSatisfy({let w=original.words[$0];return w.startMs>=floor && w.endMs<=ceiling && w.endMs>w.startMs}) else{return nil}
        let certain=Set(known);var output=original
        var any=false;var i=0
        while i<original.words.count {
            guard !certain.contains(i) else{i+=1;continue}
            let lo=i
            while i<original.words.count,!certain.contains(i){i+=1}
            let range=lo..<i,sourceWords=Array(original.words[range])
            // Keep reliable adjacent words byte-for-byte. Only the uncertain
            // block is clamped to the available interval; never alter a known
            // phoneme to manufacture room for a missing one.
            let begin=max(floor,lo>0 ? original.words[lo-1].endMs:(outerAnchorsConfirmed ? floor:sourceWords[0].startMs))
            let end=min(ceiling,i<original.words.count ? original.words[i].startMs:(outerAnchorsConfirmed ? ceiling:sourceWords.last!.endMs))
            guard let times=MusicLyricAlignmentWindow.uniformWordTimes(weights:sourceWords.map{max(1,$0.text.count)},from:begin,through:end)
                ?? MusicLyricAlignmentWindow.uniformWordTimes(weights:Array(repeating:1,count:range.count),from:begin,through:end)
            else{return nil}
            let stereo=try MusicSingingStems.readVocal(preparedVocal.track,
                range:MusicVocalBlockPlan.range(startMs:begin,endMs:end))
            let attacks=try MusicKoreanTimingSafety.vocalAttacks(stereo.mono,startingMs:begin)
            let bracketed=outerAnchorsConfirmed || lo>0 && i<original.words.count
            let corrected=zip(sourceWords,times).map { word,t in
                MusicAlignmentSidecar.Word(text:word.text,startMs:t.start,endMs:t.end,
                    joinsPriorDisplayWord:word.joinsPriorDisplayWord,separatedVocalPointsMs:Array(attacks.filter{t.start<=$0 && $0<t.end}.prefix(24)),
                    anchoredUniformStartMs:begin,partialWordEstimate:bracketed ? nil:true)
            }
            output.words.replaceSubrange(range,with:corrected)
            output.supported.subtract(range);any=true
        }
        return any ? output:nil
    }

    /// Prevent a long instrumental outro from forcing the last phoneme to
    /// occupy the entire 24-second candidate window. The underlying helper
    /// requires measurable voice and a genuine trailing quiet interval.
    func measuredVocalTail(recording:URL,from:Int,through:Int,authoredStart:Int) async throws->Int? {
        guard let preparedVocal,preparedVocal.recording==recording,through-from<=MusicLyricAlignmentWindow.maximumWindowMs,
              (0...500).contains(authoredStart-from) else{return nil}
        try await waitForForeground()
        let samples=try MusicSingingStems.readVocal(preparedVocal.track,range:MusicVocalBlockPlan.range(startMs:from,endMs:through)).mono
        guard let ending=try MusicLyricAlignmentWindow.vocalTail(samples,sampleRate:44_100,anchorMs:authoredStart-from) else{return nil}
        return from+Int(Double(ending)/44.1)
    }

    /// Only an unresolved row with newly reliable neighboring bounds takes
    /// this late first-pass route. It must use the already prepared CAF.
    func completeMissingRow(recording:URL,segments:[LanguageSegment],directory:URL,plan:MusicLyricAlignmentWindow.Plan,
                            previous:Int?,next:Int?,diagnosticRun:UUID,diagnosticLineID:Int,minimumRawSeamSplit:Int?=nil) async throws->Output? {
        guard preparedVocal?.recording==recording,let first=segments.first,plan.through-plan.from>=240 else{return nil}
        let result:Output
        if segments.count==1 {
            result=try await align(recording:recording,startMs:plan.from,endMs:plan.through,groups:first.groups,
                language:first.language,directory:directory,longLine:plan.isLongGap ? plan:nil,nextStartMs:nil,
                diagnosticRun:diagnosticRun,diagnosticLineID:diagnosticLineID,authoredStartMs:plan.authoredStart,
                diagnosticScope:"autoNeighbor",allowLocalRepair:true)
        } else {
            result=try await alignMixed(recording:recording,startMs:plan.from,endMs:plan.through,segments:segments,
                directory:directory,longLine:plan.isLongGap ? plan:nil,nextStartMs:nil,diagnosticRun:diagnosticRun,
                diagnosticLineID:diagnosticLineID,authoredStartMs:plan.authoredStart,diagnosticScope:"autoNeighbor",allowLocalRepair:true,separationProgress:nil)
        }
        let rawEligible=minimumRawSeamSplit.map{MusicLyricAlignmentWindow.acceptsRawSeam(total:result.words.count,split:$0,supported:result.supported)} ?? false
        let refined=try await refineAnchoredWords(result,recording:recording,segments:segments,directory:directory,
            diagnosticRun:diagnosticRun,diagnosticLineID:diagnosticLineID,externalStart:previous.map{max(plan.from,$0)},externalEnd:next.map{min(plan.through,$0)},
            preserveSupported:rawEligible)
        // Preserve the previous recovery path when local acoustic repair
        // improves an initially weak candidate. Raw OR newly proven evidence
        // is sufficient; neither visual interpolation nor silence adds proof.
        if let split=minimumRawSeamSplit,!rawEligible,
           !MusicLyricAlignmentWindow.acceptsRawSeam(total:refined.words.count,split:split,supported:refined.supported) {throw Failure.weakBoundaryEvidence}
        return refined
    }

    /// Resolve a bounded cross-line seam in the already separated track.
    /// Exact acoustic evidence first. If both sides have real interior
    /// anchors, the few inseparable words may share a uniform display span.
    func repairBracketedSeam(recording:URL,segments:[LanguageSegment],directory:URL,
                            from:Int,through:Int,split:Int,allowUniform:Bool,
                            diagnosticRun:UUID,diagnosticLineID:Int) async throws->Output? {
        let groups=segments.flatMap(\.groups)
        guard let preparedVocal,preparedVocal.recording==recording,
              !groups.isEmpty,split>=0,split<=groups.count,
              through-from>=groups.count,through-from<=MusicLyricAlignmentWindow.maximumWindowMs else{return nil}
        var merged:[LanguageSegment]=[]
        for segment in segments {
            if let last=merged.last,last.language==segment.language {
                merged[merged.count-1] = .init(language:last.language,groups:last.groups+segment.groups)
            } else {merged.append(segment)}
        }
        if through-from>=240 {
            let plan=MusicLyricAlignmentWindow.Plan(from:from,through:through,authoredStart:from,
                isLongGap:through-from>MusicLyricAlignmentWindow.shortWindowMs,hasAuthoredEnd:false)
            do {
                if let fixed=try await completeMissingRow(recording:recording,segments:merged,directory:directory,plan:plan,
                     previous:from,next:through,diagnosticRun:diagnosticRun,diagnosticLineID:diagnosticLineID,
                     minimumRawSeamSplit:allowUniform ? nil:split),
                   fixed.words.count==groups.count,fixed.words.map(\.text)==groups.map(\.text),
                   fixed.words.first!.startMs>=from,fixed.words.last!.endMs<=through {
                    if MusicAlignmentSidecarStore.isConfirmed(fixed.words),
                       fixed.words.indices.allSatisfy({fixed.supported.contains($0) || fixed.words[$0].anchoredUniformStartMs != nil || fixed.words[$0].midpointAdjusted==true}) {return fixed}
                    // Whole missing sentence: do not invent a whole row.
                    // Its already supported words may still be published with
                    // individual pending estimates rather than discarded.
                    if !allowUniform,let partial=try await preservePartialWords(fixed,recording:recording,floor:from,ceiling:through) {
                        return partial
                    }
                }
            } catch {
                if Task.isCancelled || error is CancellationError {throw error}
                guard let failure=error as? Failure else{throw error}
                switch failure {
                case .noAlignment,.weakBoundaryEvidence,.exhaustedAcousticRetry,.boundary,.unreliableLongLine,.koreanLate,.koreanShort:break
                default:throw error
                }
            }
        }
        guard allowUniform,through-from<=6_000,let times=MusicLyricAlignmentWindow.uniformWordTimes(
            weights:groups.map{max(1,$0.text.count)},from:from,through:through) else{return nil}
        let stereo=try MusicSingingStems.readVocal(preparedVocal.track,
            range:MusicVocalBlockPlan.range(startMs:from,endMs:through))
        let pcm=stereo.mono
        // Silence alone cannot establish a sung word.
        guard !pcm.isEmpty,pcm.contains(where:{abs($0)>=0.003}) else{return nil}
        let attacks=try MusicKoreanTimingSafety.vocalAttacks(pcm,startingMs:from)
        let words=zip(groups,times).map{group,t in
            MusicAlignmentSidecar.Word(text:group.text,startMs:t.start,endMs:t.end,joinsPriorDisplayWord:group.joinsPriorDisplayWord,
                separatedVocalPointsMs:Array(attacks.filter{t.start<=$0 && $0<t.end}.prefix(24)),anchoredUniformStartMs:from)
        }
        return Output(words:words,run:diagnosticRun)
    }

    private func sharedVocal(recording: URL, directory: URL, startMs: Int, endMs: Int,
                             session: OpaquePointer?,
                             progress: (@Sendable (Int, Int) async -> Void)?,
                             run: UUID, diagnosticRun: UUID?, diagnosticLineID: Int?) async throws
        -> (pcm: [Float], fetchedTiles: Int, newRuns: Int) {
        if vocalRecording != recording || vocalDirectory != directory {
            vocalRecording = recording
            vocalDirectory = directory
            vocalTiles.removeAll(keepingCapacity: true)
            vocalLRU.removeAll(keepingCapacity: true)
        }
        let range = MusicVocalBlockPlan.range(startMs: startMs, endMs: endMs)
        if let preparedVocal,preparedVocal.recording==recording {
            try await waitForForeground()
            let stereo=try MusicSingingStems.readVocal(preparedVocal.track,range:range)
            let pcm=stereo.mono
            guard pcm.count>=2048 else{throw MusicAlignmentAudioClip.Failure.emptyAudio}
            await progress?(1,1)
            return (pcm:pcm,fetchedTiles:0,newRuns:0)
        }
        // Only preview/test callers without a prepared full track use the
        // legacy bounded tile path. A prepared track read failure cannot
        // covertly trigger fresh separation.
        guard let session else{throw Failure.load}
        let needed = MusicVocalBlockPlan.tiles(for: range)
        var available: [Int: [Float]] = [:]
        var newRuns = 0
        func reportFailure(_ stage: ModelAlignmentDiagnostics.Stage, error: Error,
                           started: ContinuousClock.Instant, from: Int, through: Int,
                           tile: Int?, reason: ModelAlignmentDiagnostics.Reason = .runtime) async {
            await ModelAlignmentDiagnostics.shared.record(run: run, model: vocalModel.diagnostic,
                stage: stage, outcome: .failed, reason: reason, elapsedMs: Self.ms(started),
                mediaStartMs: from, windowEndMs: through, detailRun: diagnosticRun,
                stageDetailLineID: diagnosticLineID, failureDetail: .init(error, tileIndex: tile))
        }
        let assemblyStarted = ContinuousClock.now
        for index in needed {
            try await waitForForeground()
            if let cached = vocalTiles[index] {
                available[index] = cached
            } else if let cached = singingDraft?.readTile(index)?.mono {
                available[index] = cached
                vocalTiles[index] = cached
            } else {
                let window = MusicVocalBlockPlan.readWindow(for: index)
                let clip: MusicAlignmentAudioClip
                let readStarted = ContinuousClock.now
                do {
                    clip = try MusicAlignmentAudioClip.read(recording, startMs: window.from, endMs: window.through)
                } catch MusicAlignmentAudioClip.Failure.emptyAudio {
                    // A tail tile may legitimately extend past EOF. Report
                    // only if the requested range cannot be assembled below.
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    await reportFailure(.vocalAudioRead, error: error, started: readStarted,
                        from: window.from, through: window.through, tile: index, reason: .unreadableAudio)
                    if Self.canFallbackFromAudioRead(error) {
                        throw LocalVocalFailure(reason: .unreadableAudio)
                    }
                    throw error
                }
                let count = min(MusicVocalBlockPlan.outputSamples, clip.left.count - window.leading)
                guard count > 0 else { break }
                let separationStarted = ContinuousClock.now
                let stereo: UVRMDXSignal.Stereo
                do {
                    stereo = try await Self.separateStereo(left: clip.left, right: clip.right,
                        session: session, model: vocalModel, wait: waitForForeground, progress: nil,
                        sourceOffset: window.leading, outputCount: count)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    let stage: ModelAlignmentDiagnostics.Stage
                    switch error {
                    case UVRMDXSignal.Problem.invalidPCM: stage = .vocalSignalPreparation
                    case UVRMDXSignal.Problem.invalidTensor, is VocalRuntimeFailure: stage = .vocalInference
                    default: stage = .vocalSignalPreparation
                    }
                    await reportFailure(stage, error: error, started: separationStarted,
                        from: window.from, through: window.through, tile: index)
                    switch error {
                    case UVRMDXSignal.Problem.invalidPCM, UVRMDXSignal.Problem.invalidTensor, is VocalRuntimeFailure:
                        throw LocalVocalFailure(reason: .runtime)
                    default:
                        // FFT setup and unrelated errors are not evidence of a bad lyric.
                        throw error
                    }
                }
                try Task.checkCancellation()
                if let draft = singingDraft {
                    let writeStarted = ContinuousClock.now
                    do { try draft.writeTile(index, stereo) }
                    catch {
                        singingDraft = nil
                        try Task.checkCancellation()
                        await reportFailure(.vocalScratchWrite, error: error, started: writeStarted,
                            from: window.from, through: window.through, tile: index)
                    }
                }
                let result = stereo.mono
                available[index] = result
                vocalTiles[index] = result
                newRuns += 1
            }
            vocalLRU.removeAll { $0 == index }
            vocalLRU.append(index)
            if vocalLRU.count > MusicVocalBlockPlan.cacheCapacity {
                let oldest = vocalLRU.removeFirst()
                vocalTiles.removeValue(forKey: oldest)
            }
            await progress?(available.count, needed.count)
        }
        let pcm = MusicVocalBlockPlan.assemble(range, tiles: available)
        guard pcm.count >= 2048 else {
            try Task.checkCancellation()
            await reportFailure(.vocalAssembly, error: MusicAlignmentAudioClip.Failure.emptyAudio,
                started: assemblyStarted, from: startMs, through: endMs, tile: nil, reason: .unreadableAudio)
            throw LocalVocalFailure(reason: .unreadableAudio)
        }
        return (pcm, available.count, newRuns)
    }

    private static func canFallbackFromAudioRead(_ error: Error) -> Bool {
        if let failure = error as? MusicAlignmentAudioClip.Failure {
            switch failure {
            case .unsupportedAudio, .invalidWindow, .emptyAudio: return true
            case .audioChanged: return false
            }
        }
        let native = error as NSError
        // Preserve systemic I/O failures, even when AVFoundation wraps them.
        var current: NSError? = native
        for _ in 0..<4 {
            guard let candidate = current else { break }
            if [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains(candidate.domain) { return false }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return native.domain == "AVFoundationErrorDomain" || native.domain == "NSOSStatusErrorDomain"
    }

    private func assets(directory: URL, language: MusicSOFALanguage,requiresVocal:Bool=true) throws -> Assets {
        if let loadedAssets,loadedAssets.directory==directory,loadedAssets.language==language,(!requiresVocal || loadedAssets.vocal != nil) {
            return loadedAssets
        }
        loadedAssets = nil
        let uvr = vocalModel.file(in: directory)
        let aligner = directory.appendingPathComponent("SOFA-\(language.rawValue).onnx")
        let configFile = directory.appendingPathComponent("SOFA-\(language.rawValue)-config.json")
        let hash = language.fingerprint
        guard (requiresVocal ? [uvr,aligner,configFile]:[aligner,configFile]).allSatisfy({FileManager.default.fileExists(atPath:$0.path)}) else { throw Failure.missingAsset }
        let configInfo = try configFile.resourceValues(forKeys: [.fileSizeKey])
        let vocalValid=requiresVocal ? try MusicModelAssets.verify(url:uvr,bytes:vocalModel.bytes,sha:vocalModel.sha):true
        guard let size = configInfo.fileSize, (1...65536).contains(size),
              try MusicModelAssets.verify(url: configFile, bytes: size, sha: hash.config),
              vocalValid,
              try MusicModelAssets.verify(url: aligner, bytes: hash.bytes, sha: hash.model) else { throw Failure.invalidAsset }
        let cfg = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configFile))
        guard cfg.schemaVersion == 1, cfg.language == language.rawValue, (8000...48000).contains(cfg.sampleRate),
              (1...4096).contains(cfg.hopLength), (1...16).contains(cfg.scaleFactor),
              (2...256).contains(cfg.vocabularySize) else { throw Failure.invalidAsset }
        try Task.checkCancellation()
        let verified = try Assets(directory: directory, language: language, config: cfg,
                                  uvr: requiresVocal ? uvr:nil, sofa: aligner)
        loadedAssets = verified
        return verified
    }

    func align(recording: URL, startMs: Int, endMs: Int, groups: [Group],
               language: MusicSOFALanguage, directory: URL,
               longLine: MusicLyricAlignmentWindow.Plan? = nil, authoredEndMs: Int? = nil,
               nextStartMs: Int? = nil, headProbe: Bool = false,
               diagnosticRun: UUID? = nil, diagnosticLineID: Int? = nil, authoredStartMs: Int? = nil,
               diagnosticPairedLineID:Int?=nil,diagnosticFirstCount:Int?=nil,diagnosticOffset:Int=0,diagnosticScope:String="line",allowLocalRepair:Bool=false,
               separationProgress: (@Sendable (Int, Int) async -> Void)? = nil) async throws -> Output {
        try await waitForForeground()
        let verified = try assets(directory:directory,language:language,requiresVocal:preparedVocal?.recording != recording)
        let cfg = verified.config
        let guardedEnd = MusicLyricAlignmentWindow.guardedEnd(end: min(endMs, startMs + MusicAlignmentAudioClip.maxWindowMs), nextStart: nextStartMs,
            sampleRate: cfg.sampleRate, hop: cfg.hopLength, scale: cfg.scaleFactor)
        guard guardedEnd - startMs >= 240 else { throw Failure.invalidInput }
        let run = UUID()
        let log = ModelAlignmentDiagnostics.shared
        let started = ContinuousClock.now
        await log.record(run: run, model: vocalModel.diagnostic, stage: .sharedVocalBlocks, outcome: .started,
            mediaStartMs: startMs, windowEndMs: guardedEnd, detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
        let vocal: (pcm: [Float], fetchedTiles: Int, newRuns: Int)
        do {
            vocal = try await sharedVocal(recording: recording, directory: directory, startMs: startMs,
                endMs: guardedEnd, session: verified.vocal, progress: separationProgress,
                run: run, diagnosticRun: diagnosticRun, diagnosticLineID: diagnosticLineID)
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            await log.record(run: run, model: vocalModel.diagnostic, stage: .sharedVocalBlocks,
                outcome: cancelled ? .cancelled : .failed, reason: cancelled ? nil : .runtime,
                elapsedMs: Self.ms(started), mediaStartMs: startMs, windowEndMs: guardedEnd,
                detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            throw error
        }
        await log.record(run: run, model: vocalModel.diagnostic, stage: .sharedVocalBlocks, outcome: .completed,
            reason: vocal.newRuns == 0 ? .reusedVocalBlocks : nil, elapsedMs: Self.ms(started),
            inputCount: vocal.fetchedTiles, outputCount: vocal.newRuns, detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
        return try await align(left44K: [], right44K: [], groups: groups,
                               initialMs: startMs, language: language, directory: directory, longLine: longLine,
                               authoredEndMs: authoredEndMs, headProbe: headProbe,
                               diagnosticRun: diagnosticRun, diagnosticLineID: diagnosticLineID, authoredStartMs: authoredStartMs,
                               diagnosticPairedLineID:diagnosticPairedLineID,diagnosticFirstCount:diagnosticFirstCount,diagnosticOffset:diagnosticOffset,diagnosticScope:diagnosticScope,allowLocalRepair:allowLocalRepair,
                               preSeparatedVocal: vocal.pcm, runID: run)
    }

    /// Score each language once on the same Kim vocal clip. Decode the
    /// combined phone order once, rather than splitting on estimated word time.
    func alignMixed(recording: URL, startMs: Int, endMs: Int, segments: [LanguageSegment],
                    directory: URL, longLine: MusicLyricAlignmentWindow.Plan?, nextStartMs: Int?,
                    diagnosticRun: UUID, diagnosticLineID: Int, authoredStartMs: Int,diagnosticOffset:Int=0,diagnosticScope:String="line",allowLocalRepair:Bool=false,
                    separationProgress: (@Sendable (Int, Int) async -> Void)?) async throws -> Output {
        let languages = Array(Set(segments.map(\.language))).sorted { $0.rawValue < $1.rawValue }
        let groups = segments.flatMap(\.groups)
        guard languages.count >= 2, (1...90).contains(groups.count),
              (1...599).contains(groups.reduce(0) { $0 + $1.phonemes.count + 1 }) else { throw Failure.invalidInput }
        let log = ModelAlignmentDiagnostics.shared
        let run = UUID()
        let started = ContinuousClock.now
        let clipEnd = try mixedClipEnd(startMs: startMs,
                                      endMs: endMs, nextStartMs: nextStartMs)
        let vocal: (pcm: [Float], fetchedTiles: Int, newRuns: Int)
        do {
            vocal = try await mixedVocal(recording: recording, directory: directory, language: languages[0],
                startMs: startMs, endMs: clipEnd, progress: separationProgress,
                run: run, diagnosticRun: diagnosticRun, diagnosticLineID: diagnosticLineID)
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            await log.record(run: run, model: vocalModel.diagnostic, stage: .sharedVocalBlocks,
                outcome: cancelled ? .cancelled : .failed, reason: cancelled ? nil : .runtime,
                elapsedMs: Self.ms(started), mediaStartMs: startMs, windowEndMs: clipEnd,
                detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            throw error
        }
        await log.record(run: run, model: vocalModel.diagnostic, stage: .sharedVocalBlocks, outcome: .completed,
                         reason: vocal.newRuns == 0 ? .reusedVocalBlocks : nil,
                         elapsedMs: Self.ms(started), inputCount: vocal.fetchedTiles, outputCount: vocal.newRuns,
                         mediaStartMs: startMs, windowEndMs: clipEnd, detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
        // Frame grid is shared; each score matrix maps back to that model's
        // own original frames. Keep only one native SOFA session at a time.
        let step = 0.010
        let frames = Int(Double(vocal.pcm.count) / 44_100 / step)
        guard (2...2400).contains(frames) else { throw Failure.invalidInput }
        var groupPhones = [[Int]](repeating: [], count: groups.count)
        var groupRanges: [Range<Int>] = []
        var offset = 0
        for segment in segments {
            groupRanges.append(offset..<(offset + segment.groups.count))
            offset += segment.groups.count
        }
        var columns: [[Float]] = []
        var support: [[Bool]] = []
        var silence = [Float](repeating: .infinity, count: frames)
        var edges = [Float](repeating: 0, count: frames)
        for language in languages {
            try await waitForForeground()
            await log.record(run: run, model: language.diagnostic, stage: .alignment, outcome: .started,
                             detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            do {
                let verified = try assets(directory:directory,language:language,requiresVocal:false)
                let cfg = verified.config
                let pcm = Self.resample(vocal.pcm, to: cfg.sampleRate)
                let nativeCount = pcm.count * cfg.scaleFactor / cfg.hopLength
                guard (2...20_000).contains(nativeCount) else { throw Failure.invalidInput }
                let seconds = Double(cfg.hopLength) / Double(cfg.sampleRate * cfg.scaleFactor)
                let indices = segments.indices.filter { segments[$0].language == language }.flatMap { groupRanges[$0] }
                var nativeGroups: [[Int]] = []
                var sequence = [0]
                for i in indices {
                    guard (1...36).contains(groups[i].phonemes.count) else { throw Failure.invalidInput }
                    let ids = try groups[i].phonemes.map { phoneme -> Int in
                        guard let id = cfg.phonemes[phoneme], (1..<cfg.vocabularySize).contains(id)
                        else { throw Failure.invalidInput }
                        return id
                    }
                    nativeGroups.append(ids)
                    sequence += ids + [0]
                }
                let values = try Self.sofaScores(pcm: pcm, phones: sequence, frames: nativeCount,
                                                vocab: cfg.vocabularySize, session: verified.alignment)
                let nativeFrames = (0..<frames).map { min(nativeCount - 1, Int((Double($0) * step / seconds).rounded())) }
                let strongest = nativeFrames.map { index in
                    let base = index * cfg.vocabularySize
                    return values.score[base..<(base + cfg.vocabularySize)].max() ?? 0
                }
                for t in 0..<frames {
                    let frame = nativeFrames[t]
                    silence[t] = min(silence[t], values.score[frame * cfg.vocabularySize] - strongest[t])
                    edges[t] += values.edge[frame] / Float(languages.count)
                }
                var combinedID: [Int: Int] = [:]
                for (groupIndex, ids) in zip(indices, nativeGroups) {
                    for id in ids {
                        if combinedID[id] == nil {
                            combinedID[id] = columns.count + 1
                            let scores = nativeFrames.enumerated().map { i, f in values.score[f * cfg.vocabularySize + id] - strongest[i] }
                            columns.append(scores)
                            support.append(scores.enumerated().map { i, score in
                                score >= -1.5 && score >= values.score[nativeFrames[i] * cfg.vocabularySize] - strongest[i]
                            })
                        }
                        groupPhones[groupIndex].append(combinedID[id]!)
                    }
                }
                await log.record(run: run, model: language.diagnostic, stage: .alignment, outcome: .completed,
                                 inputCount: sequence.count, outputCount: indices.count,
                                 detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            } catch {
                await log.record(run: run, model: language.diagnostic, stage: .alignment,
                    outcome: error is CancellationError ? .cancelled : .failed,
                    reason: error is CancellationError ? nil : .incompatibleModel,
                    detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
                throw error
            }
        }
        try await waitForForeground()
        let vocab = 1 + columns.count
        guard vocab <= 512 else { throw Failure.invalidInput }
        var scores: [Float] = []
        var evidence: [Bool] = []
        scores.reserveCapacity(frames * vocab)
        evidence.reserveCapacity(frames * vocab)
        for frame in 0..<frames {
            scores.append(silence[frame])
            evidence.append(false)
            for i in columns.indices {
                scores.append(columns[i][frame])
                evidence.append(support[i][frame])
            }
        }
        var phones = [0]
        var ranges: [Range<Int>] = []
        for ids in groupPhones {
            guard !ids.isEmpty else { throw Failure.noAlignment }
            ranges.append(phones.count..<(phones.count + ids.count))
            phones += ids + [0]
        }
        let bounds = SOFAOnsetDecoder.Bounds(firstStartThroughFrame: max(0, (authoredStartMs + 1_300 - startMs) / 10),
                                             finalStartThroughFrame: frames - 2)
        var observed:[SOFAOnsetDecoder.Interval]?;var decoderAccepted:Bool?
        let decoded=SOFAOnsetDecoder.decode(phones: phones, vocab: vocab, probability: scores,
            edges: edges, edgeDiff: Array(repeating: 0, count: frames), frameSeconds: step,
            requireAcousticSupport: true, bounds: bounds, evidenceMask: evidence,evidenceObserver:{observed=$0;decoderAccepted=$1})
        await logWordEvidence(groups:groups,ranges:ranges,intervals:observed,accepted:decoderAccepted,from:startMs,through:clipEnd,
            run:diagnosticRun,lineID:diagnosticLineID,offset:diagnosticOffset,scope:diagnosticScope)
        let intervals:[SOFAOnsetDecoder.Interval]
        if let decoded {intervals=decoded}
        else if allowLocalRepair,let observed,(MusicLyricAlignmentWindow.eligiblePartialPath(total:observed.count,supported:observed.filter(\.acousticallySupported).count) ||
                        (diagnosticScope=="localSeam" && observed.filter(\.acousticallySupported).count>=2)) {
            intervals=observed
            await log.record(run:diagnosticRun,model:segments[0].language.diagnostic,stage:.timestampValidation,outcome:.deferred,reason:.weakBoundaryEvidence,lyricLineID:diagnosticLineID)
        } else {try Task.checkCancellation();throw Failure.weakBoundaryEvidence}
        try Task.checkCancellation()
        let indexed = Dictionary(uniqueKeysWithValues: intervals.map { ($0.phoneIndex, $0) })
        var words: [MusicAlignmentSidecar.Word] = []
        for (index, range) in ranges.enumerated() {
            guard let first = indexed[range.lowerBound], let last = indexed[range.upperBound - 1] else { throw Failure.noAlignment }
            let start = startMs + Int((first.start * 1000).rounded())
            let end = min(clipEnd, startMs + Int((last.end * 1000).rounded()))
            guard start>=startMs,end>start else{throw Failure.noAlignment}
            let group = groups[index]
            let inner = Set(group.startOffsets.filter { (1..<range.count).contains($0) }.compactMap { i in
                indexed[range.lowerBound + i].map { startMs + Int(($0.start * 1000).rounded()) }
            }).filter { $0 > start && $0 < end }.sorted()
            let word=MusicAlignmentSidecar.Word(text:group.text,startMs:start,endMs:end,
                joinsPriorDisplayWord:group.joinsPriorDisplayWord ? true:nil,interiorStartsMs:inner.isEmpty ? nil:inner)
            guard MusicAlignmentSidecar.Word.appendResolvingOverlap(word,to:&words,
                leftSupported:index>0 && ranges[index-1].allSatisfy{indexed[$0]?.acousticallySupported==true},
                rightSupported:range.allSatisfy{indexed[$0]?.acousticallySupported==true}) else{throw Failure.noAlignment}
        }
        for groups in groupRanges {
            let phones = groups.flatMap { ranges[$0] }
            let matches = phones.filter { indexed[$0]?.acousticallySupported == true }
            if !( !phones.isEmpty && matches.count * 5 >= phones.count * 3 &&
                  phones.prefix(3).contains(where: { indexed[$0]?.acousticallySupported == true }) &&
                  phones.suffix(3).contains(where: { indexed[$0]?.acousticallySupported == true }) ) {
                guard allowLocalRepair else{throw Failure.weakBoundaryEvidence}
            }
        }
        if let longLine, let issue = MusicLyricAlignmentWindow.boundaryIssue(
            words.map { (start: $0.startMs, end: $0.endMs) },
            authoredStart: longLine.authoredStart, clipEnd: clipEnd,
            requiresTailClearance: false, minimumWordMs: 20,
            acousticShortWords: Set(ranges.indices.filter { i in
                ranges[i].allSatisfy { indexed[$0]?.acousticallySupported == true }
            })) {
            if allowLocalRepair && issue == .compressedWord {
                await log.record(run:diagnosticRun,model:segments[0].language.diagnostic,stage:.timestampValidation,outcome:.deferred,reason:.compressedPronunciation,lyricLineID:diagnosticLineID)
            } else {throw Failure.boundary(issue)}
        }
        return .init(words: words, run: run, supported: Set(ranges.indices.filter { i in
            ranges[i].allSatisfy { indexed[$0]?.acousticallySupported == true }
        }), frameMs: 10, clipEndMs: clipEnd)
    }

    private func mixedClipEnd(startMs: Int,
                              endMs: Int, nextStartMs: Int?) throws -> Int {
        // The original guard uses a model frame length; use a 5 ms frame
        // before the next anchor when one is trusted by this plan.
        let end = MusicLyricAlignmentWindow.guardedEnd(end: min(endMs, startMs + MusicAlignmentAudioClip.maxWindowMs),
            nextStart: nextStartMs, sampleRate: 1000, hop: 5, scale: 1)
        guard end - startMs >= 240 else { throw Failure.invalidInput }
        return end
    }

    private func mixedVocal(recording: URL, directory: URL, language: MusicSOFALanguage,
                            startMs: Int, endMs: Int, progress: (@Sendable (Int, Int) async -> Void)?,
                            run: UUID, diagnosticRun: UUID, diagnosticLineID: Int) async throws
    -> (pcm: [Float], fetchedTiles: Int, newRuns: Int) {
        let asset = try assets(directory:directory,language:language,requiresVocal:preparedVocal?.recording != recording)
        return try await sharedVocal(recording: recording, directory: directory, startMs: startMs, endMs: endMs,
                                     session: asset.vocal, progress: progress, run: run,
                                     diagnosticRun: diagnosticRun, diagnosticLineID: diagnosticLineID)
    }

    func align(left44K: [Float], right44K: [Float], groups: [Group],
               initialMs: Int, language: MusicSOFALanguage, directory: URL,
               longLine: MusicLyricAlignmentWindow.Plan? = nil, authoredEndMs: Int? = nil,
               headProbe: Bool = false, diagnosticRun: UUID? = nil, diagnosticLineID: Int? = nil, authoredStartMs: Int? = nil,
               diagnosticPairedLineID:Int?=nil,diagnosticFirstCount:Int?=nil,diagnosticOffset:Int=0,diagnosticScope:String="line",allowLocalRepair:Bool=false,
               separationProgress: (@Sendable (Int, Int) async -> Void)? = nil,
               preSeparatedVocal: [Float]? = nil, runID: UUID? = nil) async throws -> Output {
        let run = runID ?? UUID()
        let started = ContinuousClock.now
        let log = ModelAlignmentDiagnostics.shared
        var stage = ModelAlignmentDiagnostics.Stage.load
        var model = vocalModel.diagnostic
        do {
            guard (2048...(UVRMDXSignal.sampleRate * MusicAlignmentAudioClip.maxWindowMs / 1000)).contains(preSeparatedVocal?.count ?? left44K.count),
                  (preSeparatedVocal != nil || left44K.count == right44K.count), initialMs >= 0, initialMs <= 7_200_000,
                  !groups.isEmpty, groups.count <= 90 else { throw Failure.invalidInput }
            try await waitForForeground()
            let assets = try assets(directory:directory,language:language,requiresVocal:preSeparatedVocal==nil)
            let cfg = assets.config
            var phoneIDs = [0]
            var ranges: [Range<Int>] = []
            stage = .pronunciation
            model = language.diagnostic
            for g in groups {
                guard !g.text.isEmpty, !g.phonemes.isEmpty, g.phonemes.count <= 36 else { throw Failure.invalidInput }
                let start = phoneIDs.count
                for p in g.phonemes {
                    guard let id = cfg.phonemes[p], (1..<cfg.vocabularySize).contains(id) else { throw Failure.invalidInput }
                    phoneIDs.append(id)
                }
                ranges.append(start..<phoneIDs.count)
                phoneIDs.append(0) // skipped if there is no silence between pronunciations
            }
            guard phoneIDs.count <= 600 else { throw Failure.invalidInput }

            model = vocalModel.diagnostic
            stage = .separation
            let vocal44100: [Float]
            if let preSeparatedVocal {
                vocal44100 = preSeparatedVocal
            } else {
                let splitStart = ContinuousClock.now
                await log.record(run: run, model: model, stage: stage, outcome: .started,
                                 mediaStartMs: initialMs, windowEndMs: initialMs + left44K.count * 1000 / 44100,
                                 detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
                guard let session=assets.vocal else{throw Failure.load}
                vocal44100 = try await Self.separate(left: left44K, right: right44K, session: session, model: vocalModel,
                                                          wait: waitForForeground, progress: separationProgress)
                await log.record(run: run, model: model, stage: stage, outcome: .completed, elapsedMs: Self.ms(splitStart),
                                 detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            }

            model = language.diagnostic
            stage = .alignment
            let alignmentStart = ContinuousClock.now
            await log.record(run: run, model: model, stage: stage, outcome: .started, inputCount: phoneIDs.count,
                             detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            func decode(_ fittingAudio: [Float], requireEvidence: Bool, anchoredRetry: Bool = false) async throws -> Output {
                try await waitForForeground()
                let pcm = Self.resample(fittingAudio, to: cfg.sampleRate)
                let frames = pcm.count * cfg.scaleFactor / cfg.hopLength
                guard (2...20_000).contains(frames), pcm.count >= 2048 else { throw Failure.invalidInput }
                let frameSeconds = Double(cfg.hopLength) / Double(cfg.sampleRate * cfg.scaleFactor)
                let timingAnchor = authoredStartMs ?? longLine?.authoredStart
                let bounds = (anchoredRetry ? timingAnchor : nil).map { anchor in
                    let tolerance = language == .ko ? 1_800 : 1_300
                    return SOFAOnsetDecoder.Bounds(firstStartThroughFrame: max(0,
                        Int(Double(anchor + tolerance - initialMs) / (frameSeconds * 1000)) - 1),
                        finalStartThroughFrame: max(0, frames - 2))
                }
                var observed:[SOFAOnsetDecoder.Interval]?;var decoderAccepted:Bool?
                let result:[SOFAOnsetDecoder.Interval]
                var decoderDeferred=false
                let clipEnd=initialMs+Int(Double(fittingAudio.count)/44.1)
                do {
                    result=try Self.onsets(pcm:pcm,phones:phoneIDs,frames:frames,vocab:cfg.vocabularySize,
                        frameSeconds:frameSeconds,session:assets.alignment,requireAcousticSupport:requireEvidence,bounds:bounds,
                        evidenceObserver:{observed=$0;decoderAccepted=$1})
                } catch {
                    if !Task.isCancelled {
                        await logWordEvidence(groups:groups,ranges:ranges,intervals:observed,accepted:decoderAccepted,from:initialMs,through:clipEnd,
                            run:diagnosticRun,lineID:diagnosticLineID,pairedLineID:diagnosticPairedLineID,firstCount:diagnosticFirstCount,offset:diagnosticOffset,scope:diagnosticScope)
                    }
                    if allowLocalRepair,!Task.isCancelled,let observed,
                       MusicLyricAlignmentWindow.eligiblePartialPath(total:observed.count,supported:observed.filter(\.acousticallySupported).count) {
                        result=observed;decoderDeferred=true
                        await log.record(run:run,model:language.diagnostic,stage:.timestampValidation,outcome:.deferred,reason:.weakBoundaryEvidence,
                            detailRun:diagnosticRun,stageDetailLineID:diagnosticLineID)
                    } else {throw error}
                }
                if !decoderDeferred {await logWordEvidence(groups:groups,ranges:ranges,intervals:observed,accepted:decoderAccepted,from:initialMs,through:clipEnd,
                    run:diagnosticRun,lineID:diagnosticLineID,pairedLineID:diagnosticPairedLineID,firstCount:diagnosticFirstCount,offset:diagnosticOffset,scope:diagnosticScope)}
                await log.record(run: run, model: model, stage: stage, outcome: .completed,
                    elapsedMs: Self.ms(alignmentStart), outputCount: result.count,
                    detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)

                stage = .timestampValidation
                let indexes = Dictionary(uniqueKeysWithValues: result.map { ($0.phoneIndex, $0) })
                let endMs = initialMs + Int(Double(fittingAudio.count) / 44.1)
                var words: [MusicAlignmentSidecar.Word] = []
                for i in groups.indices {
                    let indices = ranges[i]
                    guard let first = indexes[indices.lowerBound], let last = indexes[indices.upperBound-1] else {
                        throw Failure.noAlignment
                    }
                    let start = initialMs + Int((first.start * 1000).rounded())
                    let finish = min(endMs, initialMs + Int((last.end * 1000).rounded()))
                    guard start>=initialMs,finish>start else{throw Failure.noAlignment}
                    let group = groups[i]
                    let inner = group.startOffsets.filter { (1..<indices.count).contains($0) }.compactMap { offset in
                        indexes[indices.lowerBound + offset].map { initialMs + Int(($0.start * 1000).rounded()) }
                    }
                    let validInner = Array(Set(inner.filter { $0 > start && $0 < finish })).sorted()
                    let word=MusicAlignmentSidecar.Word(text:group.text,startMs:start,endMs:finish,
                        joinsPriorDisplayWord:group.joinsPriorDisplayWord ? true:nil,interiorStartsMs:validInner.isEmpty ? nil:validInner)
                    guard MusicAlignmentSidecar.Word.appendResolvingOverlap(word,to:&words,
                        leftSupported:i>0 && ranges[i-1].allSatisfy{indexes[$0]?.acousticallySupported==true},
                        rightSupported:indices.allSatisfy{indexes[$0]?.acousticallySupported==true}) else{throw Failure.noAlignment}
                }
                let supportedGroups: Set<Int> = requireEvidence ? Set(groups.indices.filter { i in
                    ranges[i].allSatisfy { indexes[$0]?.acousticallySupported == true }
                }) : []
                let frameMs = max(1, Int(ceil(frameSeconds * 1000)))
                let phoneEvidence: [MusicKoreanTimingSafety.PhoneEvidence] = language == .ko ? ranges.map { range in
                    let phones = range.compactMap { indexes[$0] }
                    return .init(frames: phones.reduce(0) { $0 + $1.modelFrameCount },
                                 supportedPhones: phones.filter(\.acousticallySupported).count,
                                 totalPhones: range.count)
                } : []
                let evidencedGroups: Set<Int> = anchoredRetry ? supportedGroups : []
                var oldWords: [MusicAlignmentSidecar.Word]?
                let timingGateFailed = (authoredStartMs.map { anchor in
                    !MusicKoreanTimingSafety.accepts(words, authoredStart: anchor) &&
                    !MusicKoreanTimingSafety.acceptsEvidence(words, authoredStart: anchor, supported: supportedGroups, modelFrameMs: frameMs)
                } ?? false)
                let oldBoundary = longLine.flatMap { plan in
                    MusicLyricAlignmentWindow.boundaryIssue(words.map { (start: $0.startMs, end: $0.endMs) },
                        authoredStart: plan.authoredStart, clipEnd: endMs, requiresTailClearance: !requireEvidence,
                        minimumWordMs: max(10, Int(ceil(frameSeconds * 2000))), acousticShortWords: evidencedGroups)
                }
                if !allowLocalRepair,language == .ko, let anchor = authoredStartMs,
                   (oldBoundary == nil || oldBoundary == .compressedWord),
                   timingGateFailed || oldBoundary == .compressedWord,
                   let smoothed = try MusicKoreanTimingSafety.smoothConnected(words, authoredStart: anchor,
                       supported: supportedGroups, frameMs: frameMs, vocalPoints: {
                           try MusicKoreanTimingSafety.vocalAttacks(fittingAudio, startingMs: initialMs)
                       }),
                   MusicKoreanTimingSafety.accepts(smoothed, authoredStart: anchor) ||
                   MusicKoreanTimingSafety.acceptsEvidence(smoothed, authoredStart: anchor,
                                                              supported: supportedGroups, modelFrameMs: frameMs) {
                    oldWords = words
                    words = smoothed
                }
                if let longLine, let issue = MusicLyricAlignmentWindow.boundaryIssue(
                    words.map { (start: $0.startMs, end: $0.endMs) },
                    authoredStart: longLine.authoredStart, clipEnd: endMs, requiresTailClearance: !requireEvidence,
                    minimumWordMs: max(10, Int(ceil(frameSeconds * 2000))), acousticShortWords: evidencedGroups
                ) {
                    if language == .ko, let diagnosticRun, let diagnosticLineID {
                        await log.noteKoreanTimingDiagnostic(run: diagnosticRun, lineID: diagnosticLineID,
                            diagnostic: MusicKoreanTimingSafety.diagnostic(words, authoredStart: longLine.authoredStart,
                                supported: evidencedGroups, frameDurationMs: frameSeconds * 1000, frameMs: frameMs,
                                phones: phoneEvidence, boundary: issue, clipEndMs: endMs))
                    }
                    if allowLocalRepair && issue == .compressedWord {
                        await log.record(run:run,model:language.diagnostic,stage:.timestampValidation,outcome:.deferred,
                            reason:.compressedPronunciation,detailRun:diagnosticRun,stageDetailLineID:diagnosticLineID)
                    } else {throw Failure.boundary(issue)}
                }
                if let oldWords, let diagnosticRun, let diagnosticLineID, let anchor = authoredStartMs {
                    await log.noteKoreanTimingDiagnostic(run: diagnosticRun, lineID: diagnosticLineID,
                        diagnostic: MusicKoreanTimingSafety.diagnostic(oldWords, authoredStart: anchor,
                            supported: supportedGroups, frameDurationMs: frameSeconds * 1000, frameMs: frameMs,
                            phones: phoneEvidence, boundary: oldBoundary, clipEndMs: endMs))
                    await log.record(run: run, model: language.diagnostic, stage: .smoothedLyricDisplay,
                        outcome: .completed, inputCount: words.filter { $0.separatedVocalPointsMs != nil }.count,
                        outputCount: words.compactMap(\.separatedVocalPointsMs).flatMap { $0 }.count,
                        detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
                }
                return .init(words: words, run: run, supported: supportedGroups,
                             frameMs: frameMs, clipEndMs:endMs, usedAcousticRetry: requireEvidence,
                             nativeFrameDurationMs: frameSeconds * 1000, koreanPhoneEvidence: phoneEvidence)
            }
            // Exactly one decode per selected clip. The song coordinator may
            // select one wider vocal-only clip when boundary evidence fails.
            let result = try await decode(vocal44100, requireEvidence: true, anchoredRetry: true)
            if language == .ko, let anchor = authoredStartMs,
               !MusicKoreanTimingSafety.accepts(result.words, authoredStart: anchor),
               !MusicKoreanTimingSafety.acceptsEvidence(result.words, authoredStart: anchor,
                    supported: result.supported, modelFrameMs: result.frameMs) {
                if let diagnosticRun, let diagnosticLineID {
                    await log.noteKoreanTimingDiagnostic(run: diagnosticRun, lineID: diagnosticLineID,
                        diagnostic: MusicKoreanTimingSafety.diagnostic(result.words, authoredStart: anchor,
                            supported: result.supported, frameDurationMs: result.nativeFrameDurationMs,
                            frameMs: result.frameMs, phones: result.koreanPhoneEvidence))
                }
                if MusicKoreanTimingSafety.rejection(result.words, authoredStart: anchor) == .lateStart {
                    throw Failure.koreanLate
                }
                if allowLocalRepair {
                    await log.record(run:run,model:language.diagnostic,stage:.timestampValidation,outcome:.deferred,
                        reason:.koreanShortSyllable,detailRun:diagnosticRun,stageDetailLineID:diagnosticLineID)
                } else {throw Failure.koreanShort}
            }
            try Task.checkCancellation()
            await log.record(run: run, model: language.diagnostic, stage: .timestampValidation, outcome: .completed,
                elapsedMs: Self.ms(started), outputCount: result.words.count,
                detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            return result
        } catch {
            let why: ModelAlignmentDiagnostics.Reason
            switch error {
            case Failure.missingAsset, Failure.invalidAsset: why = .integrityMismatch
            case Failure.invalidInput: why = .incompatibleModel
            case Failure.koreanLate: why = .koreanLateOnset
            case Failure.koreanShort: why = .koreanShortSyllable
            case Failure.noAlignment: why = .invalidTimestamps
            case Failure.unreliableLongLine: why = .insufficientConfidence
            case let Failure.boundary(issue): why = issue.diagnosticReason
            case Failure.weakBoundaryEvidence, Failure.exhaustedAcousticRetry: why = .weakBoundaryEvidence
            default: why = .runtime
            }
            let cancelled = Task.isCancelled || error is CancellationError
            await log.record(run: run, model: model, stage: stage, outcome: cancelled ? .cancelled : .failed,
                reason: cancelled ? nil : why, elapsedMs: Self.ms(started),
                detailRun: diagnosticRun, stageDetailLineID: diagnosticLineID)
            throw error
        }
    }

    static func separate(left: [Float], right: [Float], session: OpaquePointer, model: MusicVocalModel,
                                 wait: @Sendable () async throws -> Void,
                                 progress: (@Sendable (Int, Int) async -> Void)?,
                                 sourceOffset: Int = 0, outputCount: Int? = nil) async throws -> [Float] {
        try await separateStereo(left: left, right: right, session: session, model: model, wait: wait, progress: progress,
                                 sourceOffset: sourceOffset, outputCount: outputCount).mono
    }

    private static func separateStereo(left: [Float], right: [Float], session: OpaquePointer, model: MusicVocalModel,
                                       wait: @Sendable () async throws -> Void,
                                       progress: (@Sendable (Int, Int) async -> Void)?,
                                       sourceOffset: Int, outputCount: Int?) async throws -> UVRMDXSignal.Stereo {
        try Task.checkCancellation()
        return try await UVRMDXSignal.runStereo(left:left, right:right, profile: model.profile, wait: wait, progress: progress,
                                          sourceOffset: sourceOffset, outputCount: outputCount) { input in
            var tensor = input
            var output = [Float](repeating:0,count:input.count)
            let code = tensor.withUnsafeMutableBufferPointer { t in
                output.withUnsafeMutableBufferPointer { o -> Int32 in
                    switch model {
                    case .kimVocal2: return haptic_engine_ort_kim_vocal2_error(session,t.baseAddress,t.count,o.baseAddress)
                    case .original9482: return haptic_engine_ort_uvr(session,t.baseAddress,t.count,o.baseAddress) == 1 ? 0 : -1
                    }
                }
            }
            guard code == 0 else { throw VocalRuntimeFailure(code: Int(code)) }
            return output
        }
    }

    private static func onsets(pcm: [Float], phones: [Int], frames: Int, vocab: Int,
                               frameSeconds: Double, session: OpaquePointer, requireAcousticSupport: Bool, bounds: SOFAOnsetDecoder.Bounds?,evidenceObserver:(([SOFAOnsetDecoder.Interval],Bool)->Void)?=nil) throws -> [SOFAOnsetDecoder.Interval] {
        let values = try sofaScores(pcm: pcm, phones: phones, frames: frames, vocab: vocab, session: session)
        guard let timed = SOFAOnsetDecoder.decode(phones:phones, vocab:vocab,
            probability:values.score, edges:values.edge, edgeDiff:values.diff, frameSeconds:frameSeconds,
            requireAcousticSupport: requireAcousticSupport, bounds: bounds,evidenceObserver:evidenceObserver) else {
            try Task.checkCancellation()
            throw requireAcousticSupport ? Failure.weakBoundaryEvidence : Failure.noAlignment
        }
        return timed
    }

    private static func sofaScores(pcm: [Float], phones: [Int], frames: Int, vocab: Int,
                                   session: OpaquePointer) throws -> (score: [Float], edge: [Float], diff: [Float]) {
        try Task.checkCancellation()
        var w = pcm, p = phones.map(Int64.init)
        var diff = [Float](repeating:0,count:frames), edge = diff
        var score = [Float](repeating:0,count:frames*vocab)
        let ok = w.withUnsafeMutableBufferPointer { waveform in
            p.withUnsafeMutableBufferPointer { ids in
                diff.withUnsafeMutableBufferPointer { d in
                    edge.withUnsafeMutableBufferPointer { e in
                        score.withUnsafeMutableBufferPointer { s in
                            haptic_engine_ort_sofa(session,waveform.baseAddress,waveform.count,Int64(frames),
                                         ids.baseAddress,ids.count,vocab,d.baseAddress,e.baseAddress,s.baseAddress)
                        }
                    }
                }
            }
        }
        guard ok == 1 else { throw Failure.inference }
        return (score, edge, diff)
    }

    private static func resample(_ source: [Float], to rate:Int) -> [Float] {
        guard rate != 44_100, source.count > 1 else { return source }
        let factor = 44_100.0 / Double(rate)
        let n = Int(Double(source.count) / factor)
        return (0..<n).map { i in
            let x = Double(i) * factor, lo = min(source.count-2,Int(x)), f = Float(x - Double(lo))
            return source[lo] * (1-f) + source[lo+1]*f
        }
    }

    private static func ms(_ start: ContinuousClock.Instant) -> Int {
        let p = start.duration(to: .now).components
        return Int(Double(p.seconds)*1000 + Double(p.attoseconds)/1e15)
    }
}

