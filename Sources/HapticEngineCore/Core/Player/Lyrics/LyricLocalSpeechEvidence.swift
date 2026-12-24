#if os(iOS)
import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// Conservative on-device LRC experiment. It uses Apple on-device assets
/// and the exact locally readable playback recording. Audio is not uploaded.
@available(iOS 26.0, *)
enum LyricLocalSpeechEvidence {
    private actor Assets {
        static let shared = Assets()
        private var pending: Task<Bool, Never>?
        private var attempted: Set<String> = []

        func ensure(_ transcriber: SpeechTranscriber, locale: Locale, allowDownload: Bool) async -> Bool {
            let status = await AssetInventory.status(forModules: [transcriber])
            if status == .installed { return true }
            guard status == .supported, allowDownload, !Task.isCancelled else { return false }
            if let pending {
                _ = await pending.value
                return await AssetInventory.status(forModules: [transcriber]) == .installed
            }
            guard attempted.insert(locale.identifier).inserted else { return false }
            let task = Task.detached(priority: .background) {
                do {
                    let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
                    try await request?.downloadAndInstall()
                    return await AssetInventory.status(forModules: [transcriber]) == .installed
                } catch { return false }
            }
            pending = task
            let result = await task.value
            pending = nil
            return result
        }
    }

    static func read(_ url: URL, lyrics: String, allowAssetDownload: Bool = false) async -> [LyricLineEvidenceAlignment.Span] {
        guard url.isFileURL, SpeechTranscriber.isAvailable, !Task.isCancelled,
              let language = NLLanguageRecognizer.dominantLanguage(for: lyrics),
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.rawValue))
        else { return [] }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
            reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        guard await Assets.shared.ensure(transcriber, locale: locale, allowDownload: allowAssetDownload),
              !Task.isCancelled, let file = try? AVAudioFile(forReading: url), file.length > 0,
              file.processingFormat.sampleRate > 0,
              Double(file.length) / file.processingFormat.sampleRate <= 600 else { return [] }

        let analyzer = SpeechAnalyzer(modules: [transcriber],
            options: .init(priority: .utility, modelRetention: .whileInUse))
        let collector = Task { () -> [LyricLineEvidenceAlignment.Span] in
            var output: [LyricLineEvidenceAlignment.Span] = []
            do {
                for try await result in transcriber.results where result.isFinal && !Task.isCancelled {
                    for run in result.text.runs {
                        guard let range = run.audioTimeRange, let confidence = run.transcriptionConfidence else { continue }
                        let text = String(result.text[run.range].characters)
                        output.append(.init(text: text, start: range.start.seconds,
                                            end: CMTimeRangeGetEnd(range).seconds, confidence: confidence))
                        if output.count > 24_000 { return [] }
                    }
                }
                return Task.isCancelled ? [] : output
            } catch { return [] }
        }

        let results = await withTaskCancellationHandler {
            do {
                if let lastSample = try await analyzer.analyzeSequence(from: file), !Task.isCancelled {
                    try await analyzer.finalizeAndFinish(through: lastSample)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return await collector.value
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                _ = await collector.value
                return []
            }
        } onCancel: {
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        return Task.isCancelled ? [] : results
    }
}
#endif
