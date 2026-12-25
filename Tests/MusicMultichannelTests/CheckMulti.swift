import AVFoundation
import AudioToolbox

@main struct CheckMulti {
    static func main() throws {
        let tags:[AudioChannelLayoutTag]=[kAudioChannelLayoutTag_MPEG_3_0_A,kAudioChannelLayoutTag_Quadraphonic,
            kAudioChannelLayoutTag_MPEG_5_0_A,kAudioChannelLayoutTag_MPEG_5_1_A,kAudioChannelLayoutTag_MPEG_5_1_B,
            kAudioChannelLayoutTag_MPEG_5_1_C,kAudioChannelLayoutTag_MPEG_5_1_D,kAudioChannelLayoutTag_MPEG_6_1_A,kAudioChannelLayoutTag_MPEG_7_1_C]
        var checks=0
        for tag in tags {
            guard let layout=AVAudioChannelLayout(layoutTag:tag),let fmt=AVAudioFormat(standardFormatWithSampleRate:44100,channelLayout:layout) as AVAudioFormat?,
                  let plan=MusicStereoLayout.resolve(format:fmt,isFLAC:false) else { fatalError("Layout missing \(tag)") }
            let count=Int(fmt.channelCount)
            precondition(plan.route.channels==count && plan.route.left != plan.route.right)
            precondition(plan.leftWeights[plan.route.left]>0 && plan.rightWeights[plan.route.left]==0)
            precondition(plan.rightWeights[plan.route.right]>0 && plan.leftWeights[plan.route.right]==0)
            precondition(plan.leftWeights.reduce(0,+)<=1.000001 && plan.rightWeights.reduce(0,+)<=1.000001)
            let source=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:257)!
            let stereo=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
            let dest=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:400)!
            source.frameLength=257
            let src=source.floatChannelData!,out=dest.floatChannelData!
            for ch in 0..<count {
                for k in 0..<257 {src[ch][k] = Float(ch+1)/Float(count+1)}
            }
            precondition(plan.mix(source,into:dest,offset:23))
            let l=(0..<count).reduce(Float(0)){$0+src[$1][0]*plan.leftWeights[$1]}
            let r=(0..<count).reduce(Float(0)){$0+src[$1][0]*plan.rightWeights[$1]}
            for k in 23..<280 {
                precondition(abs(out[0][k]-l)<0.000001 && abs(out[1][k]-r)<0.000001);checks+=1
            }
            src[0][1] = .nan
            precondition(!plan.mix(source,into:dest,offset:0))
            print("PASS layout tag \(tag) channels \(count), front \(plan.route.left)/\(plan.route.right)")
        }
        for n in 3...8 {
            let labels=MusicStereoLayout.flacLabels(n)!
            let plan=MusicStereoLayout.make(labels:labels)!
            precondition(plan.route.left==0 && plan.route.right==1 && plan.route.channels==n)
            precondition(plan.leftWeights.count==n && plan.rightWeights.count==n)
            checks+=1
        }
        precondition(MusicStereoLayout.make(labels:[kAudioChannelLabel_Unknown,kAudioChannelLabel_Right,kAudioChannelLabel_Center])==nil)
        print("PASS \(checks) numeric frame and FLAC layout checks")
    }
}
