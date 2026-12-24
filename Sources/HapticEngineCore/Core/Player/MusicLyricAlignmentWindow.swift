import Foundation

/// The next lyric is an outer bound, not the expected end of singing.
enum MusicLyricAlignmentWindow {
    static let shortWindowMs = 12_000
    static let maximumWindowMs = 24_000
    static let headProbeLookbackMs = 480
    static let headEdgeMs = 30

    // Timestamp anchors locate a neighborhood, not an artificial vocal cut.
    static let acousticExtensionMs = 3_000

    /// Find an actual quiet interval (at least 120 ms) in the already
    /// separated human track. Require audible material in the same window.
    /// No speech model runs during this inexpensive scan.
    static func quietBoundary(_ pcm:[Float], sampleRate:Int=44_100, clipStart:Int,
                              target:Int, minimum:Int, maximum:Int)->Int? {
        guard (8_000...48_000).contains(sampleRate),minimum<=maximum else{return nil}
        let frame=max(1,sampleRate/50), count=pcm.count/frame
        guard count>=8 else{return nil}
        var levels:[Float]=[]; levels.reserveCapacity(count)
        for i in 0..<count {
            var energy:Float=0
            for x in pcm[(i*frame)..<((i+1)*frame)] {guard x.isFinite else{return nil};energy+=x*x}
            levels.append(sqrt(energy/Float(frame)))
        }
        let sorted=levels.sorted(),high=sorted[min(count-1,count*9/10)],low=sorted[count/5]
        guard high>=0.0025 else{return nil}
        let floor=max(0.0015,min(high*0.12,low*2.5+0.0005))
        var best:Int?; var i=0
        while i<count {
            guard levels[i]<floor else{i+=1;continue}
            let first=i
            while i<count,levels[i]<floor {i+=1}
            guard i-first>=6 else{continue}
            let lo=max(minimum,clipStart+first*20+40)
            let hi=min(maximum,clipStart+i*20-40)
            guard lo<=hi else{continue}
            let candidate=min(hi,max(lo,target))
            if best.map({abs(candidate-target)<abs($0-target)}) ?? true {best=candidate}
        }
        return best
    }

    static func contextualPlan(base:Plan,earliest:Int,latest:Int,previousEnd:Int?,nextStart:Int?,
                               quietHead:Int?,quietTail:Int?,repair:Bool,repairHead:Bool=true,repairTail:Bool=true)->Plan? {
        let floor=max(earliest,previousEnd ?? earliest)
        let ceiling=min(latest,nextStart ?? latest)
        guard floor<ceiling else{return nil}
        // A repair opens the bounded previous-word context and extra tail;
        // a first attempt uses measured quiet edges when available.
        let from=repair && repairHead ? floor : max(floor,min(quietHead ?? base.from,base.authoredStart))
        let target=repair && repairTail ? min(ceiling,base.through+acousticExtensionMs) : (quietTail ?? base.through)
        let through=min(ceiling,from+maximumWindowMs,target)
        guard from<=base.authoredStart+240,through>base.authoredStart,through-from>=240 else{return nil}
        return .init(from:from,through:through,authoredStart:base.authoredStart,
                     isLongGap:through-from>shortWindowMs,hasAuthoredEnd:base.hasAuthoredEnd)
    }

    struct WordAnchorRange: Equatable, Sendable {
        let indices:Range<Int>
        let from:Int
        let through:Int
        let weak:Bool
    }

    /// Bound an unclear phoneme cluster by the last sample of its reliable
    /// preceding word and the first sample of its reliable following word.
    /// Long-held vowels next to very short words are also worth a local look.
    static func anchoredWordRanges(_ marks:[(start:Int,end:Int)],supported:Set<Int>,frameMs:Int,externalStart:Int?=nil,externalEnd:Int?=nil,preserveSupported:Bool=false)->[WordAnchorRange] {
        guard marks.count>=2 else{return []}
        let widths=marks.map{$0.end-$0.start}
        let weak=marks.indices.map{!supported.contains($0) || widths[$0]<max(18,frameMs)}
        var candidates:[Range<Int>]=[];var i=0
        while i<marks.count {
            guard weak[i] else{i+=1;continue}
            var lo=i;while i<marks.count,weak[i]{i+=1};var hi=i
            if !preserveSupported,lo>0,widths[lo-1]>=900,marks[lo].start-marks[lo-1].end<=80 {lo-=1}
            // A held vowel followed by several squeezed syllables belongs
            // to the same uncertain cluster, not to a false clear anchor.
            if !preserveSupported,lo>=2,widths[lo-1]<=160,widths[lo-2]>=900,
               marks[lo].start-marks[lo-1].end<=80,marks[lo-1].start-marks[lo-2].end<=80 {lo-=2}
            if !preserveSupported,hi<marks.count,widths[hi]>=900,marks[hi].start-marks[hi-1].end<=80 {hi+=1}
            if !preserveSupported,hi+1<marks.count,widths[hi]<=160,widths[hi+1]>=900,
               marks[hi].start-marks[hi-1].end<=80,marks[hi+1].start-marks[hi].end<=80 {hi+=2}
            candidates.append(lo..<hi)
        }
        if !preserveSupported,marks.count>=2 {
            for i in 0..<(marks.count-1) where supported.contains(i) && supported.contains(i+1) {
                let terminal=i+2==marks.count
                let interior=i>0 && i+2<marks.count
                let tailCandidate=terminal && externalEnd != nil && terminalPairNeedsReview(previousDuration:widths[i],lastDuration:widths[i+1],gap:marks[i+1].start-marks[i].end)
                let innerCandidate=interior && max(widths[i],widths[i+1])>=1000 && min(widths[i],widths[i+1])<=160 && marks[i+1].start-marks[i].end<=80
                if tailCandidate || innerCandidate {candidates.append(i..<(i+2))}
            }
        }
        var accepted:[WordAnchorRange]=[]
        for span in candidates {
            guard span.count<=12,span.count<marks.count || (externalStart != nil && externalEnd != nil && !span.contains(where:{weak[$0]})) else{continue}
            let left=span.lowerBound>0 ? (!weak[span.lowerBound-1] ? marks[span.lowerBound-1].end:nil):externalStart
            let right=span.upperBound<marks.count ? (!weak[span.upperBound] ? marks[span.upperBound].start:nil):externalEnd
            guard let from=left,let through=right else{continue}
            guard from>=0,through-from>=span.count,through-from<=maximumWindowMs,
                  !accepted.contains(where:{ $0.indices.lowerBound<=span.upperBound && span.lowerBound<=$0.indices.upperBound }) else{continue}
            accepted.append(.init(indices:span,from:from,through:through,weak:span.contains(where:{weak[$0]})))
            // At most the number of disjoint word clusters (<=90 groups).
        }
        return accepted
    }

    /// The missing-right seam requires its *original* acoustic evidence.
    /// Visual uniform fill deliberately removes exact support and therefore
    /// cannot be used to decide whether enough evidence ever existed.
    static func acceptsRawSeam(total:Int,split:Int,supported:Set<Int>)->Bool {
        guard split>0,split<total,supported.contains(split-1) else{return false}
        return supported.filter{split<=$0 && $0<total}.count*2>=total-split
    }

    /// A decoder path may be retained only as a *candidate* when it has
    /// substantial support and a few unclear phonemes. Final publication
    /// still requires real supported words or a verified bracket repair.
    static func eligiblePartialPath(total:Int,supported:Int)->Bool {
        total>=3 && supported>=2 && supported*5>=total*3
    }
    /// An implausibly squeezed terminal word after a held preceding vowel
    /// is an onset candidate, not a reason to sweep from the line's end.
    static func terminalPairNeedsReview(previousDuration:Int,lastDuration:Int,gap:Int)->Bool {
        previousDuration>=900 && lastDuration>0 && lastDuration<=300 && previousDuration>=lastDuration*4 && gap<=80 && gap>=0
    }

    /// Only the unresolved seam is opened: known words on either side
    /// remain unchanged. A whole missing row requires actual model evidence.
    static func seamRange(leftReliable:[Bool],rightReliable:[Bool],lateMissingRight:Bool=false)->(left:Range<Int>,right:Range<Int>)? {
        guard let last=leftReliable.lastIndex(of:true) else{return nil}
        if lateMissingRight {
            guard rightReliable.allSatisfy({!$0}),!rightReliable.isEmpty,
                  leftReliable.count>=2 else{return nil}
            // Include the terminal pronunciation whose old end blocked the
            // next line. Its preceding reliable word is the immutable anchor.
            let edge=min(last,leftReliable.count-2)
            guard let anchor=leftReliable[...edge].lastIndex(of:true) else{return nil}
            return ((anchor+1)..<leftReliable.count,0..<rightReliable.count)
        }
        guard let first=rightReliable.firstIndex(of:true) else{return nil}
        let l=(last+1)..<leftReliable.count,r=0..<first
        guard !l.isEmpty || !r.isEmpty,l.count+r.count<=12 else{return nil}
        return (l,r)
    }

    static func seamFits(leftEnd:Int?,rightStart:Int?,leftLatest:Int,rightEarliest:Int)->Bool {
        guard let leftEnd,let rightStart else{return false}
        return leftEnd<=rightStart && leftEnd<=leftLatest && rightStart>=rightEarliest
    }

    static func shortLocalClip(_ duration:Int)->Bool {duration<240}

    /// Quarantine only a neighboring saved edge that both drifts far from
    /// its authored position AND leaves an impossible/unusually short clip
    /// for an unresolved adjacent line. Do not globally retime old results.
    static func suspectNeighbors(authored:Int,nextAuthored:Int,groupCount:Int,previousEnd:Int?,nextStart:Int?)->(previous:Bool,next:Bool) {
        let expected=max(240,nextAuthored-authored)
        let minimum=max(400,min(expected*3/5,max(600,groupCount*160)))
        let from=max(authored-160,previousEnd ?? authored-160)
        let to=min(nextAuthored,nextStart ?? nextAuthored)
        let tooShort=to-from<minimum
        let severe=max(700,min(1800,expected/3))
        let prior=previousEnd.map{$0>authored+700 && (tooShort || $0-authored>severe)} ?? false
        let next=nextStart.map{$0<nextAuthored-700 && (tooShort || nextAuthored-$0>severe)} ?? false
        return (prior,next)
    }
    /// Automatic completion only runs after genuinely new reliable context
    /// appears, never a blind repeat of the same acoustic window.
    static func gainedReliableAnchor(previous:Int?,next:Int?,oldPrevious:Int?,oldNext:Int?)->Bool {
        func changed(_ new:Int?,_ old:Int?)->Bool {
            guard let new else{return false}
            return old.map{abs($0-new)>=20} ?? true
        }
        return changed(previous,oldPrevious) || changed(next,oldNext)
    }
    static func protectedNextBoundary(next:Int,following:Int)->Int {
        next+min(600,max(180,(following-next)/5))
    }

    /// Two independently supported neighboring words overlap: split the
    /// overlap exactly at its midpoint, with nonzero durations on both sides.
    /// An overlap consuming a large phrase is an abnormal anchor conflict
    /// and must go through vocal-context rechecking instead of blind trimming.
    static func overlapMidpoint(leftStart:Int,leftEnd:Int,rightStart:Int,rightEnd:Int)->Int? {
        let overlap=leftEnd-rightStart
        guard overlap>0,overlap<=500,rightStart>=leftStart,leftEnd<=rightEnd else{return nil}
        let mid=rightStart+overlap/2
        guard mid>leftStart,mid<rightEnd else{return nil}
        return mid
    }

    /// Visual-only, uniform fill in the bounded anchor interval. Integer
    /// partitions are contiguous, end exactly at B, never create zero widths.
    static func uniformWordTimes(weights:[Int],from:Int,through:Int)->[(start:Int,end:Int)]? {
        guard !weights.isEmpty,weights.allSatisfy({$0>0 && $0<=300}),from>=0,through>from,
              through-from<=maximumWindowMs else{return nil}
        let total=weights.reduce(0,+),span=through-from
        guard total<=span else{return nil}
        var cursor=0;var result:[(start:Int,end:Int)]=[]
        for weight in weights {
            let begin=from+span*cursor/total;cursor+=weight
            let end=from+span*cursor/total
            guard end>begin else{return nil};result.append((begin,end))
        }
        return result
    }

    static func headProbeStart(earliest: Int, firstAttempt: Int, precedingAlignedEnd: Int?) -> Int? {
        let candidate = max(0, earliest, precedingAlignedEnd ?? 0)
        return candidate <= firstAttempt - 60 ? candidate : nil
    }

    /// A decoded SOFA frame uses the model hop divided by its output scale.
    static func guardedEnd(end: Int, nextStart: Int?, sampleRate: Int, hop: Int, scale: Int) -> Int {
        guard let nextStart, sampleRate > 0, hop > 0, scale > 0 else { return end }
        let framesMs = Int(ceil(20_000.0 * Double(hop) / Double(sampleRate * scale)))
        return min(end, nextStart - max(1, framesMs))
    }

    struct Plan: Equatable, Sendable {
        let from: Int
        let through: Int
        let authoredStart: Int
        let isLongGap: Bool
        let hasAuthoredEnd: Bool
    }

    static func plan(start: Int, previous: Int, next: Int, duration: Int, authoredEnd: Int? = nil) -> Plan? {
        guard (0...7_200_000).contains(start), (0...7_200_000).contains(previous),
              (1...7_200_000).contains(duration), next > start else { return nil }
        let from = max(previous, start - 160)
        let hardEnd = min(next, duration)
        guard hardEnd - from >= 240 else { return nil }
        let long = hardEnd - from > shortWindowMs
        guard long else {
            // Leave all existing short-window processing unchanged.
            return .init(from: from, through: hardEnd, authoredStart: start,
                         isLongGap: false, hasAuthoredEnd: false)
        }
        let ceiling = min(from + maximumWindowMs, hardEnd)
        let knownEnd = authoredEnd.map { $0 >= start + 220 && $0 <= ceiling - 200 } ?? false
        return .init(from: from, through: ceiling, authoredStart: start,
                     isLongGap: true, hasAuthoredEnd: knownEnd)
    }

    /// A manual supplemental pass uses only verified neighbor timestamps
    /// captured before the pass. No neighboring row runs a model again.
    struct Supplement: Sendable {
        let plan: Plan
        let previousVerifiedEnd: Int?
        let nextVerifiedStart: Int?
    }

    static func supplement(start: Int, earliest: Int, latest: Int, originalNext: Int,
                           duration: Int, authoredEnd: Int?, previousEnd: Int?, nextStart: Int?) -> Supplement? {
        let floor = max(earliest, previousEnd ?? earliest)
        let ceiling = min(duration, latest, nextStart ?? originalNext)
        let through = min(ceiling, floor + maximumWindowMs)
        guard floor >= 0, floor <= start + 240, through > start,
              through - floor >= 240 else { return nil }
        let knownEnd = authoredEnd.map { $0 >= start + 220 && $0 <= through - 260 } ?? false
        return Supplement(plan: .init(from: floor, through: through, authoredStart: start,
                                     isLongGap: through - floor > shortWindowMs, hasAuthoredEnd: knownEnd),
                          previousVerifiedEnd: previousEnd, nextVerifiedStart: nextStart)
    }

    static func acceptsSupplement(start: Int, end: Int, within context: Supplement) -> Bool {
        start >= context.plan.from && end > start && end <= context.plan.through &&
        (context.previousVerifiedEnd.map { start >= $0 } ?? true) &&
        (context.nextVerifiedStart.map { end <= $0 } ?? true)
    }

    /// On separated vocal PCM, find an anchored phrase with an audible tail
    /// and room for actual silence. A silent/ambiguous or window-filling result
    /// is not reliable enough to replace authored timestamps.
    static func vocalTail(_ pcm: [Float], sampleRate: Int, anchorMs: Int) throws -> Int? {
        guard (8_000...48_000).contains(sampleRate), (0...500).contains(anchorMs),
              pcm.count <= sampleRate * maximumWindowMs / 1000 else { return nil }
        let frameSize = sampleRate / 50    // 20 ms
        let frameCount = pcm.count / frameSize
        guard frameCount >= 30 else { return nil }
        var levels: [Float] = []
        levels.reserveCapacity(frameCount)
        for frame in 0..<frameCount {
            if frame.isMultiple(of: 32) { try Task.checkCancellation() }
            let start = frame * frameSize
            var sums: Float = 0
            for i in start..<(start + frameSize) {
                let v = pcm[i]
                guard v.isFinite else { return nil }
                sums += v*v
            }
            levels.append(sqrt(sums / Float(frameSize)))
        }
        let sorted = levels.sorted()
        let high = sorted[min(sorted.count - 1, sorted.count * 94 / 100)]
        guard high >= 0.0025 else { return nil }
        let low = sorted[sorted.count / 5]
        // Suppress steady low-level leakage from accompaniment.
        let threshold = max(0.0015, low * 3.5, high * 0.16)
        let active = levels.map { $0 >= threshold }
        let stable = active.indices.map { i -> Bool in
            guard active[i] else { return false }
            return active[max(0,i-2)...min(active.count-1,i+2)].filter { $0 }.count >= 3
        }
        let indices = stable.indices.filter { stable[$0] }
        guard let first = indices.first, let last = indices.last,
              first * 20 <= anchorMs + 1_300,
              last > first, indices.count >= 9,
              (frameCount - last - 1) * 20 >= 460 else { return nil }
        // Separate islands after long silence don't establish that they
        // belong to this line. Refuse the ambiguous window rather than
        // assigning the target line to a later harmony or phrase.
        guard !zip(indices, indices.dropFirst()).contains(where: { ($0.1 - $0.0) * 20 > 1_420 }) else { return nil }
        return min(pcm.count, (last + 1 + 17) * frameSize)
    }

    enum BoundaryIssue: String, Sendable {
        case missing, lateHead, clippedTail, compressedWord
    }

    static func boundaryIssue(_ marks: [(start: Int, end: Int)], authoredStart: Int, clipEnd: Int,
                              requiresTailClearance: Bool, minimumWordMs: Int = 18,
                              acousticShortWords: Set<Int> = []) -> BoundaryIssue? {
        guard let first = marks.first, let last = marks.last else { return .missing }
        if first.start > authoredStart + 1_300 { return .lateHead }
        if last.end > clipEnd || (requiresTailClearance && last.start > clipEnd - 40) { return .clippedTail }
        for (i, mark) in marks.enumerated() {
            let width = mark.end - mark.start
            if width < 18 && !(width >= minimumWordMs && acousticShortWords.contains(i)) { return .compressedWord }
        }
        return nil
    }

    static func closeEnoughForJoint(aStart: Int, bStart: Int, clipFrom: Int,
                                    nextAfterB: Int, groups: Int) -> Bool {
        // Duration between lyric anchors is not the duration of a sung pause.
        // Permit long neighbors but leave at least 2 seconds for B in the
        // bounded 24-second shared clip, plus time for its phonemes.
        let available = min(clipFrom + maximumWindowMs, nextAfterB) - bStart
        return bStart > aStart && available >= 2_000 && (1...90).contains(groups)
    }

    /// Lightweight detection only on already separated human audio.
    /// This is a routing hint, not a phoneme verdict. Ambient leakage or
    /// an actual quiet gap must not cause an automatic joint decode.
    static func continuousVocalAcross(_ pcm:[Float],sampleRate:Int=44_100,anchorSample:Int)->Bool {
        let frame=max(1,sampleRate/50)
        guard (8_000...48_000).contains(sampleRate),anchorSample>=frame*5,
              pcm.count-anchorSample>=frame*5 else{return false}
        let left=anchorSample-frame*10,right=anchorSample+frame*10
        let lo=max(0,left),hi=min(pcm.count,right)
        let count=(hi-lo)/frame
        guard count>=10 else{return false}
        var energy:[Float]=[]
        for index in 0..<count {
            let start=lo+index*frame
            var sum:Float=0
            for value in pcm[start..<(start+frame)] {
                guard value.isFinite else{return false}
                sum+=value*value
            }
            energy.append(sqrt(sum/Float(frame)))
        }
        guard let peak=energy.max(),peak>=0.0025 else{return false}
        let threshold=max(0.0015,peak*0.12)
        let center=(anchorSample-lo)/frame
        guard center>=5,center+5<=energy.count else{return false}
        let before=energy[(center-5)..<center].filter{$0>=threshold}.count
        let after=energy[center..<(center+5)].filter{$0>=threshold}.count
        let bridge=energy[(center-3)..<(center+3)].filter{$0>=threshold}.count
        return before>=3 && after>=3 && bridge>=5
    }

    /// If the ordinary cut would bisect audible human voice, permit just
    /// the existing authored-head search allowance, without cutting the tail.
    static func refinedLead(_ plan:Plan,earliest:Int,previousVerifiedEnd:Int?,crossesVoice:Bool)->Plan {
        guard crossesVoice else{return plan}
        let floor=max(earliest,previousVerifiedEnd ?? earliest,plan.through-maximumWindowMs)
        guard floor<plan.from else{return plan}
        return .init(from:floor,through:plan.through,authoredStart:plan.authoredStart,
                     isLongGap:plan.through-floor>shortWindowMs,hasAuthoredEnd:plan.hasAuthoredEnd)
    }

    /// Proactive one-pass joint clip for two immediately adjacent unfixed
    /// lines; never bridge a distinct silent phrase or exceed 24 seconds.
    static func connectedPlan(aStart:Int,bStart:Int,earliestA:Int,bLatest:Int,nextAfterB:Int,
                              duration:Int,previousVerifiedEnd:Int?,groupsA:Int,groupsB:Int,
                              crossesVoice:Bool)->Plan? {
        guard crossesVoice,bStart>aStart,bStart-aStart<=6_000,
              groupsA>0,groupsB>0,groupsA+groupsB<=90 else{return nil}
        let floor=max(earliestA,previousVerifiedEnd ?? earliestA)
        let cap=min(duration,bLatest,nextAfterB,floor+maximumWindowMs)
        guard floor>=0,floor<=aStart,cap-bStart>=min(2_000,max(240,groupsB*50)) else{return nil}
        return .init(from:floor,through:cap,authoredStart:aStart,isLongGap:cap-floor>shortWindowMs,hasAuthoredEnd:false)
    }

    static func acceptsConnectedBoundary(aStart:Int,aEnd:Int,bStart:Int,bEnd:Int,
                                         earliestA:Int,latestA:Int,earliestB:Int,latestB:Int,
                                         authoredA:Int,authoredB:Int,plan:Plan)->Bool {
        aStart>=max(plan.from,earliestA) && aEnd>aStart && aEnd<=latestA &&
        bStart>=max(aEnd,earliestB) && bEnd>bStart && bEnd<=min(latestB,plan.through) &&
        aStart<=authoredA+1_300 && bStart<=authoredB+1_300
    }

    static func plausibleLongOnsets(_ marks: [(start: Int, end: Int)], authoredStart: Int, clipEnd: Int, requiresTailClearance: Bool = true) -> Bool {
        boundaryIssue(marks, authoredStart: authoredStart, clipEnd: clipEnd,
                      requiresTailClearance: requiresTailClearance) == nil
    }
}

#if os(iOS)
extension MusicLyricAlignmentWindow.BoundaryIssue {
    var diagnosticReason: ModelAlignmentDiagnostics.Reason {
        switch self {
        case .missing: return .invalidTimestamps
        case .lateHead: return .lateVocalOnset
        case .clippedTail: return .clippedVocalTail
        case .compressedWord: return .compressedPronunciation
        }
    }
}
#endif
