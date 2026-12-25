import AVFoundation
import Foundation
import XCTest
@testable import DeckHarness

final class MusicSingingMixerTests: XCTestCase {
    private func pair(at directory: URL, frames: Int = 4410, corrupt: Bool = false) throws -> MusicSingingPCM? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let vocal = directory.appendingPathComponent("test-v.caf")
        let backing = directory.appendingPathComponent("test-a.caf")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        for (url, l, r) in [(vocal, Float(0.25), Float(0.1)), (backing, Float(0.3), Float(0.15))] {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let pcm = try XCTUnwrap(buffer.floatChannelData)
            for i in 0..<frames {
                pcm[0][i] = l + (i >= 2205 ? 0.07 : 0)
                pcm[1][i] = r
            }
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        return MusicSingingPCM(vocal: vocal, accompaniment: backing, frames: Int64(frames + (corrupt ? 1 : 0)))
    }

    func testOriginalPassesThroughThenRampsToStereoAccompaniment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pcm = try XCTUnwrap(pair(at: directory))
        let mixer = MusicSingingMixer()
        mixer.setPCM(pcm)
        var audio = (0..<4000).map { $0.isMultiple(of: 2) ? Float(0.55) : 0.25 }
        let original = audio
        audio.withUnsafeMutableBufferPointer {
            mixer.render($0.baseAddress!, count: 2000, channels: 2, startTime: 0, sampleRate: 44_100)
        }
        XCTAssertEqual(audio, original)
        mixer.setLevel(0)
        audio.withUnsafeMutableBufferPointer {
            mixer.render($0.baseAddress!, count: 2000, channels: 2, startTime: 0, sampleRate: 44_100)
        }
        XCTAssertEqual(audio[0], audio[2], accuracy: 0.02)
        XCTAssertLessThan(abs(audio[0] - original[0]), 0.01)
        XCTAssertEqual(audio[3998], 0.3, accuracy: 0.001)
        XCTAssertEqual(audio[3999], 0.15, accuracy: 0.001)
        // Seek using the same advancing clock and resample at the actual deck rate.
        audio.withUnsafeMutableBufferPointer {
            mixer.render($0.baseAddress!, count: 2000, channels: 2, startTime: 0.0501, sampleRate: 48_000)
        }
        XCTAssertEqual(audio[0], 0.37, accuracy: 0.001)
        XCTAssertEqual(audio[1], 0.15, accuracy: 0.001)
        mixer.setLevel(1)
        audio = original
        audio.withUnsafeMutableBufferPointer {
            mixer.render($0.baseAddress!, count: 2000, channels: 2, startTime: 0, sampleRate: 44_100)
        }
        XCTAssertEqual(audio[3998], original[3998])
        XCTAssertEqual(audio[3999], original[3999])
        mixer.setPCM(nil)
        audio = original
        audio.withUnsafeMutableBufferPointer {
            mixer.render($0.baseAddress!, count: 2000, channels: 2, startTime: 0, sampleRate: 44_100)
        }
        XCTAssertEqual(audio, original)
    }

    func testMultichannelOriginalAndFrontStereoCrossfade() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pcm = try XCTUnwrap(pair(at: directory))
        let mixer = MusicSingingMixer()
        mixer.setMultichannelRoute(.init(channels:6,left:1,right:2))
        mixer.setPCM(pcm)
        let original=(0..<12000).map{Float(($0%6)+1)/10}
        var audio=original
        audio.withUnsafeMutableBufferPointer{mixer.render($0.baseAddress!,count:2000,channels:6,startTime:0,sampleRate:44100)}
        XCTAssertEqual(audio,original)
        mixer.setLevel(0)
        audio.withUnsafeMutableBufferPointer{mixer.render($0.baseAddress!,count:2000,channels:6,startTime:0,sampleRate:44100)}
        let last=1999*6
        XCTAssertEqual(audio[last+1],0.3,accuracy:0.001)
        XCTAssertEqual(audio[last+2],0.15,accuracy:0.001)
        for channel in [0,3,4,5]{XCTAssertEqual(audio[last+channel],0,accuracy:0.001)}
        mixer.setLevel(1);audio=original
        audio.withUnsafeMutableBufferPointer{mixer.render($0.baseAddress!,count:2000,channels:6,startTime:0,sampleRate:44100)}
        for ch in 0..<6 {XCTAssertEqual(audio[last+ch],original[last+ch])}
        mixer.setMultichannelRoute(nil);mixer.setLevel(0);audio=original
        audio.withUnsafeMutableBufferPointer{mixer.render($0.baseAddress!,count:2000,channels:6,startTime:0,sampleRate:44100)}
        XCTAssertEqual(audio,original)
    }

    func testRefusesMismatchedFrameCount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(try pair(at: directory, corrupt: true))
    }
}
