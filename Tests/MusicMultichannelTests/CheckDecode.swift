import AVFoundation
import AudioToolbox
import Foundation

@main struct CheckDecode {
    static func main() throws {
        let file = URL(fileURLWithPath:CommandLine.arguments[1])
        let out = URL(fileURLWithPath:CommandLine.arguments[2])
        let source = try AVAudioFile(forReading:file,commonFormat:.pcmFormatFloat32,interleaved:false)
        let rate=source.processingFormat.sampleRate
        let buffer=AVAudioPCMBuffer(pcmFormat:source.processingFormat,frameCapacity:AVAudioFrameCount(min(Int64(rate),source.length)))!
        try source.read(into:buffer)
        precondition(buffer.frameLength>2048)
        let layout=AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_MPEG_5_1_A)!
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channelLayout:layout)
        let six=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:buffer.frameLength)!
        six.frameLength=buffer.frameLength
        for channel in 0..<6 {
            // Existing non-musical fixture samples only; no synthesized material or playback.
            let input=buffer.floatChannelData![channel % Int(source.processingFormat.channelCount)]
            six.floatChannelData![channel].update(from:input,count:Int(buffer.frameLength))
        }
        let settings:[String:Any]=[AVFormatIDKey:kAudioFormatFLAC,AVSampleRateKey:rate,AVNumberOfChannelsKey:6,
            AVEncoderBitDepthHintKey:16,AVChannelLayoutKey:Data(bytes:layout.layout,count:MemoryLayout<AudioChannelLayout>.size)]
        do {
            let output=try AVAudioFile(forWriting:out,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
            try output.write(from:six)
        }
        let decoded=try AVAudioFile(forReading:out)
        precondition(decoded.processingFormat.channelCount==6)
        let dur=Int(Double(decoded.length)/decoded.processingFormat.sampleRate*1000)
        let clip=try MusicAlignmentAudioClip.read(out,startMs:0,endMs:dur,minimumSamples:1)
        precondition(clip.left.count==clip.right.count && clip.left.count>0)
        precondition(clip.left.allSatisfy(\.isFinite) && clip.right.allSatisfy(\.isFinite))
        precondition(clip.left.count>=Int(Double(dur)*44.1)-2)
        print("PASS actual 6-channel FLAC decode; sample rate \(decoded.processingFormat.sampleRate), channels \(decoded.processingFormat.channelCount), \(clip.left.count) stereo frames. No playback.")
    }
}
