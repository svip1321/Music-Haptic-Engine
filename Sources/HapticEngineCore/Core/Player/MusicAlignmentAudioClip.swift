import AVFoundation
import Foundation
import CryptoKit

/// Reads only the selected span of a local, already available recording.
struct MusicAlignmentAudioClip: Sendable {
    enum Failure: Error { case unsupportedAudio, invalidWindow, emptyAudio, audioChanged }
    static let sampleRate = 44_100
    static let maxWindowMs = MusicLyricAlignmentWindow.maximumWindowMs
    let left: [Float]
    let right: [Float]
    let startMs: Int

    static func read(_ url: URL, startMs: Int, endMs: Int, minimumSamples: Int = 2048) throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, (0...7_200_000).contains(startMs), endMs > startMs,
              endMs <= startMs + maxWindowMs else { throw Failure.invalidWindow }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let sourceRate = format.sampleRate
        let multichannel = format.channelCount > 2
        let plan = multichannel ? MusicStereoLayout.resolve(format:format,isFLAC:file.fileFormat.streamDescription.pointee.mFormatID==kAudioFormatFLAC) : nil
        guard (8_000...192_000).contains(sourceRate), format.channelCount > 0,
              !multichannel || plan != nil, file.length > 0 else { throw Failure.unsupportedAudio }
        let startFrame = AVAudioFramePosition((Double(startMs) * sourceRate / 1000).rounded())
        let endFrame = min(file.length, AVAudioFramePosition((Double(endMs) * sourceRate / 1000).rounded()))
        guard endFrame > startFrame else { throw Failure.emptyAudio }
        let count = AVAudioFrameCount(endFrame - startFrame)
        let modelFormat = multichannel ? AVAudioFormat(standardFormatWithSampleRate:sourceRate,channels:2) : format
        guard let modelFormat,
              let input = AVAudioPCMBuffer(pcmFormat: modelFormat, frameCapacity: count),
              let segment = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: min(count, 32768)),
              let channels = input.floatChannelData, let source = segment.floatChannelData else {
            throw Failure.unsupportedAudio
        }
        file.framePosition = startFrame
        var decoded: AVAudioFrameCount = 0
        while decoded < count {
            try Task.checkCancellation()
            segment.frameLength = 0
            try file.read(into: segment, frameCount: min(segment.frameCapacity, count - decoded))
            guard segment.frameLength > 0 else { break }
            if let plan {
                guard plan.mix(segment,into:input,offset:Int(decoded)) else { throw Failure.unsupportedAudio }
            } else {
                for index in 0..<Int(format.channelCount) {
                    channels[index].advanced(by: Int(decoded)).update(from: source[index], count: Int(segment.frameLength))
                }
            }
            decoded += segment.frameLength
        }
        let frames = Int(decoded)
        let count44K = min(Int(Double(frames) * Double(sampleRate) / sourceRate), (endMs - startMs) * sampleRate / 1000)
        guard count44K >= minimumSamples else { throw Failure.emptyAudio }
        let ratio = sourceRate / Double(sampleRate)
        let table = sourceRate == Double(sampleRate) ? [] : resamplerTable(ratio: ratio)
        func channel(_ index: Int) throws -> [Float] {
            let ptr = channels[index]
            guard UnsafeBufferPointer(start: ptr, count: frames).allSatisfy(\.isFinite) else {
                throw Failure.unsupportedAudio
            }
            if table.isEmpty { return Array(UnsafeBufferPointer(start: ptr, count: count44K)) }
            var output = [Float](repeating: 0, count: count44K)
            for sample in output.indices {
                if sample.isMultiple(of: 4096) { try Task.checkCancellation() }
                let at = Double(sample) * ratio
                let base = Int(at)
                let phase = min(255, Int((at - Double(base)) * 256))
                let offset = phase * 64
                var value: Float = 0
                for tap in 0..<64 {
                    let at = min(frames - 1, max(0, base + tap - 31))
                    value += ptr[at] * table[offset + tap]
                }
                output[sample] = value
            }
            return output
        }
        let left = try channel(0)
        let right = modelFormat.channelCount == 2 ? try channel(1) : left
        return Self(left: left, right: right, startMs: startMs)
    }

    /// Symmetric low-pass interpolation, centered on the source clock.
    private static func resamplerTable(ratio: Double) -> [Float] {
        let cutoff = 0.94 * min(1, 1 / ratio)
        var table = [Float]()
        table.reserveCapacity(256 * 64)
        for phase in 0..<256 {
            let f = Double(phase) / 256
            let weights = (0..<64).map { tap -> Double in
                let d = Double(tap - 31) - f
                let x = .pi * cutoff * d
                let sinc = abs(x) < 1e-12 ? 1 : sin(x) / x
                let window = 0.5 + 0.5 * cos(.pi * d / 32)
                return sinc * window
            }
            let normal = weights.reduce(0, +)
            table.append(contentsOf: weights.map { Float($0 / normal) })
        }
        return table
    }

    /// Match the recording itself, not its name, provider ID or duration.
    static func fingerprint(_ url: URL) throws -> String {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]
        let before = try url.resourceValues(forKeys: keys)
        guard before.isRegularFile == true, let size = before.fileSize, size > 0 else { throw Failure.emptyAudio }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var sha = SHA256()
        var readBytes = 0
        while let chunk = try file.read(upToCount: 512 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            readBytes += chunk.count
            guard readBytes <= size else { throw Failure.audioChanged }
            sha.update(data: chunk)
        }
        var refreshedURL = url
        refreshedURL.removeAllCachedResourceValues()
        let after = try refreshedURL.resourceValues(forKeys: keys)
        guard readBytes == size, after.fileSize == size,
              after.contentModificationDate == before.contentModificationDate,
              (after.fileResourceIdentifier as? NSObject) == (before.fileResourceIdentifier as? NSObject)
        else { throw Failure.audioChanged }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
