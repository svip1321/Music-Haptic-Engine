import Foundation

@main struct Checks {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let logURL = folder.appendingPathComponent("diagnostics/events.json")
        let log = ModelAlignmentDiagnostics(url: logURL)
        let store = MusicAlignmentSidecarStore(root: folder.appendingPathComponent("aligned"))
        let job = UUID(), tileRun = UUID()
        typealias L = ModelAlignmentDiagnostics
        let key = MusicAlignmentSidecar.Source(recordingSHA256: String(repeating:"a",count:64), authoredLyricsSHA256: String(repeating:"b",count:64))
        let plans = (0..<54).map { L.LinePlan(lineID: $0, authoredStartMs: $0 == 53 ? 193980 : 1000 + $0 * 3000) }
        let authors = plans.map { MusicAlignmentSidecar.AuthorLine(id:$0.lineID,text:"词",earliestMs:$0.authoredStartMs,latestMs:$0.authoredStartMs+1000) }
        let rows = plans.prefix(53).map { MusicAlignmentSidecar.Row(lineID:$0.lineID, words:[.init(text:"词",startMs:$0.authoredStartMs,endMs:$0.authoredStartMs+600)]) }
        await log.beginSongDetails(run:job,model:.sofaMandarin,plans:plans)
        let partial = MusicAlignmentSidecar(schemaVersion:1, source:key, language:"zh", rows:rows, totalLines:54, separatorID:MusicAlignmentSidecar.activeSeparatorID)
        try await store.saveCheckpoint(partial, authors:authors, durationMs:215000)
        let recovered = await store.checkpointResult(expected:key, language:"zh", separatorID:MusicAlignmentSidecar.activeSeparatorID, authors:authors, durationMs:215000)
        precondition(recovered?.rows.count == 53)
        await log.checkpointDetails(run:job,lineIDs:rows.map(\.lineID),resumed:true)
        await log.record(run:tileRun,model:.kimVocal2,stage:.vocalAudioRead,outcome:.failed,reason:.unreadableAudio,
            elapsedMs:2200,mediaStartMs:193919,windowEndMs:213557,detailRun:job,stageDetailLineID:53,
            failureDetail:.init(NSError(domain:"NSOSStatusErrorDomain",code:-50,userInfo:[NSLocalizedDescriptionKey:"/private/path?token=secret"]),tileIndex:42))
        await log.record(run:job,model:.sofaMandarin,stage:.lineAttempt,outcome:.failed,reason:.unreadableAudio,
            timingSource:.authoredFallback,lyricLineID:53,mediaStartMs:193919,windowEndMs:213557)
        await log.noteOriginalFallback(run:job,lineID:53,text:"词",reason:.unreadableAudio)
        let result = MusicAlignmentSidecar(schemaVersion:1, source:key, language:"zh",rows:rows,totalLines:54,authoredFallbackLineIDs:[53],separatorID:MusicAlignmentSidecar.activeSeparatorID)
        try await store.save(result,authors:authors,durationMs:215000)
        let readBack = await store.load(expected:key,authors:authors,durationMs:215000)
        precondition(readBack?.rows == recovered?.rows && readBack?.originalFallback == [53])
        await log.publishedDetails(run:job,lineIDs:Array(readBack!.rows.keys),fallbackIDs:Array(readBack!.originalFallback))
        await log.record(run:job,model:.sofaMandarin,stage:.songAlignment,outcome:.completed,inputCount:54,outputCount:53)
        let report = try await log.export(appVersion:"test",build:"246")
        precondition(!String(decoding:report,as:UTF8.self).contains("token=secret"))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let parsed = try decoder.decode(L.Export.self,from:report)
        precondition(parsed.latestSong?.publishedLineIDs.count == 53)
        precondition(parsed.latestSong?.publishedFallbackLineIDs == [53] && parsed.unpublishedLineIDs == [])
        let row = parsed.latestSong!.rows[53]
        precondition(row.disposition == "originalFallback" && row.timingSource == .authoredFallback)
        precondition(row.attempts.first?.failureDetail?.code == -50 && row.attempts.first?.failureDetail?.tileIndex == 42)
        precondition(row.attempts.first?.fromMs == 193919 && row.attempts.first?.throughMs == 213557 && row.attempts.first?.elapsedMs == 2200)
        precondition(parsed.entries.first?.lyricLineID == 53 && parsed.entries.first?.windowEndMs == 213557)
        let cancelled = UUID()
        await log.beginSongDetails(run:cancelled,model:.sofaMandarin,plans:[plans[53]])
        await log.record(run:cancelled,model:.sofaMandarin,stage:.taskLifecycle,outcome:.deferred,reason:.continuedTaskExpiration)
        await log.record(run:cancelled,model:.sofaMandarin,stage:.lineAttempt,outcome:.cancelled,lyricLineID:53)
        await log.record(run:cancelled,model:.sofaMandarin,stage:.songAlignment,outcome:.cancelled)
        let interrupted = try await decoder.decode(L.Export.self,from:log.export(appVersion:"test",build:"246"))
        precondition(interrupted.latestSong?.result == .cancelled && interrupted.latestSong?.rows.first?.timingSource == nil)
        precondition(interrupted.latestSong?.rows.first?.disposition == "interrupted" && interrupted.unpublishedLineIDs == [53])
        let retained = await store.load(expected:key,authors:authors,durationMs:215000)
        precondition(retained?.rows.count == 53 && retained?.originalFallback == [53])
        let legacy = """
        {"time":"2026-12-17T13:20:00Z","run":"11111111-1111-1111-1111-111111111111","model":"kimVocal2","stage":"sharedVocalBlocks","outcome":"failed","reason":"runtime"}
        """
        let old = try decoder.decode(L.Entry.self,from:Data(legacy.utf8))
        precondition(old.failureDetail == nil && old.windowEndMs == nil)
        precondition(old.stemDetail == nil)
        let stem = UUID()
        await log.record(run: stem, model: .kimVocal2, stage: .vocalAudioRead, outcome: .started,
            stemDetail: .init(phase: "decodeAudio", songTitle: "Test recording", recordingKey: String(repeating:"c",count:64),
                attributes: ["format":"flac"], metrics: ["tileIndex":7,"tileCount":54]))
        await log.record(run: stem, model: .kimVocal2, stage: .vocalInference, outcome: .failed, reason: .runtime,
            failureDetail: .init(NSError(domain:"ONNXRuntime",code:17,userInfo:[NSLocalizedDescriptionKey:"/private/token=secret"]),tileIndex:7),
            stemDetail: .init(phase: "kimInference", songTitle: "Test recording", recordingKey: String(repeating:"c",count:64),
                attributes: [:], metrics: ["tileIndex":7,"expectedSamples":251370,"availableSamples":251370]))
        let reopened = ModelAlignmentDiagnostics(url:logURL)
        let stemReport = try await reopened.export(appVersion:"1.0.22",build:"22")
        let found = try decoder.decode(L.Export.self,from:stemReport).entries.filter{$0.run==stem}
        precondition(found.count==2 && found.last?.stemDetail?.phase=="kimInference")
        precondition(found.last?.stemDetail?.metrics["expectedSamples"]==251370 && found.first?.stemDetail?.attributes["format"]=="flac")
        precondition(found.last?.failureDetail?.code==17 && found.last?.failureDetail?.tileIndex==7)
        precondition(!String(decoding:stemReport,as:UTF8.self).contains("token=secret"))
        print("PASS: stem events persisted and exported, segment metrics, native code, redacted path, legacy compatibility")

        let legacySong = """
        {"run":"11111111-1111-1111-1111-111111111111","model":"sofaMandarin","startedAt":"2026-12-17T13:20:00Z","result":"failed","persistedCheckpointLineIDs":[0],"publishedLineIDs":[],"rows":[]}
        """
        let oldSong = try decoder.decode(L.SongDetail.self,from:Data(legacySong.utf8))
        precondition(oldSong.publishedFallbackLineIDs == nil)
        print("PASS: 53 checkpoint rows survive single Kim-line failure, validated sidecar/readback, authored fallback, redacted diagnostic, interruption remains separate, legacy log decoding")
    }
}

