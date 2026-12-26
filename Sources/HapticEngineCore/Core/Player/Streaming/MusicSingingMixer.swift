#if os(iOS) || MHE_STREAMING_TESTS
import Foundation

/// Singing readiness depends on a verified pair for this recording, not an
/// unrelated lyric-model job. A temporary unready deck is retryable.
enum MusicSingingReadinessPolicy {
    enum LookupGate: Equatable { case trial, recordingUnavailable, waitingForDeck, unsupportedDeck, eligible }

    static func controlReady(hasTrack: Bool, pairAttached: Bool) -> Bool {
        hasTrack && pairAttached
    }

    static func lookupGate(isTrial: Bool, recordingReady: Bool,
                           deckReady: Bool, deckSupports: Bool) -> LookupGate {
        if isTrial { return .trial }
        if !recordingReady { return .recordingUnavailable }
        if !deckReady { return .waitingForDeck }
        return deckSupports ? .eligible : .unsupportedDeck
    }
}

/// Maps the two exact-timeline PCM files on the control side. The audio
/// callback only indexes immutable samples and never opens or decodes files.
final class MusicSingingPCM: @unchecked Sendable {
    static let rate: Double = 44_100
    private struct TrackPCM {
        let data: Data
        let pcmOffset: Int

        init?(_ url: URL, frames: Int) {
            guard let data = try? Data(contentsOf: url, options: [.alwaysMapped]), data.count >= 68 else { return nil }
            let offset = data.withUnsafeBytes { raw -> Int? in
                func u32(_ i: Int) -> UInt32 { UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
                func u64(_ i: Int) -> UInt64 { UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
                guard u32(0) == 0x63616666 else { return nil } // caff
                var cursor = 8
                var hasDescription = false
                while cursor <= raw.count - 12 {
                    let kind = u32(cursor)
                    let size = u64(cursor + 4)
                    let body = cursor + 12
                    guard size <= UInt64(raw.count - body) else { return nil } // only finalized CAF
                    if kind == 0x64657363 { // desc: float32 little-endian stereo interleaved
                        guard size == 32, !hasDescription,
                              Double(bitPattern: u64(body)) == MusicSingingPCM.rate,
                              u32(body + 8) == 0x6c70636d, u32(body + 12) == 3,
                              u32(body + 16) == 8, u32(body + 20) == 1,
                              u32(body + 24) == 2, u32(body + 28) == 32 else { return nil }
                        hasDescription = true
                    } else if kind == 0x64617461 { // data begins after 4-byte edit count
                        guard hasDescription, size == UInt64(frames * 8 + 4),
                              (body + 4).isMultiple(of: 4) else { return nil }
                        return body + 4
                    }
                    cursor = body + Int(size)
                }
                return nil
            }
            guard let offset else { return nil }
            self.data = data
            pcmOffset = offset
        }
    }

    private let vocal: TrackPCM
    private let accompaniment: TrackPCM
    let frames: Int

    init?(vocal: URL, accompaniment: URL, frames: Int64) {
        guard (1...Int64(Self.rate * 60 * 60 * 2)).contains(frames),
              let v = TrackPCM(vocal, frames: Int(frames)),
              let a = TrackPCM(accompaniment, frames: Int(frames)) else { return nil }
        self.vocal = v
        self.accompaniment = a
        self.frames = Int(frames)
    }

    var duration: Double { Double(frames) / Self.rate }

    /// The haptic analyzer reads the already validated, immutable vocal
    /// mapping on its utility worker. It must neither read the backing track
    /// nor pass samples into the playback render callback.
    func withVocalSamples(_ apply: (UnsafePointer<Float>) -> Void) {
        vocal.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            apply(base.advanced(by: vocal.pcmOffset).assumingMemoryBound(to: Float.self))
        }
    }

    func withSamples(_ apply: (UnsafePointer<Float>, UnsafePointer<Float>) -> Void) {
        vocal.data.withUnsafeBytes { v in
            accompaniment.data.withUnsafeBytes { a in
                guard let vb = v.baseAddress, let ab = a.baseAddress else { return }
                apply(vb.advanced(by: vocal.pcmOffset).assumingMemoryBound(to: Float.self),
                      ab.advanced(by: accompaniment.pcmOffset).assumingMemoryBound(to: Float.self))
            }
        }
    }
}

/// Each deck owns a single sample clock; no second player or seek can drift.
final class MusicSingingMixer: @unchecked Sendable {
    private let lock = NSLock()
    private var pcm: MusicSingingPCM?
    private var desired: Float = 1
    private var multichannelRoute: MusicStereoLayout.FrontRoute?
    // Accessed only by the deck's render callback while holding the lock.
    private var gain: Float = 1

    /// Configured once on the control side, never allocates on the render thread.
    func setMultichannelRoute(_ route: MusicStereoLayout.FrontRoute?) {
        lock.lock()
        defer { lock.unlock() }
        multichannelRoute = route
    }

    func setPCM(_ next: MusicSingingPCM?, level: Double = 1) {
        lock.lock()
        defer { lock.unlock() }
        if pcm !== next { gain = 1 }
        pcm = next
        desired = Self.validatedLevel(level)
    }

    func setLevel(_ value: Double) {
        lock.lock()
        desired = Self.validatedLevel(value)
        lock.unlock()
    }

    private static func validatedLevel(_ value: Double) -> Float {
        guard value.isFinite else { return 1 }
        let level = Float(min(1, max(0, value)))
        return level * level  // More precise control toward quiet vocals.
    }

    func render(_ samples: UnsafeMutablePointer<Float>, count: Int, channels: Int,
                startTime: Double, sampleRate: Double) {
        guard (1...16).contains(channels), count > 0, startTime.isFinite, startTime >= 0,
              (8_000...384_000).contains(sampleRate), lock.try() else { return }
        defer { lock.unlock() }
        let route = multichannelRoute
        if channels > 2 {
            guard let route, route.channels == channels, route.left >= 0, route.right >= 0,
                  route.left < channels, route.right < channels, route.left != route.right else { return }
        }
        guard let pcm, (gain < 1 || desired < 1), startTime < pcm.duration else { return }
        let step = Float(1 / (sampleRate * 0.030))
        let sourceStep = MusicSingingPCM.rate / sampleRate
        let first = startTime * MusicSingingPCM.rate
        pcm.withSamples { vocal, backing in
            for frame in 0..<count {
                let source = first + Double(frame) * sourceStep
                if source >= Double(pcm.frames) { break }
                gain += max(-step, min(step, desired - gain))
                if gain >= 1 { continue } // preserve the exact original PCM at full vocals
                let left = Int(source)
                let right = min(left + 1, pcm.frames - 1)
                let fraction = Float(source - Double(left))
                let transition = min(1, (1 - gain) * 40)
                @inline(__always) func interpolated(_ track: UnsafePointer<Float>, _ offset: Int) -> Float {
                    let a = track[left * 2 + offset]
                    return a + (track[right * 2 + offset] - a) * fraction
                }
                @inline(__always) func stem(_ track: UnsafePointer<Float>, _ c: Int) -> Float {
                    if channels == 1 { return (interpolated(track, 0) + interpolated(track, 1)) * 0.5 }
                    return interpolated(track, c)
                }
                for c in 0..<channels {
                    let mix: Float
                    if channels > 2 {
                        // Ordinary playback is untouched at gain 1. As singing
                        // engages, crossfade to two stereo stems on the actual
                        // front L/R speakers; prevent vocals leaking from other
                        // original channels. The deck's sample clock never changes.
                        if c == route?.left {
                            mix = stem(backing,0) + gain * stem(vocal,0)
                        } else if c == route?.right {
                            mix = stem(backing,1) + gain * stem(vocal,1)
                        } else { mix = 0 }
                    } else { mix = stem(backing,c) + gain * stem(vocal,c) }
                    if mix.isFinite {
                        let output = samples.advanced(by: frame * channels + c)
                        output.pointee += (mix - output.pointee) * transition
                    }
                }
            }
        }
    }
}
#endif
