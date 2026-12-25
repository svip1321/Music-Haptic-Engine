import AVFoundation
import AudioToolbox

/// Deterministic channel-label based model downmix. Never changes the original
/// recording or the output deck's ordinary multichannel PCM.
struct MusicStereoLayout {
    struct FrontRoute: Sendable, Equatable {
        let channels: Int
        let left: Int
        let right: Int
    }
    let route: FrontRoute
    let leftWeights: [Float]
    let rightWeights: [Float]

    static func resolve(format: AVAudioFormat, isFLAC: Bool) -> Self? {
        let count = Int(format.channelCount)
        guard (3...16).contains(count) else { return nil }
        if let layout = format.channelLayout,
           let labels = channelLabels(layout.layout, count: count),
           let plan = make(labels: labels) { return plan }
        // The FLAC format specifies this canonical order when no useful
        // explicit layout is available. Do not guess for other formats.
        guard isFLAC, let labels = flacLabels(count) else { return nil }
        return make(labels: labels)
    }

    static func supportsModel(format: AVAudioFormat, isFLAC: Bool) -> Bool {
        (1...2).contains(format.channelCount) || resolve(format: format, isFLAC: isFLAC) != nil
    }

    static func flacLabels(_ count: Int) -> [AudioChannelLabel]? {
        let l = kAudioChannelLabel_Left, r = kAudioChannelLabel_Right
        let c = kAudioChannelLabel_Center, b = kAudioChannelLabel_LFEScreen
        let sl = kAudioChannelLabel_LeftSurround, sr = kAudioChannelLabel_RightSurround
        let bl = kAudioChannelLabel_RearSurroundLeft, br = kAudioChannelLabel_RearSurroundRight
        switch count {
        case 3: return [l,r,c]
        case 4: return [l,r,bl,br]
        case 5: return [l,r,c,bl,br]
        case 6: return [l,r,c,b,bl,br]
        case 7: return [l,r,c,b,kAudioChannelLabel_CenterSurround,sl,sr]
        case 8: return [l,r,c,b,bl,br,sl,sr]
        default: return nil
        }
    }

    private static func channelLabels(_ layout: UnsafePointer<AudioChannelLayout>, count: Int) -> [AudioChannelLabel]? {
        let tag = layout.pointee.mChannelLayoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return descriptions(layout, count:count)
        }
        var specifier: UInt32 = tag
        var property = kAudioFormatProperty_ChannelLayoutForTag
        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            specifier = layout.pointee.mChannelBitmap.rawValue
            property = kAudioFormatProperty_ChannelLayoutForBitmap
        }
        var bytes: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioFormatGetPropertyInfo(property,size,&specifier,&bytes) == noErr,
              bytes >= MemoryLayout<AudioChannelLayout>.size, bytes <= 4096 else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount:Int(bytes),alignment:MemoryLayout<AudioChannelLayout>.alignment)
        defer { storage.deallocate() }
        guard AudioFormatGetProperty(property,size,&specifier,&bytes,storage) == noErr else { return nil }
        return descriptions(UnsafePointer(storage.assumingMemoryBound(to:AudioChannelLayout.self)),count:count)
    }

    private static func descriptions(_ layout: UnsafePointer<AudioChannelLayout>, count: Int) -> [AudioChannelLabel]? {
        guard Int(layout.pointee.mNumberChannelDescriptions) == count,
              let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) else { return nil }
        let start = UnsafeRawPointer(layout).advanced(by:offset).assumingMemoryBound(to:AudioChannelDescription.self)
        return (0..<count).map { start[$0].mChannelLabel }
    }

    static func make(labels: [AudioChannelLabel]) -> Self? {
        guard (3...16).contains(labels.count),
              labels.filter({$0 == kAudioChannelLabel_Left}).count == 1,
              labels.filter({$0 == kAudioChannelLabel_Right}).count == 1,
              let frontLeft=labels.firstIndex(of:kAudioChannelLabel_Left),
              let frontRight=labels.firstIndex(of:kAudioChannelLabel_Right) else { return nil }
        var left:[Float]=[],right:[Float]=[]
        for label in labels {
            let weights:(Float,Float)
            switch label {
            case kAudioChannelLabel_Left: weights=(1,0)
            case kAudioChannelLabel_Right: weights=(0,1)
            case kAudioChannelLabel_Center, kAudioChannelLabel_Mono: weights=(0.70710678,0.70710678)
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect,
                 kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_LeftCenter,
                 kAudioChannelLabel_LeftWide, kAudioChannelLabel_VerticalHeightLeft,
                 kAudioChannelLabel_TopBackLeft, kAudioChannelLabel_LeftTopMiddle: weights=(0.70710678,0)
            case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect,
                 kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_RightCenter,
                 kAudioChannelLabel_RightWide, kAudioChannelLabel_VerticalHeightRight,
                 kAudioChannelLabel_TopBackRight, kAudioChannelLabel_RightTopMiddle: weights=(0,0.70710678)
            case kAudioChannelLabel_CenterSurround, kAudioChannelLabel_CenterSurroundDirect,
                 kAudioChannelLabel_TopCenterSurround, kAudioChannelLabel_VerticalHeightCenter,
                 kAudioChannelLabel_TopBackCenter: weights=(0.5,0.5)
            // Retain a conservative amount of the low-frequency effects in the
            // model's stereo copy; the original LFE is never altered.
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2: weights=(0.25,0.25)
            default: return nil
            }
            left.append(weights.0);right.append(weights.1)
        }
        // Fixed layout-wide headroom; no per-tile normalization or seam gain jumps.
        let divisor=max(1,max(left.reduce(0,+),right.reduce(0,+)))
        return .init(route:.init(channels:labels.count,left:frontLeft,right:frontRight),
                     leftWeights:left.map{$0/divisor},rightWeights:right.map{$0/divisor})
    }

    /// Numerical PCM transformation only. Caller owns the output and exact clock.
    /// Process bounded chunks, so a 6-channel source never allocates a whole
    /// multichannel model window.
    func mix(_ input: AVAudioPCMBuffer, into output: AVAudioPCMBuffer, offset: Int) -> Bool {
        let n = Int(input.frameLength)
        guard n > 0, offset >= 0, offset+n <= Int(output.frameCapacity),
              Int(input.format.channelCount)==route.channels, output.format.channelCount==2,
              let source=input.floatChannelData,let target=output.floatChannelData else { return false }
        let l=target[0].advanced(by:offset),r=target[1].advanced(by:offset)
        l.update(repeating:0,count:n);r.update(repeating:0,count:n)
        for ch in 0..<route.channels {
            let samples=source[ch],a=leftWeights[ch],b=rightWeights[ch]
            guard UnsafeBufferPointer(start:samples,count:n).allSatisfy(\.isFinite) else { return false }
            for i in 0..<n { l[i] += samples[i]*a; r[i] += samples[i]*b }
        }
        return UnsafeBufferPointer(start:l,count:n).allSatisfy(\.isFinite)
            && UnsafeBufferPointer(start:r,count:n).allSatisfy(\.isFinite)
    }
}
