import Accelerate
import Foundation

/// Input is decoded 44.1 kHz stereo PCM. Runs explicitly off the playback
/// thread. FFT contracts are model-specific; the tensor dimensions alone
/// do not encode the full FFT size, hop or gain.
struct UVRMDXSignal {
    enum Problem: Error { case invalidPCM, transform, invalidTensor }
    static let sampleRate = 44_100
    struct Profile: Sendable {
        let fft: Int
        let hop: Int
        let bins: Int
        let frames: Int
        let compensate: Float

        static let original9482 = Self(fft: 6144, hop: 1024, bins: 2048, frames: 256, compensate: 1.035)
        static let kimVocal2 = Self(fft: 7680, hop: 1024, bins: 3072, frames: 256, compensate: 1.009)
    }

    struct Stereo: Sendable {
        let left: [Float]
        let right: [Float]

        var mono: [Float] { zip(left, right).map { ($0 + $1) * 0.5 } }
    }

    static func run(left: [Float], right: [Float], profile: Profile,
                    wait: @Sendable () async throws -> Void,
                    progress: (@Sendable (Int, Int) async -> Void)? = nil,
                    sourceOffset: Int = 0, outputCount: Int? = nil,
                    predict: ([Float]) throws -> [Float]) async throws -> [Float] {
        try await runStereo(left: left, right: right, profile: profile, wait: wait, progress: progress,
                            sourceOffset: sourceOffset, outputCount: outputCount, predict: predict).mono
    }

    /// No implicit playback or writes. The caller supplies one exact ONNX
    /// invocation per window, and controls cancellation between windows.
    static func runStereo(left: [Float], right: [Float], profile: Profile,
                    wait: @Sendable () async throws -> Void,
                    progress: (@Sendable (Int, Int) async -> Void)? = nil,
                    sourceOffset: Int = 0, outputCount: Int? = nil,
                    predict: ([Float]) throws -> [Float]) async throws -> Stereo {
        guard !left.isEmpty, left.count == right.count, left.count <= sampleRate * 30,
              left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite) else { throw Problem.invalidPCM }
        let (fft, hop, bins, frames) = (profile.fft, profile.hop, profile.bins, profile.frames)
        let block = hop * (frames - 1)
        let trim = fft / 2
        let modelValues = 4 * bins * frames
        guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fft), .FORWARD),
              let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fft), .INVERSE) else { throw Problem.transform }
        defer {
            vDSP_DFT_DestroySetup(forward)
            vDSP_DFT_DestroySetup(inverse)
        }
        let window = (0..<fft).map { (i: Int) -> Float in
            0.5 - 0.5 * cos(2 * .pi * Float(i) / Float(fft))
        }
        let weights = overlapWeights(window: window, fft: fft, hop: hop, frames: frames, trim: trim, block: block)
        let chunk = block - 2 * trim
        guard (0..<left.count).contains(sourceOffset) else { throw Problem.invalidPCM }
        let count = min(left.count - sourceOffset, outputCount ?? (left.count - sourceOffset))
        guard count > 0 else { throw Problem.invalidPCM }
        var output = Array(repeating: [Float](repeating: 0, count: count), count: 2)
        let channels = [left, right]
        let chunkCount = (count + chunk - 1) / chunk
        for start in stride(from: 0, to: count, by: chunk) {
            try await wait()
            var packed = [Float](repeating: 0, count: modelValues)
            var real = [Float](repeating: 0, count: fft)
            var imag = real
            var realResult = real
            var imagResult = real
            for channel in 0..<2 {
                let stream = channels[channel]
                for frame in 0..<frames {
                    if frame.isMultiple(of: 32) { try await wait() }
                    let frameBase = frame * hop - trim
                    for i in 0..<fft {
                        let local = frameBase + i
                        let reflected = local < 0 ? -local : (local >= block ? 2 * (block - 1) - local : local)
                        let absolute = sourceOffset + start + reflected - trim
                        real[i] = absolute >= 0 && absolute < stream.count ? stream[absolute] * window[i] : 0
                    }
                    vDSP_DFT_Execute(forward, real, imag, &realResult, &imagResult)
                    for bin in 0..<bins {
                        packed[(2 * channel * bins + bin) * frames + frame] = realResult[bin]
                        packed[((2 * channel + 1) * bins + bin) * frames + frame] = imagResult[bin]
                    }
                }
            }
            try await wait()
            let stem = try predict(packed)
            try await wait()
            guard stem.count == modelValues, stem.allSatisfy(\.isFinite) else { throw Problem.invalidTensor }
            let take = min(chunk, count - start)
            for channel in 0..<2 {
                var sum = [Float](repeating: 0, count: block)
                for frame in 0..<frames {
                    if frame.isMultiple(of: 32) { try await wait() }
                    // Fill the retained bins and their mirrored conjugates.
                    for k in 0..<fft { real[k] = 0; imag[k] = 0 }
                    real[0] = stem[(2 * channel * bins) * frames + frame]
                    for bin in 1..<bins {
                        let re = stem[(2 * channel * bins + bin) * frames + frame]
                        let im = stem[((2 * channel + 1) * bins + bin) * frames + frame]
                        real[bin] = re; real[fft - bin] = re
                        imag[bin] = im; imag[fft - bin] = -im
                    }
                    vDSP_DFT_Execute(inverse, real, imag, &realResult, &imagResult)
                    let frameBase = frame * hop - trim
                    let lower = max(0, -frameBase)
                    let upper = min(fft, block - frameBase)
                    if lower < upper {
                        for i in lower..<upper { sum[frameBase + i] += realResult[i] * window[i] }
                    }
                }
                for i in 0..<take {
                    let k = trim + i
                    let denominator = Float(fft) * weights[k]
                    if denominator > 1e-6 {
                        output[channel][start + i] = sum[k] / denominator * profile.compensate
                    }
                }
            }
            try await wait()
            await progress?(start / chunk + 1, chunkCount)
        }
        return Stereo(left: output[0], right: output[1])
    }

    private static func overlapWeights(window: [Float], fft: Int, hop: Int, frames: Int,
                                       trim: Int, block: Int) -> [Float] {
        var weight = [Float](repeating: 0, count: block)
        for t in 0..<frames {
            let base = t * hop - trim
            for i in max(0, -base)..<min(fft, block - base) {
                weight[base + i] += window[i] * window[i]
            }
        }
        return weight
    }
}

