import Foundation

/// A song-global PCM grid, shared by all lyric languages in one job.
enum MusicVocalBlockPlan {
    static let sampleRate = 44_100
    static let strideMs = 5_700
    static let contextMs = 100
    static let stride = sampleRate * strideMs / 1000
    // Kim: hop*(frames-1)-FFT. The extra 2,070 samples crossfade into the next tile.
    static let outputSamples = 1024 * (256 - 1) - 7680
    static let overlap = outputSamples - stride
    static let cacheCapacity = 8

    static func sample(_ milliseconds: Int) -> Int { milliseconds * sampleRate / 1000 }
    static func range(startMs: Int, endMs: Int) -> Range<Int> {
        sample(startMs)..<sample(endMs)
    }

    static func tiles(for samples: Range<Int>) -> Range<Int> {
        guard !samples.isEmpty else { return 0..<0 }
        let first = samples.lowerBound / stride
        let last = (samples.upperBound - 1) / stride
        let firstLocal = samples.lowerBound - first * stride
        let lead = first > 0 && firstLocal < overlap ? first - 1 : first
        return lead..<(last + 1)
    }

    static func readWindow(for index: Int) -> (from: Int, through: Int, leading: Int) {
        let start = index * strideMs
        let from = max(0, start - contextMs)
        // Enough PCM to support the complete transform and right context.
        return (from, start + strideMs + 160, sample(start - from))
    }

    /// Slice exactly the original SOFA window. Blend only the overlapping
    /// output samples, never stretch, insert or shift time at tile joins.
    static func assemble(_ requested: Range<Int>, tiles: [Int: [Float]]) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(requested.count)
        guard !requested.isEmpty else { return output }
        var at = requested.lowerBound
        while at < requested.upperBound {
            let index = at / stride
            let offset = at - index * stride
            guard let current = tiles[index], offset < current.count else { break }
            let take = min(requested.upperBound - at, stride - offset, current.count - offset)
            guard take > 0 else { break }
            let previous = offset < overlap && index > 0 ? tiles[index - 1] : nil
            for i in offset..<(offset + take) {
                let value = current[i]
                if let previous, i < overlap, previous.indices.contains(stride + i) {
                    let fraction = Float(i) / Float(overlap)
                    let blend = fraction * fraction * (3 - 2 * fraction)
                    output.append(previous[stride + i] * (1 - blend) + value * blend)
                } else {
                    output.append(value)
                }
            }
            at += take
            if take < stride - offset { break } // hit requested end or raw EOF
        }
        return output
    }
}
