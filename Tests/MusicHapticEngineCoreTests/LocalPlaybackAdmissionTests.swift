import XCTest
import Combine
import UIKit
import AVFoundation
import AudioToolbox
import Metal
@testable import HapticEngineCore

final class LocalPlaybackAdmissionTests: XCTestCase {
    private func localTrack() -> Track {
        Track(localID: 1, relativePath: "local.wav", title: "Fixture",
              artists: [ArtistRef(id: 0, name: "Fixture")], albumName: "", seconds: 1)
    }
    private func remoteTrack() throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":2,"name":"Fixture","ar":[{"id":0,"name":"Fixture"}],"al":{"id":0,"name":"","picUrl":null},"dt":1000}"#.utf8))
    }
    func testOnlyLocalQueueAdmitted() throws {
        let local = localTrack()
        let remote = try remoteTrack()
        XCTAssertTrue(LocalPlaybackAdmission.accepts(local))
        XCTAssertFalse(LocalPlaybackAdmission.accepts(remote))
        XCTAssertTrue(LocalPlaybackAdmission.acceptsQueue([local]))
        XCTAssertFalse(LocalPlaybackAdmission.acceptsQueue([local, remote]))
        XCTAssertFalse(LocalPlaybackAdmission.acceptsQueue([]))
    }
    func testModelAndPlaybackCannotReceiveRemoteAsset() throws {
        let local = localTrack()
        let external = try XCTUnwrap(URL(string: "https://example.invalid/fixture"))
        let file = URL(fileURLWithPath: "/tmp/local.wav")
        XCTAssertTrue(LocalPlaybackAdmission.acceptsAsset(file, track: local, remoteURL: nil))
        XCTAssertFalse(LocalPlaybackAdmission.acceptsAsset(external, track: local, remoteURL: nil))
        XCTAssertFalse(LocalPlaybackAdmission.acceptsAsset(file, track: local, remoteURL: external))
        XCTAssertFalse(LocalPlaybackAdmission.acceptsAsset(file, track: try remoteTrack(), remoteURL: nil))
    }

    func testStemActionIndependentOfLyrics() {
        for active in [false,true] { for pausing in [false,true] { for paused in [false,true] { for canGenerate in [false,true] {
            let expected: MusicStemMenuAction = pausing ? .pausing : active ? .pause : paused ? .resume : canGenerate ? .generate : .hidden
            XCTAssertEqual(MusicStemMenuAction.resolve(active:active,pausing:pausing,paused:paused,canGenerate:canGenerate),expected)
        }}}}
        for track in [false,true] { for pair in [false,true] {
            XCTAssertEqual(MusicSingingReadinessPolicy.controlReady(hasTrack:track,pairAttached:pair),track && pair)
        }}
        XCTAssertEqual(MusicSingingReadinessPolicy.lookupGate(isTrial:false,recordingReady:true,deckReady:false,deckSupports:true),.waitingForDeck)
        XCTAssertEqual(MusicSingingReadinessPolicy.lookupGate(isTrial:false,recordingReady:true,deckReady:true,deckSupports:true),.eligible)
    }
    func testSixChannelModelInputKeepsFrontRoute() throws {
        let layout = try XCTUnwrap(MusicStereoLayout.make(labels:[kAudioChannelLabel_Left,kAudioChannelLabel_Right,kAudioChannelLabel_Center,kAudioChannelLabel_LFEScreen,kAudioChannelLabel_LeftSurround,kAudioChannelLabel_RightSurround]))
        XCTAssertEqual(layout.route.channels,6)
        XCTAssertEqual(layout.route.left,0)
        XCTAssertEqual(layout.route.right,1)
        XCTAssertEqual(layout.leftWeights.count,6)
        XCTAssertEqual(layout.rightWeights.count,6)
        XCTAssertGreaterThan(layout.leftWeights[2],0)
        XCTAssertEqual(layout.leftWeights[2],layout.rightWeights[2],accuracy:0.00001)
    }
    func testLocalPlaybackStateRoundtripAndDuplicateQueueEntries() throws {
        let song=localTrack()
        let state=PlaybackSession(queue:[song,song],orderedQueue:[song,song],currentIndex:1,currentTrack:song,playNext:[],source:.none,repeatMode:"all",shuffled:false,progress:0.5)
        let data=try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackSession.self,from:data),state)
        XCTAssertEqual(PlaybackAdvancePlan.next(queueCount:2,currentIndex:1,hasPlayNext:false,repeatMode:.all),.queue(index:0))
    }

    func testSystemGainNeverInheritsHiddenMute() {
        for gain:Float in [0,0.1,0.8,1,-1,2,.nan,.infinity] {
            XCTAssertEqual(PlaybackOutputPolicy.gain(systemControlled:true,stored:gain),1)
        }
        XCTAssertEqual(PlaybackOutputPolicy.gain(systemControlled:false,stored:0),0)
        XCTAssertEqual(PlaybackOutputPolicy.gain(systemControlled:false,stored:0.4),0.4)
        XCTAssertEqual(PlaybackOutputPolicy.gain(systemControlled:false,stored:-1),0)
    }

    func testDurableResumeAndInvalidQueueRecovery() throws {
        let track=localTrack().withArtwork("file:///private/old/MusicCloudCovers/abc.jpg")
        let record=LocalResumeCheckpoint(track:track,progress:0.7)
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let file=dir.appendingPathComponent("player-resume.json")
        PlaybackStateStorage.saveResume(record,to:file)
        XCTAssertEqual(try JSONDecoder().decode(LocalResumeCheckpoint.self,from:Data(contentsOf:file)),record)
        XCTAssertEqual(record.session().currentTrack,track)
        XCTAssertEqual(record.session().progress,0.7)
        let modern=PlaybackState(session:record.session())
        let encoded=try JSONEncoder().encode(modern)
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        var session=try XCTUnwrap(raw["session"] as? [String:Any])
        session["queue"]=[999]
        session["source"]=["legacyCloud":[:]]
        raw["session"]=session
        let corruptQueue=try JSONSerialization.data(withJSONObject:raw)
        XCTAssertNil(try JSONDecoder().decode(PlaybackState.self,from:corruptQueue).session)
        let salvaged=try XCTUnwrap(LocalResumeCheckpoint.recover(from:corruptQueue))
        XCTAssertEqual(salvaged.track,track)
        XCTAssertEqual(salvaged.progress,0.7)
        session["queue"]=[0]
        raw["session"]=session
        let oldSource=try JSONSerialization.data(withJSONObject:raw)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackState.self,from:oldSource).session?.currentTrack,track)
    }

    func testResumeRejectsRemoteMetadataAndInvalidTime() throws {
        let record=LocalResumeCheckpoint(track:try remoteTrack(),progress:Double.nan)
        XCTAssertFalse(record.isLocal)
        XCTAssertEqual(record.progress,0)
        let state=try JSONEncoder().encode(PlaybackState(session:record.session()))
        XCTAssertNil(LocalResumeCheckpoint.recover(from:state))
    }

    func testSceneRestoreOnlyOnReplacedOrActualBackgroundOffsetLoss() {
        for replaced in [false,true] {
            for backgrounded in [false,true] {
                for differs in [false,true] {
                    XCTAssertEqual(SceneScrollResumePolicy.requiresRestore(replaced:replaced,backgrounded:backgrounded,
                        positionDiffers:differs),replaced || (backgrounded && differs))
                }
            }
        }
        var first=StorageUsageSnapshot()
        first.device = .init(total: 10000,available: 5000)
        var next=first
        next.device = .init(total: 10000,available: 4900)
        XCTAssertFalse(first.hasSamePresentation(as:next))
        XCTAssertTrue(first.hasSameSettingsPresentation(as:next))
        next.additionalCacheBytes=64
        XCTAssertFalse(first.hasSameSettingsPresentation(as:next))
    }

    func testForegroundRefreshOnlyOnRealBackgroundOrMutation() {
        var gate=ForegroundRefreshGate()
        XCTAssertTrue(gate.shouldRefresh(active:true))
        gate.completed()
        for _ in 0..<50 {
            XCTAssertFalse(gate.shouldRefresh(active:false))
            XCTAssertFalse(gate.shouldRefresh(active:true))
        }
        for _ in 0..<50 {
            gate.backgrounded()
            XCTAssertFalse(gate.shouldRefresh(active:false))
            XCTAssertTrue(gate.shouldRefresh(active:true))
            gate.completed()
            XCTAssertFalse(gate.shouldRefresh(active:true))
        }
        gate.invalidated()
        XCTAssertTrue(gate.shouldRefresh(active:true))
    }

    func testThemePalettePersistenceAndStorageBands() throws {
        let suite = "mhe.palette.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppThemePalette.load(from: defaults), .smokePurple)
        XCTAssertEqual(AppThemePalette.smokePurple.mainRGB, .init(0x907DB6))
        XCTAssertEqual(AppThemePalette.red.mainRGB, .init(0.925,0.286,0.286))
        XCTAssertEqual(AppThemePalette.allCases.count, 5)
        for palette in AppThemePalette.allCases {
            palette.save(to: defaults)
            XCTAssertEqual(AppThemePalette.load(from: defaults), palette)
            let light = AppThemePalette.RGB(0xFFFFFF)
            let dark = AppThemePalette.RGB(0x252528)
            XCTAssertGreaterThanOrEqual(palette.contrast(palette.mainRGB,light),3)
            XCTAssertGreaterThanOrEqual(palette.contrast(palette.mainRGB,dark),3)
            XCTAssertGreaterThanOrEqual(palette.contrast(palette.textRGB(dark:false),light),4.5)
            XCTAssertGreaterThanOrEqual(palette.contrast(palette.textRGB(dark:true),dark),4.5)
            let bands = palette.storageBandRGB
            XCTAssertEqual(bands.count, 6)
            XCTAssertEqual(bands[1], palette.mainRGB)
            for (i, color) in bands.enumerated() {
                XCTAssertFalse(bands.dropFirst(i+1).contains(color))
                XCTAssertTrue((0...1).contains(color.r))
                XCTAssertTrue((0...1).contains(color.g))
                XCTAssertTrue((0...1).contains(color.b))
            }
        }
        defaults.set("musicRed",forKey:AppThemePalette.preferenceKey)
        XCTAssertEqual(AppThemePalette.load(from:defaults), .red)
        defaults.set("amberOrange",forKey:AppThemePalette.preferenceKey)
        XCTAssertEqual(AppThemePalette.load(from:defaults), .rosePink)
        XCTAssertNil(AppThemePalette.smokePurple.alternateIconName)
        XCTAssertEqual(Set(AppThemePalette.allCases.compactMap(\.alternateIconName)),
                       Set(["ThemeRed","ThemeGreen","ThemeBlue","ThemeRose"]))
        defaults.set("unknown",forKey:AppThemePalette.preferenceKey)
        XCTAssertEqual(AppThemePalette.load(from: defaults), .smokePurple)
    }

    func testNowPlayingArtworkPublicationAndNeighborPreparation() throws {
        let a=URL(fileURLWithPath:"/tmp/a.jpg"), b=URL(fileURLWithPath:"/tmp/b.jpg")
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.url(candidate:nil,prepared:b,previous:a,sameTrack:false),b)
        XCTAssertNil(NowPlayingArtworkHandoffPolicy.url(candidate:nil,prepared:nil,previous:a,sameTrack:false))
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.url(candidate:nil,prepared:nil,previous:a,sameTrack:true),a)
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.url(candidate:b,prepared:a,previous:a,sameTrack:true),b)
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.initial(hasTarget:true,hasPrevious:true,sameTrack:false),.target)
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.initial(hasTarget:false,hasPrevious:true,sameTrack:false),.placeholder)
        XCTAssertEqual(NowPlayingArtworkHandoffPolicy.initial(hasTarget:false,hasPrevious:true,sameTrack:true),.retainedSameTrack)
        func fixture(_ id:Int) -> Track {
            Track(localID:id,relativePath:"\(id).wav",title:"Fixture \(id)",artists:[],albumName:"",seconds:1)
        }
        let queue=(1...8).map(fixture)
        let targets=NowPlayingArtworkHandoffPolicy.targets(queue:queue,currentIndex:7,
                         inserted:[fixture(99)],repeatAll:true,current:queue[7])
        XCTAssertEqual(targets.map(\.id),[99,1,2,7,8])
        XCTAssertEqual(Set(targets.map(MusicAlignmentTrackKey.init)).count,targets.count)
        XCTAssertLessThanOrEqual(targets.count,5)
    }
}


extension LocalPlaybackAdmissionTests {
    func testThemePopoverPlacementAndClippedViewport() {
        let normal = CGRect(x:0,y:60,width:390,height:680)
        let bottom = ThemePalettePopoverLayout.resolve(anchor:CGRect(x:270,y:672,width:96,height:36),visible:normal,desiredHeight:240)
        XCTAssertEqual(bottom.placement,.above)
        XCTAssertEqual(bottom.arrowEdge,.bottom)
        XCTAssertEqual(bottom.height,240)
        XCTAssertFalse(bottom.scrolls)
        let top = ThemePalettePopoverLayout.resolve(anchor:CGRect(x:270,y:122,width:96,height:36),visible:normal,desiredHeight:240)
        XCTAssertEqual(top.placement,.below)
        XCTAssertEqual(top.arrowEdge,.top)
        XCTAssertEqual(top.height,240)
        let compact=CGRect(x:0,y:40,width:640,height:260)
        for y in stride(from:50.0,through:270.0,by:5) {
            let layout=ThemePalettePopoverLayout.resolve(anchor:CGRect(x:420,y:y,width:110,height:32),visible:compact,desiredHeight:360)
            XCTAssertTrue(layout.scrolls)
            XCTAssertGreaterThanOrEqual(layout.height,44)
            XCTAssertLessThan(layout.height,360)
        }
        // Cover source locations throughout compact/regular windows and scaled text.
        for viewport in [CGRect(x:0,y:60,width:320,height:480),normal,CGRect(x:0,y:30,width:1024,height:920)] {
            for y in stride(from:viewport.minY,through:viewport.maxY-32,by:8) {
                for height:CGFloat in [240,300,400,540] {
                    let anchor=CGRect(x:viewport.width-100,y:y,width:88,height:32)
                    let result=ThemePalettePopoverLayout.resolve(anchor:anchor,visible:viewport,desiredHeight:height)
                    let a=max(0,anchor.minY-viewport.minY-24), b=max(0,viewport.maxY-anchor.maxY-24)
                    XCTAssertEqual(result.scrolls,max(a,b)<height)
                    XCTAssertLessThanOrEqual(result.height,height)
                    if max(a,b)>=height { XCTAssertEqual(result.height,height) }
                    else { XCTAssertLessThanOrEqual(result.height,max(44,max(a,b))) }
                }
            }
        }
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testPlaybackRetirementFenceWaitsForAllOldDecks() async {
        let fence=PlaybackRetirementFence()
        fence.begin();fence.begin()
        XCTAssertFalse(fence.isIdle)
        var released=false
        let waiter=Task { @MainActor in await fence.wait(); released=true }
        await Task.yield()
        fence.finish()
        await Task.yield()
        XCTAssertFalse(released)
        fence.finish()
        await waiter.value
        XCTAssertTrue(released);XCTAssertTrue(fence.isIdle)
        await fence.wait()
    }

    func testSelectionCheckpointDoesNotOverwriteNewerPauseCheckpoint() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let file=dir.appendingPathComponent("resume.json")
        let track=Track(localID:1,relativePath:"local.wav",title:"Fixture",
                        artists:[ArtistRef(id:0,name:"Fixture")],albumName:"",seconds:1)
        for n in 0..<50 {
            PlaybackStateStorage.saveResume(.init(track:track,progress:Double(n),savedAt:Date()),to:file,asynchronous:true)
        }
        PlaybackStateStorage.saveResume(.init(track:track,progress:55,savedAt:Date()),to:file)
        PlaybackStateStorage.flush()
        let saved=try JSONDecoder().decode(LocalResumeCheckpoint.self,from:Data(contentsOf:file))
        XCTAssertEqual(saved.progress,55)
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testAudioPreparationDoesNotRunOnMainThread() async {
        let main=await PlaybackPreparationLane.run {Thread.isMainThread}
        XCTAssertFalse(main)
    }

    func testPreparationLatestTicketRejectsObsoleteRequests() async {
        let gate=MiniAudioCommandGate()
        let old=gate.issue()
        let current=gate.issue()
        let outcomes=await PlaybackPreparationLane.run {(gate.contains(old),gate.contains(current))}
        XCTAssertFalse(outcomes.0)
        XCTAssertTrue(outcomes.1)
        gate.cancel()
        XCTAssertFalse(gate.contains(current))
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testRapidDeckReplacementOpensLatestLocalFile() async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let deck=AudioPlaybackDeck()
        defer {deck.clear(retireForReplacement:true);try? FileManager.default.removeItem(at:directory)}
        let format=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:44100,channels:2))
        let buffer=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*3))
        buffer.frameLength=buffer.frameCapacity
        for c in 0..<2 {buffer.floatChannelData?[c].initialize(repeating:0,count:Int(buffer.frameLength))}
        let urls=try (0..<3).map { index -> URL in
            let url=directory.appendingPathComponent("\(index).wav")
            let f=try AVAudioFile(forWriting:url,settings:format.settings)
            try f.write(from:buffer);return url
        }
        let one=Task { @MainActor in await deck.load(urls[0],identifier:1,autoplay:false) }
        await Task.yield()
        let two=Task { @MainActor in await deck.load(urls[1],identifier:2,autoplay:false) }
        await Task.yield()
        let finished=expectation(description:"latest deck completes")
        let last=Task { @MainActor in
            let ok=await deck.load(urls[2],identifier:3,autoplay:false)
            XCTAssertTrue(ok,"Latest deck should decode and settle")
            XCTAssertEqual(deck.itemIdentifier,3)
            XCTAssertEqual(deck.sourceURL,urls[2])
            XCTAssertEqual(deck.state,.paused)
            finished.fulfill()
        }
        await fulfillment(of:[finished],timeout:15)
        deck.clear(retireForReplacement:true)
        _=await last.value
        let first=await one.value,second=await two.value
        XCTAssertFalse(first);XCTAssertFalse(second)
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testBackgroundFlushCompletesWithoutBlockingMainActor() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("resume.json")
        let track=Track(localID:1,relativePath:"silent.wav",title:"Fixture",artists:[],albumName:"",seconds:2)
        PlaybackStateStorage.saveResume(.init(track:track,progress:1.25,savedAt:Date()),to:url,asynchronous:true)
        let completion=expectation(description:"async flush finishes")
        PlaybackStateStorage.flushAsync {
            XCTAssertFalse(Thread.isMainThread)
            completion.fulfill()
        }
        await fulfillment(of:[completion],timeout:5)
        XCTAssertEqual(try JSONDecoder().decode(LocalResumeCheckpoint.self,from:Data(contentsOf:url)).progress,1.25)
    }

    func testStorageTimestampAloneDoesNotInvalidateRows() {
        var before=StorageUsageSnapshot()
        var after=before
        after.measuredAt=before.measuredAt.addingTimeInterval(25)
        XCTAssertTrue(before.hasSamePresentation(as:after))
        after.additionalCacheBytes=12
        XCTAssertFalse(before.hasSamePresentation(as:after))
        before.additionalCacheBytes=12
        XCTAssertTrue(before.hasSamePresentation(as:after))
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testSceneGateRejectsStaleMotionWithoutChangingNewCue() {
        let gate=AppPageMotionLifecycleGate()
        let original=Date(timeIntervalSinceReferenceDate:100)
        XCTAssertTrue(gate.accepts(original))
        gate.block(at:original.addingTimeInterval(1))
        XCTAssertFalse(gate.accepts(original))
        XCTAssertFalse(gate.accepts(original.addingTimeInterval(1)))
        gate.block(at:original)
        XCTAssertFalse(gate.accepts(original.addingTimeInterval(0.5)))
        XCTAssertTrue(gate.accepts(original.addingTimeInterval(1.001)))
        for i in 2...100 {
            let time=original.addingTimeInterval(Double(i))
            gate.block(at:time)
            XCTAssertFalse(gate.accepts(time))
            XCTAssertTrue(gate.accepts(time.addingTimeInterval(0.001)))
        }
    }
}

extension LocalPlaybackAdmissionTests {
    @available(iOS 17, *)
    @MainActor func testNativeCoverTrajectoryKeepsOriginalPoseAndRapidRetarget() {
        let date=Date(timeIntervalSinceReferenceDate:100)
        for age in [0.0,0.02,0.07,0.15] {
            for delay in [0.06,0.12,0.24,0.44] {
                guard let timing=AppTabMotionTiming.elementWindow(age:age,nominalDelay:delay) else{continue}
                let plan=AppPageElementRun(date:date,delay:timing.delay,remaining:timing.remaining,entering:false)
                for start in [AppPageElementPose(),AppPageElementPose(scale:0.97,y:2),AppPageElementPose(scale:1.025,y:-2)] {
                    let curve=AppPageCompiledCurve(kind:.card,run:plan,from:start)
                    let scale=AppPageCaptionLayerTrack(curve:curve,component:{$0.scale})
                    let vertical=AppPageCaptionLayerTrack(curve:curve,component:{$0.y})
                    XCTAssertEqual(scale.values.first!,start.scale,accuracy:0.00001)
                    XCTAssertEqual(vertical.values.first!,start.y,accuracy:0.00001)
                    XCTAssertEqual(scale.values.last!,1,accuracy:0.00001)
                    XCTAssertEqual(vertical.values.last!,0,accuracy:0.00001)
                    XCTAssertEqual(scale.values.count,6)
                    XCTAssertEqual(scale.timing.count,5)
                    for i in 0..<scale.keyTimes.count {
                        XCTAssertEqual(scale.values[i],curve.value(scale.keyTimes[i]).scale,accuracy:0.00001)
                        XCTAssertEqual(vertical.values[i],curve.value(vertical.keyTimes[i]).y,accuracy:0.00001)
                    }
                }
            }
        }
    }

    @MainActor func testFirstForegroundLyricClockUsesCurrentMediaPosition() {
        let cursor=LyricsCursor()
        cursor.synchronize(lyrics:nil,at:2,playing:false,duration:100)
        XCTAssertEqual(cursor.visualPlaybackTime,cursor.playbackTime,accuracy:0.00001)
        cursor.synchronize(lyrics:nil,at:37,playing:false,duration:100)
        XCTAssertEqual(cursor.visualPlaybackTime,cursor.playbackTime,accuracy:0.00001)
        XCTAssertEqual(cursor.visualPlaybackTime,37,accuracy:0.01)
    }
}

extension LocalPlaybackAdmissionTests {
    func testPreviewAlbumPairKeepsSharedSquareAndMetadataBaseline() {
        for width:CGFloat in [280,320,375,390,430,768,1024] {
            for (left,right):(CGFloat,CGFloat) in [(20,20),(20,40),(42,19),(0,0),(38,0),(0,38),(50,73)] {
                let metadata:[CGFloat]=left==0 && right==0 ? [0,0]:[20,25]
                let result=PreviewAlbumPairMetrics.resolve(width:width,gutter:16,lineSpacing:8,
                    titleHeights:[left,right],metadataHeights:metadata)
                XCTAssertEqual(result.side*2+16,width,accuracy:0.0001)
                let titleHeight=max(left,right)
                if titleHeight==0 {
                    XCTAssertEqual(result.height,result.side,accuracy:0.0001)
                } else {
                    XCTAssertEqual(result.titleTop,result.side+8,accuracy:0.0001)
                    XCTAssertEqual(result.metadataTop,result.side+8+titleHeight+8,accuracy:0.0001)
                    XCTAssertEqual(result.height,result.metadataTop+25,accuracy:0.0001)
                    let reversed=PreviewAlbumPairMetrics.resolve(width:width,gutter:16,lineSpacing:8,
                        titleHeights:[right,left],metadataHeights:Array(metadata.reversed()))
                    XCTAssertEqual(result,reversed)
                }
            }
        }
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testHomeBadgePresentationCoversIndependentStates() {
        let stemStates:[IndependentAlignmentProgressSlots.Stem] = [
            .hidden,.saved,.generating(.preparing),.generating(.segments(5,12)),
            .generating(.verifying),.generating(.finished(true)),.generating(.finished(false))
        ]
        let lyrics:[MusicModelAlignmentDisplay.State] = [
            .hidden,.queued,.running(3,10),.paused(3,10),.partial(8,10),
            .aligned,.fullyAligned,.interrupted,.failed
        ]
        for stem in stemStates {
            let result=HomeAlignmentBadgePresentation.stem(stem)
            switch stem {
            case .hidden:XCTAssertEqual(result.kind,.hidden)
            case .saved:XCTAssertEqual(result.kind,.singing)
            case .generating:XCTAssertEqual(result.kind,.progress)
            }
            for lyric in lyrics {
                let other=HomeAlignmentBadgePresentation.lyrics(lyric)
                XCTAssertEqual(HomeAlignmentBadgePresentation.stem(stem),result)
                switch lyric {
                case .hidden,.interrupted,.failed:XCTAssertEqual(other.kind,.hidden)
                case .queued:XCTAssertEqual(other.kind,.queued)
                case .running:XCTAssertEqual(other.kind,.progress);XCTAssertTrue(other.animates)
                case .paused:XCTAssertEqual(other.kind,.progress);XCTAssertFalse(other.animates)
                case .partial,.aligned:XCTAssertEqual(other.kind,.breathing);XCTAssertFalse(other.completeGreen)
                case .fullyAligned:XCTAssertEqual(other.kind,.breathing);XCTAssertTrue(other.completeGreen)
                }
            }
        }
    }

    @available(iOS 17,*)
    @MainActor func testHomeNativeBadgeSlotsRemainFixedAcrossPulseRetargetAndProgress() {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:840))
        let vc=UIViewController()
        window.rootViewController=vc
        window.isHidden=false
        defer {window.isHidden=true}
        vc.view.frame=window.bounds
        let kinds:[NativeAlignmentSlotKind]=[.singing,.breathing,.progress,.queued,.hidden]
        var progress=MusicAlignmentProgressMotion()
        progress.move(to:0.6,at:Date().timeIntervalSinceReferenceDate,duration:1)
        // Twenty real native slot hosts representing ten separate songs,
        // with independent left/right status states and shared visual cues.
        var hosts:[NativeAlignmentSlotHost]=[]
        for row in 0..<10 {
            for column in 0..<2 {
                let host=NativeAlignmentSlotHost(frame:CGRect(x:220+column*27,y:50+row*28,width:20,height:20))
                vc.view.addSubview(host)
                let kind=kinds[(row*2+column)%kinds.count]
                host.update(kind:kind,color:column==0 ? .systemGreen:.systemPurple,
                    progress:progress,active:true,phase:0.32)
                host.layoutIfNeeded()
                hosts.append(host)
            }
        }
        let originalFrames=hosts.map(\.frame)
        let t=ProcessInfo.processInfo.systemUptime
        var cue=AppPageElementCue(date:Date(),entering:false,songTap:true,viewport:window.bounds)
        cue.batchAge=0;cue.batchUptime=t
        for (i,h) in hosts.enumerated() {
            XCTAssertNotNil(h.window)
            h.pulse(cue,uptime:t,offset:i%2==0 ? 0.18:0.34)
            XCTAssertEqual(h.frame,originalFrames[i])
            XCTAssertEqual(h.linkedLayer.bounds.size,CGSize(width:20,height:20))
            XCTAssertEqual(h.linkedLayer.position,CGPoint(x:10,y:10))
            if h.kind == .hidden {XCTAssertNil(h.linkedLayer.animation(forKey:"music.caption"))}
            else {XCTAssertNotNil(h.linkedLayer.animation(forKey:"music.caption"))}
            if let payload=h.payload {
                XCTAssertEqual(payload.frame.midX,10,accuracy:0.001)
                XCTAssertEqual(payload.frame.midY,10,accuracy:0.001)
                if h.kind == .singing || h.kind == .breathing {
                    XCTAssertTrue(payload.layer.sublayers?.contains{!($0.animationKeys() ?? []).isEmpty} == true,
                                  "Internal breathing tracks must remain on child layers")
                }
            }
        }
        // Retarget each visible badge from its own current pose; color/progress
        // updates must not rebuild its payload, alter the slot, or cancel the
        // separate compositor tracks.
        let next=ProcessInfo.processInfo.systemUptime
        var later=AppPageElementCue(date:cue.date.addingTimeInterval(0.05),entering:false,songTap:true,viewport:window.bounds)
        later.batchAge=0;later.batchUptime=next
        progress.move(to:0.8,at:Date().timeIntervalSinceReferenceDate,duration:0.25)
        for (i,h) in hosts.enumerated() {
            let old=h.payload
            h.pulse(later,uptime:next,offset:i%2==0 ? 0.18:0.34)
            h.update(kind:h.kind,color:.systemRed,progress:progress,active:h.kind != .progress,phase:0.36)
            h.layoutIfNeeded()
            XCTAssertTrue(old === h.payload)
            XCTAssertEqual(h.frame,originalFrames[i])
            if h.kind != .hidden {XCTAssertNotNil(h.linkedLayer.animation(forKey:"music.caption"))}
            if h.kind == .progress,let p=h.payload as? NativeAlignmentProgressHost {
                XCTAssertNil(p.foregroundRing.animation(forKey:"music.strokeEnd"))
                XCTAssertNotNil(h.linkedLayer.animation(forKey:"music.caption"),"Pause inner progress, not outer linkage")
            }
        }
        // Completion replaces the child only; the linked outer animation
        // and row geometry must survive the transition.
        if let h=hosts.first(where:{$0.kind == .progress}) {
            let original=h.frame
            h.update(kind:.breathing,color:.systemGreen,progress:progress,active:true,phase:0.4)
            XCTAssertTrue(h.payload is NativeAlignmentRingHost)
            XCTAssertEqual(h.frame,original)
            XCTAssertNotNil(h.linkedLayer.animation(forKey:"music.caption"))
        }
        for h in hosts {h.stopLinked();h.stopPayload();h.removeFromSuperview()}
    }
}

extension LocalPlaybackAdmissionTests {
    func testPlaybackDeviceFirstFrameUsesOneActualRoutePresentation() {
        let airpods=PlaybackDevicePresentation.make(outputs:[(.bluetoothA2DP,"AirPods Pro")],
            deviceName:"iPhone",isPad:false,pageIcons:true,symbolExists:{$0=="airpodspro"})
        XCTAssertEqual(airpods,.init(name:"AirPods Pro",symbol:"airpodspro"))
        let speaker=PlaybackDevicePresentation.make(outputs:[(.builtInSpeaker,"Speaker")],
            deviceName:"iPhone",isPad:false,pageIcons:true,symbolExists:{_ in true})
        XCTAssertEqual(speaker,.init(name:"iPhone",symbol:"iphone"))
        let tv=PlaybackDevicePresentation.make(outputs:[(.airPlay,"Apple TV"),(.airPlay,"Apple TV")],
            deviceName:"iPhone",isPad:false,pageIcons:true,symbolExists:{$0=="appletv"})
        XCTAssertEqual(tv,.init(name:"Apple TV",symbol:"appletv"))
        // Different route strings cannot affect any of the reserved footer slots.
        for width:CGFloat in [260,320,356,428,520] {
            let slots=PortraitLyricsUtilitySlots(width:width,gap:8,hasMicSlot:true,hasAnnotationSlot:true)
            let reference=[slots.micX(deviceWidth:44),slots.annotationX(deviceWidth:44),slots.lyricsX]
            for deviceWidth in stride(from:CGFloat(44),through:slots.deviceMaxWidth,by:2) {
                XCTAssertEqual([slots.micX(deviceWidth:deviceWidth),slots.annotationX(deviceWidth:deviceWidth),slots.lyricsX],reference)
                XCTAssertGreaterThanOrEqual(reference[1]-reference[0],44)
                XCTAssertGreaterThanOrEqual(reference[2]-reference[1],44)
            }
        }
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testSingingGlyphNativeLayersRemainStableDuringRepeatedPulses() {
        let host=MusicSingNativeGlyphHost()
        host.frame=CGRect(x:20,y:30,width:38,height:38)
        host.layoutIfNeeded()
        host.update(tap:0,hasVocal:true,opening:false,available:true,reduced:false)
        let layers=host.layer.sublayers!.filter{$0.name?.hasPrefix("sing.") == true}
        XCTAssertEqual(layers.count,3)
        let poses=layers.map{$0.position}
        let bounds=layers.map{$0.bounds}
        XCTAssertTrue(layers.allSatisfy{$0.animation(forKey:"sing.move")==nil})
        for turn in 1...20 {
            host.update(tap:UInt(turn),hasVocal:true,opening:turn%2 != 0,available:true,reduced:false)
            XCTAssertTrue(layers.allSatisfy{$0.animation(forKey:"sing.move") is CAKeyframeAnimation})
            host.layoutIfNeeded()
            XCTAssertEqual(layers.map{$0.position},poses)
            XCTAssertEqual(layers.map{$0.bounds},bounds)
        }
        host.update(tap:20,hasVocal:false,opening:false,available:true,reduced:false)
        XCTAssertTrue(layers.allSatisfy{$0.animation(forKey:"sing.move") != nil})
        host.update(tap:21,hasVocal:false,opening:false,available:true,reduced:true)
        XCTAssertTrue(layers.allSatisfy{$0.animation(forKey:"sing.move")==nil})
        XCTAssertEqual(host.frame,CGRect(x:20,y:30,width:38,height:38))
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testFluidNeutralArtworkUsesNonBlackRealMetalBlend() async throws {
        let renderer=await ArtworkFlowRenderer.prepared()
        guard renderer.isAvailable,let device=renderer.device else {throw XCTSkip("Metal unavailable")}
        let original=UIGraphicsImageRenderer(size:CGSize(width:64,height:64)).image {r in
            r.cgContext.setFillColor(UIColor(red:0.48,green:0.36,blue:0.66,alpha:1).cgColor)
            r.cgContext.fill(CGRect(x:0,y:0,width:64,height:64))
        }
        let neutral=try XCTUnwrap(FluidBackgroundNativeView.neutralArtwork?.cgImage)
        let a=try XCTUnwrap(ArtworkFlowPreparation.texture(try XCTUnwrap(original.cgImage),renderer:renderer))
        let b=try XCTUnwrap(ArtworkFlowPreparation.texture(neutral,renderer:renderer))
        let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:32,height:64,mipmapped:false)
        descriptor.storageMode = .shared;descriptor.usage = [.renderTarget]
        let output=try XCTUnwrap(device.makeTexture(descriptor:descriptor))
        for step in 0...12 {
            let blend=Float(step)/12
            let uniforms=ArtworkFlowRenderer.Uniforms(size:SIMD2<Float>(32,64),time:1.3,darkness:0,
                                                        blend:blend,contrast:0)
            let completion=DispatchSemaphore(value:0)
            let cmd=try XCTUnwrap(renderer.render(target:output,current:b,previous:a,uniforms:uniforms,onCompleted:{completion.signal()}))
            cmd.waitUntilCompleted()
            XCTAssertEqual(completion.wait(timeout:.now()+2),.success)
            XCTAssertEqual(cmd.status,.completed)
            var pixels=[UInt8](repeating:0,count:32*64*4)
            output.getBytes(&pixels,bytesPerRow:32*4,from:MTLRegionMake2D(0,0,32,64),mipmapLevel:0)
            for i in stride(from:0,to:pixels.count,by:4) {
                XCTAssertGreaterThan(max(pixels[i],max(pixels[i+1],pixels[i+2])),8)
                XCTAssertEqual(pixels[i+3],255)
            }
        }
    }
}


// Genuine provider/original word timestamp admission — separate from saved
// model proof, display estimates and standalone Kim capability.
extension LocalPlaybackAdmissionTests {
    private func authoredResponse(lrc: String? = nil, yrc: String? = nil,
                                  translated: String? = nil, pure: Bool = false) -> LyricResponse {
        .init(lrc: lrc.map { .init(lyric: $0) }, tlyric: nil, romalrc: nil,
              yrc: yrc.map { .init(lyric: $0) }, ytlrc: translated.map { .init(lyric: $0) },
              yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil,
              pureMusic: pure)
    }

    func testAuthoredTimingRequiresEveryOriginalLineAndRealWordMarkers() {
        let a = "[0,1200](0,600,0)Synthetic (600,600,0)test"
        let b = "[4000,1500](4000,500,0)測(4500,500,0)試(5000,500,0)詞"
        let c = "[8000,1400](8000,700,0)별 (8700,700,0)노래"
        let ordinary = "[00:00.00]Synthetic test\n[00:04.00]測試詞\n[00:08.00]별 노래"
        let full = authoredResponse(lrc: ordinary, yrc: [a,b,c].joined(separator: "\n"))
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: full))
        XCTAssertTrue(LyricsParser.parse(full).hasCompleteAuthoredWordTiming)
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: authoredResponse(yrc: a)))
        XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response: authoredResponse()))
        for response in [
            authoredResponse(lrc: ordinary),
            authoredResponse(lrc: ordinary, translated: [a,b,c].joined(separator: "\n")),
            authoredResponse(lrc: ordinary, yrc: [a,b].joined(separator: "\n")),
            authoredResponse(lrc: ordinary, yrc: [a,b,"[8000,1400]별 노래"].joined(separator: "\n")),
            authoredResponse(yrc: "[0,1200](0,1200,0)Synthetic test"),
            authoredResponse(yrc: "[0,1200](0,600,0)Synthetic (0,600,0)test"),
            authoredResponse(yrc: "[0,1200](0,0,0)Synthetic (600,600,0)test"),
            authoredResponse(yrc: "[0,1200]Untimed (0,600,0)Synthetic (600,600,0)test"),
            authoredResponse(lrc: ordinary, yrc: [a,b,c].joined(separator:"\n"), pure: true)
        ] {
            XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response: response))
            XCTAssertFalse(LyricsParser.parse(response).hasCompleteAuthoredWordTiming)
        }
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: authoredResponse(yrc: "[0,500](0,500,0)Hello")))
        let enhanced = authoredResponse(lrc: "[00:00.00]<00:00.00>Synthetic <00:00.60>test<00:01.20>\n[00:04.00]<00:04.00>測<00:04.50>試<00:05.00>詞<00:05.50>")
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: enhanced))
        XCTAssertTrue(LyricsParser.parse(enhanced).hasCompleteAuthoredWordTiming)
        let partial = LyricsParser.parse(authoredResponse(lrc: ordinary, yrc: a))
        XCTAssertEqual(partial.timeline?.count,1)
        XCTAssertEqual(partial.vocalTimingTimeline?.count,3)
        XCTAssertFalse(partial.hasCompleteAuthoredWordTiming)
        let repeated = authoredResponse(lrc: "[00:00.00]Synthetic test\n[00:03.00]Synthetic test", yrc: a)
        XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response: repeated))
        let estimated = TimedLyricLine(time: 0, duration: 1, text: "Synthetic test",
            syllables: [.init(text:"Synthetic ",startTime:0,endTime:0.5),.init(text:"test",startTime:0.5,endTime:1)])
        XCTAssertFalse(MusicAuthoredLyricCoverage.fullyTimed(estimated))
    }

    @MainActor func testAuthoredTimingGreenBadgeDoesNotForgeModelResultOrChangeStemAvailability() {
        let display = MusicModelAlignmentDisplay()
        let key = MusicAlignmentTrackKey(localTrack())
        let other = MusicAlignmentTrackKey(Track(localID:2,relativePath:"other.wav",title:"Other",
            artists:[],albumName:"",seconds:1))
        XCTAssertEqual(display.authoredStatus(for:key),.checking)
        display.set(.partial(3, 5),for:key)
        let raw = display.state(for:key)
        display.setAuthoredStatus(.complete,for:key)
        XCTAssertEqual(display.state(for:key),raw)
        XCTAssertEqual(display.badgeState(for:key),.fullyAligned)
        XCTAssertTrue(HomeAlignmentBadgePresentation.lyrics(display.badgeState(for:key)).completeGreen)
        XCTAssertEqual(display.badgeState(for:other),.hidden)
        for coverage in [MusicModelAlignmentDisplay.AuthoredCoverage.complete,.incomplete,.checking] {
            display.setAuthoredStatus(coverage,for:key)
            XCTAssertEqual(display.stemMenuAction(for:key,canGenerate:true),.generate)
            display.setStemStage(.segments(2,5),for:key)
            XCTAssertEqual(display.stemMenuAction(for:key,canGenerate:true),.pause)
            display.setStemStage(nil,for:key)
        }
        XCTAssertEqual(display.badgeState(for:key),raw)
        XCTAssertFalse(HomeAlignmentBadgePresentation.lyrics(display.badgeState(for:key)).completeGreen)
    }
}

extension LocalPlaybackAdmissionTests {
    private func isolatedVocalFixture(_ bursts: [(start: Double, end: Double, frequency: Double)]) -> [Float] {
        let rate = MusicSingingPCM.rate
        let frames = Int(1.3 * rate)
        var stereo = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let time = Double(frame) / rate
            guard let burst = bursts.first(where: { time >= $0.start && time < $0.end }) else { continue }
            let fade = min(1, (time - burst.start) / 0.01, (burst.end - time) / 0.01)
            let sample = Float(sin(2 * Double.pi * burst.frequency * time) * fade * 0.20)
            stereo[frame * 2] = sample
            stereo[frame * 2 + 1] = sample
        }
        return stereo
    }

    /// Minimal finalized Float32 LE stereo CAF, in the exact production stem
    /// format. Fixtures are silence and invented test bursts, not recordings.
    private func writeIsolatedVocalFixture(_ samples: [Float], to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var bytes = value.bigEndian
            withUnsafeBytes(of: &bytes) { data.append(contentsOf: $0) }
        }
        append(UInt32(0x63616666)) // caff
        append(UInt16(1)); append(UInt16(0))
        append(UInt32(0x64657363)); append(UInt64(32))
        append(MusicSingingPCM.rate.bitPattern)
        append(UInt32(0x6c70636d)); append(UInt32(3)); append(UInt32(8))
        append(UInt32(1)); append(UInt32(2)); append(UInt32(32))
        append(UInt32(0x64617461)); append(UInt64(samples.count * 4 + 4))
        append(UInt32(0))
        for sample in samples {
            var value = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    func testVocalPointSourcePriorityNeverFallsBackFromAValidatedStem() {
        for ready in [false, true] {
            XCTAssertEqual(MusicVocalPointSource.resolve(timedClock: true, hasIsolatedStem: true, analysisReady: ready), .authored)
            XCTAssertEqual(MusicVocalPointSource.resolve(timedClock: true, hasIsolatedStem: false, analysisReady: ready), .authored)
            XCTAssertEqual(MusicVocalPointSource.resolve(timedClock: false, hasIsolatedStem: false, analysisReady: ready), .mixed)
        }
        XCTAssertEqual(MusicVocalPointSource.resolve(timedClock: false, hasIsolatedStem: true, analysisReady: false), .waitingForIsolated)
        XCTAssertEqual(MusicVocalPointSource.resolve(timedClock: false, hasIsolatedStem: true, analysisReady: true), .isolated)
    }

    func testIsolatedVocalPCMUsesVocalStemNotAccompaniment() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vocal = dir.appendingPathComponent("vocal.caf")
        let accompaniment = dir.appendingPathComponent("accompaniment.caf")
        let backing = isolatedVocalFixture([(0.03, 1.2, 440)])
        let silence = [Float](repeating: 0, count: backing.count)
        try writeIsolatedVocalFixture(backing, to: accompaniment)
        try writeIsolatedVocalFixture(silence, to: vocal)
        let silentPair = try XCTUnwrap(MusicSingingPCM(vocal: vocal, accompaniment: accompaniment, frames: Int64(silence.count / 2)))
        let silent = try XCTUnwrap(MusicIsolatedVocalAnalysis.analyze(silentPair))
        XCTAssertTrue(silent.points.isEmpty)
        XCTAssertTrue(silent.features.allSatisfy { $0.level == 0 && $0.pitch == nil })

        // A separately mapped file avoids mutating a stem while the first
        // verified pair remains alive.
        let voiceBursts = dir.appendingPathComponent("voice-bursts.caf")
        let source = isolatedVocalFixture([(0.12, 0.35, 220), (0.58, 0.8, 330)])
        try writeIsolatedVocalFixture(source, to: voiceBursts)
        let pair = try XCTUnwrap(MusicSingingPCM(vocal: voiceBursts, accompaniment: accompaniment, frames: Int64(source.count / 2)))
        let result = try XCTUnwrap(MusicIsolatedVocalAnalysis.analyze(pair))
        XCTAssertEqual(result.points.count, 2)
        XCTAssertTrue((0.12...0.18).contains(result.points[0].time))
        XCTAssertTrue((0.58...0.64).contains(result.points[1].time))
        XCTAssertEqual(try XCTUnwrap(result.feature(at: 0.25).pitch), 220, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(result.feature(at: 0.70).pitch), 330, accuracy: 5)
        XCTAssertNil(result.feature(at: 0.48).pitch)
        XCTAssertGreaterThan(result.points[1].strength, result.points[0].strength)
    }

    func testIsolatedVocalClockDoesNotReplaySeekOrClaimLyricAlignment() throws {
        let analysis = MusicIsolatedVocalAnalysis(features: [],
            points: [.init(time: 0.10, strength: 0.4, gain: 1),
                     .init(time: 0.20, strength: 0.5, gain: 0.9),
                     .init(time: 1.20, strength: 0.5, gain: 1)],
            interval: 0.012, duration: 1.5)
        var cursor = MusicIsolatedVocalPointCursor()
        let initial = try XCTUnwrap(cursor.advance(analysis, media: .init(time: 0.09, rate: 1), stamp: 10, now: 10))
        XCTAssertEqual(initial.stamp, 10.01, accuracy: 0.0001)
        XCTAssertTrue(initial.authored) // vocal hardware layer, not a lyric result
        XCTAssertFalse(initial.allowsLyricDouble)
        XCTAssertFalse(initial.modelAligned)
        XCTAssertNil(cursor.advance(analysis, media: .init(time: 0.09, rate: 1), stamp: 10, now: 10))

        // Forward seek must not replay the skipped 0.20 point.
        let seek = try XCTUnwrap(cursor.advance(analysis, media: .init(time: 1.19, rate: 1), stamp: 10.03, now: 10.03))
        XCTAssertEqual(seek.stamp, 10.04, accuracy: 0.0001)
        XCTAssertNil(cursor.advance(analysis, media: nil, stamp: 10.05, now: 10.05))
        // A backward seek and a rate change produce a fresh real projection.
        let resumed = try XCTUnwrap(cursor.advance(analysis, media: .init(time: 0.18, rate: 2), stamp: 11, now: 11))
        XCTAssertEqual(resumed.stamp, 11.01, accuracy: 0.0001)
        cursor.reset()
        // Analysis finished after this point would have played. Do not
        // spend it retroactively even if it is still in the PCM queue.
        XCTAssertNil(cursor.advance(analysis, media: .init(time: 0.09, rate: 1), stamp: 12, now: 12.02, notBefore: 12.02))

        var lyric = MusicLyricHapticCursor()
        _ = lyric.replace([.init(start: 4, end: 5)], offset: 0.25)
        lyric.align(.init(time: 2, rate: 1), newestPCM: 50, now: 50)
        XCTAssertEqual(try XCTUnwrap(lyric.recordingMedia(at: 50.02)).time, 2.02, accuracy: 0.0001)
        // The isolated clock ignores the lyric display offset.
        XCTAssertNil(lyric.recordingMedia(at: .nan))
    }
}

extension LocalPlaybackAdmissionTests {
    /// Invented oscillator fixtures, not song recordings: continuously
    /// integrate phase so a pitch jump itself does not introduce a click.
    private func isolatedPronunciationFixture(_ envelope: (Double) -> (amplitude: Double, frequency: Double))
        throws -> MusicIsolatedVocalAnalysis {
        let rate = MusicSingingPCM.rate
        let frames = Int(1.3 * rate)
        var stereo = [Float](repeating: 0, count: frames * 2)
        var phase = 0.0
        for frame in 0..<frames {
            let time = Double(frame) / rate
            let sample = envelope(time)
            phase += 2 * Double.pi * sample.frequency / rate
            let value = Float(sample.amplitude * sin(phase))
            stereo[frame * 2] = value
            stereo[frame * 2 + 1] = value
        }
        return try XCTUnwrap(stereo.withUnsafeBufferPointer {
            MusicIsolatedVocalAnalysis.analyzeInterleavedStereo($0.baseAddress!, frames: frames, rate: rate)
        })
    }

    func testIsolatedHeldPronunciationGlideVibratoAndMelismaMakeOneTap() throws {
        let result = try isolatedPronunciationFixture { time in
            guard (0.12..<1.18).contains(time) else { return (0, 220) }
            let elapsed = time - 0.12
            let pitch = 220 + 18 * sin(2 * Double.pi * 6 * elapsed)
                + max(0, min(1, (elapsed - 0.24) / 0.08)) * 140
                - max(0, min(1, (elapsed - 0.54) / 0.08)) * 100
            let amplitude = 0.2 * min(1, elapsed / 0.01, (1.18 - time) / 0.01)
                * (1 + 0.15 * sin(2 * Double.pi * 5 * elapsed))
            return (amplitude, pitch)
        }
        XCTAssertEqual(result.points.count, 1)
        XCTAssertTrue((0.12...0.18).contains(try XCTUnwrap(result.points.first).time))
        let earlyPitch = try XCTUnwrap(result.feature(at: 0.23).pitch)
        let laterPitch = try XCTUnwrap(result.feature(at: 0.55).pitch)
        XCTAssertGreaterThan(laterPitch, earlyPitch + 80)
    }

    func testIsolatedRepeatedSamePitchPronunciationsRearmOnIndependentAttacks() throws {
        let silenceGap = try isolatedPronunciationFixture { time in
            if (0.12..<0.35).contains(time) {
                return (0.2 * min(1, (time - 0.12) / 0.01, (0.35 - time) / 0.01), 220)
            }
            if (0.41..<0.82).contains(time) {
                return (0.2 * min(1, (time - 0.41) / 0.01, (0.82 - time) / 0.01), 220)
            }
            return (0, 220)
        }
        let nonSilentValley = try isolatedPronunciationFixture { time in
            guard (0.12..<0.85).contains(time) else { return (0, 220) }
            let amplitude = (0.40..<0.46).contains(time) ? 0.027 : 0.2
            return (amplitude * min(1, (time - 0.12) / 0.01, (0.85 - time) / 0.01), 220)
        }
        for (result, second) in [(silenceGap, 0.41), (nonSilentValley, 0.46)] {
            guard result.points.count == 2 else { XCTFail("expected exactly two independent attacks, got \(result.points.count)"); return }
            XCTAssertTrue((0.12...0.18).contains(result.points[0].time))
            XCTAssertTrue((second...(second + 0.06)).contains(result.points[1].time))
        }
    }

    func testIsolatedPronunciationSilenceNeverSpendsPitchPoints() throws {
        let result = try isolatedPronunciationFixture { _ in (0, 330) }
        XCTAssertTrue(result.points.isEmpty)
        XCTAssertTrue(result.features.allSatisfy { $0.level == 0 && $0.pitch == nil })
    }
}


extension LocalPlaybackAdmissionTests {
    func testLineBudgetCapsMixedFallbackAndRespectsReservedAnchors() {
        var gate=MusicLyricFallbackQuota()
        XCTAssertTrue(gate.claim(row:0,start:0,end:4,quota:4,reserved:1,media:0.08))
        XCTAssertTrue(gate.claim(row:0,start:0,end:4,quota:4,reserved:1,media:0.16))
        XCTAssertTrue(gate.claim(row:0,start:0,end:4,quota:4,reserved:1,media:0.65))
        XCTAssertFalse(gate.claim(row:0,start:0,end:4,quota:4,reserved:1,media:1.20))
        XCTAssertFalse(gate.claim(row:0,start:0,end:4,quota:4,reserved:1,media:3.80))
        XCTAssertFalse(gate.claim(row:1,start:4,end:8,quota:4,reserved:0,media:3.99))
        XCTAssertTrue(gate.claim(row:1,start:4,end:8,quota:4,reserved:0,media:4.02))
        gate.reset()
        XCTAssertTrue(gate.claim(row:1,start:4,end:8,quota:4,reserved:0,media:7.80))
        XCTAssertFalse(gate.claim(row:1,start:4,end:8,quota:4,reserved:0,media:7.88))
        XCTAssertFalse(gate.claim(row:1,start:4,end:8,quota:4,reserved:4,media:7.90))
    }
}


// A lyric row contributes one pronunciation ceiling, never an arbitrary
// sequence of stem pitches. Synthetic features only; no music or model files.
extension LocalPlaybackAdmissionTests {
    private func lyricPlanFixture(hits:[Double], duration:Double=2,
                                  pointTimes:[Double]?=nil)->MusicIsolatedVocalAnalysis {
        let interval=0.02
        var features=[MusicIsolatedVocalAnalysis.Feature](repeating:.silent,count:Int((duration/interval).rounded(.up)))
        for hit in hits {
            let i=Int((hit/interval).rounded())
            for j in i..<min(features.count,i+3) where j>=0 {
                features[j] = .init(pitch:220,level:0.045,bass:0.012,melody:0.03)
            }
        }
        return .init(features:features,points:(pointTimes ?? hits).map {
            .init(time:$0,strength:0.45,gain:1)
        },interval:interval,duration:duration)
    }

    func testLyricVocalQuotaUsesOriginalPronunciationsNotTranslationsOrPunctuation() {
        let lines=[
            TimedLyricLine(time:0,duration:1,timingKind:.lineSynchronized,text:"你我他她！",translation:"not counted words"),
            TimedLyricLine(time:1,duration:2,timingKind:.lineSynchronized,text:"你好, hello 안녕！"),
            TimedLyricLine(time:3,duration:1,timingKind:.lineSynchronized,text:"きゃ きゅ きょ"),
            TimedLyricLine(time:4,duration:1,timingKind:.lineSynchronized,text:"男：我！"),
            TimedLyricLine(time:5,duration:1,timingKind:.lineSynchronized,text:"♪ …"),
        ]
        // Primary Chinese and mixed spans use independent script routing.
        let first=MusicLyricVocalPlan.rows(lines:Array(lines.prefix(2)),duration:3,
            dictionary:["hello":["hh","eh","l","ow"]])
        XCTAssertEqual(first.map(\.quota),[4,6])
        XCTAssertEqual(first[0].end,1,accuracy:0.000001)
        let tail=MusicLyricVocalPlan.rows(lines:Array(lines.suffix(3)),duration:6)
        XCTAssertEqual(tail.map(\.quota).first,3)
        XCTAssertEqual(tail.count,2)
        let single=MusicLyricVocalPlan.rows(lines:[lines[3]],duration:5)
        XCTAssertEqual(single.first?.quota,1)
        let romanized=TimedLyricLine(time:0,duration:1,timingKind:.lineSynchronized,
            text:"我",romanization:"ignored romanization words",translation:"ignored")
        XCTAssertEqual(MusicLyricVocalPlan.rows(lines:[romanized],duration:1).first?.quota,1)
    }

    func testLyricVocalQuotaSelectsOnlyObservedAttacksAndNeverFillsSilence() {
        let row=MusicLyricVocalPlan.Row(start:0,end:2,quota:4)
        let excess=[0.12,0.30,0.48,0.66,0.84,1.02,1.20]
        let more=MusicLyricVocalPlan.constrain(rows:[row],trusted:[],analysis:lyricPlanFixture(hits:excess))
        XCTAssertEqual(more.count,4)
        XCTAssertTrue(more.allSatisfy { mark in
            excess.contains { abs(mark.start-$0)<0.021 } && !mark.modelAligned && mark.interiorOnsets.isEmpty
        })
        let exact=[0.12,0.48,0.84,1.20]
        let four=MusicLyricVocalPlan.constrain(rows:[row],trusted:[],analysis:lyricPlanFixture(hits:exact))
        XCTAssertEqual(four.count,4)
        for (mark,onset) in zip(four,exact) {XCTAssertEqual(mark.start,onset,accuracy:0.021)}
        XCTAssertEqual(MusicLyricVocalPlan.constrain(rows:[row],trusted:[],
            analysis:lyricPlanFixture(hits:[0.12,0.84])).count,2)
        let silent=lyricPlanFixture(hits:[],pointTimes:[0.12,0.30,0.48,0.66])
        let stale=[MusicLyricHapticMark(start:0.12,end:0.25,modelAligned:true)]
        XCTAssertTrue(MusicLyricVocalPlan.constrain(rows:[row],trusted:stale,analysis:silent).isEmpty)
        XCTAssertEqual(MusicLyricVocalPlan.constrain(rows:[row],trusted:stale,analysis:nil),stale)
        XCTAssertTrue(MusicLyricVocalPlan.constrain(rows:[],trusted:stale,analysis:lyricPlanFixture(hits:exact)).isEmpty)
    }

    func testLyricVocalQuotaRetainsModelAnchorsAndSuppressesDuplicatesAndHeldPitch() {
        let row=MusicLyricVocalPlan.Row(start:0,end:2,quota:4)
        let anchors=[
            MusicLyricHapticMark(start:0.12,end:0.24,interiorOnsets:[0.15,0.18],modelAligned:true),
            MusicLyricHapticMark(start:0.125,end:0.23),
            MusicLyricHapticMark(start:0.48,end:0.65),
        ]
        let marks=MusicLyricVocalPlan.constrain(rows:[row],trusted:anchors,
            analysis:lyricPlanFixture(hits:[0.12,0.48,0.84,1.20],pointTimes:[0.12,0.125,0.48,0.84,1.20]))
        XCTAssertEqual(marks.count,4)
        XCTAssertEqual(marks.filter(\.modelAligned).count,1)
        XCTAssertEqual(marks.first?.start,0.12)
        XCTAssertTrue(marks.allSatisfy{$0.interiorOnsets.isEmpty})
        XCTAssertEqual(MusicLyricVocalPlan.constrain(rows:[.init(start:0,end:2,quota:1)],
            trusted:anchors,analysis:nil).map(\.modelAligned),[true])
        let held=[MusicIsolatedVocalAnalysis.Feature](repeating:.init(pitch:220,level:0.04,bass:0.01,melody:0.03),count:100)
        let analysis=MusicIsolatedVocalAnalysis(features:held,
            points:[0.3,0.6,0.9,1.2].map{.init(time:$0,strength:0.45,gain:1)},interval:0.02,duration:2)
        let heldMarks=MusicLyricVocalPlan.constrain(rows:[row],trusted:[],analysis:analysis)
        XCTAssertEqual(heldMarks.count,1,"Pitch-only points during constant envelope are not new pronunciations")
    }
}

extension LocalPlaybackAdmissionTests {
    func testModelPrimaryAnchorsAcrossWholeSentenceOutrankEarlyInteriorEvents() {
        let row=MusicLyricVocalPlan.Row(start:0,end:4,quota:4)
        let main:[Double]=[0.10,1.1,2.1,3.1]
        let interior:[Double]=[0.21,0.32,0.43,0.54,0.65]
        let marks=main.map { MusicLyricHapticMark(start:$0,end:$0+0.09,modelAligned:true) }
            + interior.map { MusicLyricHapticMark(start:$0,end:$0+0.08,modelAligned:true,primaryAnchor:false) }
        let chosen=MusicLyricVocalPlan.constrain(rows:[row],trusted:marks,analysis:nil)
        XCTAssertEqual(chosen.map(\.start),main)
        XCTAssertTrue(chosen.allSatisfy(\.modelAligned))
        XCTAssertTrue(chosen.allSatisfy(\.primaryAnchor))
    }
}


extension LocalPlaybackAdmissionTests {
    func testAuthoredZeroWidthClosureAndGroupedTiming() {
        let a = "[0,1200](0,180,0)「(180,220,0)ま(400,0,0)っ(400,340,0)て(740,460,0)ね"
        let b = "[2000,1800](2000,700,0)少し (2700,1100,0)眠たい"
        let c = "[4000,1000](4000,1000,0)very good"
        let lrc = "[00:00.00]「まってね\n[00:02.00]少し 眠たい\n[00:04.00]very good"
        let full = authoredResponse(lrc: lrc, yrc: [a,b,c].joined(separator:"\n"))
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: full))
        XCTAssertTrue(LyricsParser.parse(full).hasCompleteAuthoredWordTiming)
        let marks = MusicLyricHapticMark.authored(in: TimedLyricParser.parseYRC(a))
        XCTAssertEqual(marks.map(\.start), [0.18,0.4,0.74])
        let enhanced = authoredResponse(lrc: "[00:00.00]<00:00.00>ま<00:00.40>っ<00:00.40>て<00:00.80>ね<00:01.20>")
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response: enhanced))
        for bad in [
            "[0,1200](0,400,0)ま(400,0,0)た(400,800,0)ね",
            "[0,1200](0,400,0)ま(400,0,0)っ(500,700,0)て",
            "[0,1200](0,400,0)ま(400,800,0)て(1200,0,0)っ",
            "[0,1200](0,400,0)あ(0,800,0)い",
            "[0,1200](0,1200,0)This is a long entire phrase",
            "[0,1200](0,1200,0)very good"
        ] {
            let response = authoredResponse(yrc:bad)
            XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response:response),bad)
            XCTAssertFalse(LyricsParser.parse(response).hasCompleteAuthoredWordTiming,bad)
        }
        XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response:authoredResponse(lrc:lrc,yrc:[a,b].joined(separator:"\n"))))
        XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response:authoredResponse(lrc:"[00:00.00]普通逐行歌词")))
    }

    func testProviderTimedPhraseReservesMultiplePronunciationsInsideItsOwnSpan() {
        let lines = TimedLyricParser.parseYRC("[0,2000](0,1000,0)你好吗(1000,1000,0)我们")
        let rows = MusicLyricVocalPlan.rows(lines: lines, duration:2)
        XCTAssertEqual(rows.map(\.quota),[3,2])
        XCTAssertEqual(rows.map(\.start),[0,1])
        XCTAssertTrue(rows[0].allowsInteriorFallback(at:0.45))
        XCTAssertFalse(rows[0].allowsInteriorFallback(at:1.45))
        let original = MusicLyricHapticMark.authored(in:lines)
        XCTAssertEqual(original.count,2)
        let evidence = lyricPlanFixture(hits:[0.12,0.35,0.65,0.85,1.12,1.45,1.65])
        let points = MusicLyricVocalPlan.constrain(rows:rows,trusted:[],analysis:evidence)
        XCTAssertEqual(points.filter{$0.start<1}.count,3)
        XCTAssertEqual(points.filter{$0.start>=1}.count,2)
        XCTAssertTrue(points.allSatisfy{!$0.modelAligned})
        let sparse = MusicLyricVocalPlan.constrain(rows:rows,trusted:[],analysis:lyricPlanFixture(hits:[0.12,1.12]))
        XCTAssertEqual(sparse.count,2)
        let modelRows = MusicLyricVocalPlan.rows(lines: lines,duration:2,allowOriginalGroups:false)
        XCTAssertEqual(modelRows.map(\.quota),[5])
        var fallback = MusicLyricFallbackQuota()
        XCTAssertTrue(fallback.claim(row:0,start:0,end:1,quota:3,reserved:1,media:0.2))
        XCTAssertTrue(fallback.claim(row:0,start:0,end:1,quota:3,reserved:1,media:0.6))
        XCTAssertFalse(fallback.claim(row:0,start:0,end:1,quota:3,reserved:1,media:0.8))
    }
}

extension LocalPlaybackAdmissionTests {
    func testDefaultLocalLyricsQQFirstAndStrictFallback() async throws {
        let track = Track(localID: -1, relativePath:"Fixture.wav", title:"Fixture",
                          artists:[.init(id:0,name:"Fixture Singer")],albumName:"",seconds:120)
        let response = authoredResponse(lrc:"[00:01.00]测试\n[00:03.00]样本")
        let hit = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            [.init(source:source,id:source.id,title:"Fixture",artists:["Fixture Singer"],
                   album:nil,duration:120,response:response)]
        }
        XCTAssertEqual(hit.source,.qqMusic)
        let fallback = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            guard source == .qqMusic || source == .netease else { return [] }
            return [.init(source:source,id:source.id,title:"Fixture",artists:["Fixture Singer"],
                          album:nil,duration:source == .qqMusic ? 130 : 120,response:response)]
        }
        XCTAssertEqual(fallback.source,.netease)
        XCTAssertEqual(LyricsSource.manualProviders.first,.qqMusic)
    }
}


extension LocalPlaybackAdmissionTests {
    func testLocalFallbackUsesGenuineOriginalGroupsBeforeNeteaseLineLyrics() async throws {
        let track = Track(localID:-1,relativePath:"Fixture.wav",title:"Fixture",
                          artists:[.init(id:0,name:"Fixture Singer")],albumName:"Album",seconds:120)
        let line = authoredResponse(lrc:"[00:01.00]测试样本\n[00:03.00]测试短句")
        let full = authoredResponse(lrc:"[00:01.00]测试样本\n[00:03.00]测试短句",
             yrc:"[1000,1000](1000,500,0)测试(1500,500,0)样本\n[3000,1000](3000,500,0)测试(3500,500,0)短句")
        let partial = authoredResponse(lrc:"[00:01.00]测试样本\n[00:03.00]测试短句",
             yrc:"[1000,1000](1000,500,0)测试(1500,500,0)样本")
        @Sendable func hits(_ source:LyricsSource,_ response:LyricResponse)->[LyricsCandidate] {
            [.init(source:source,id:source.id,title:"Fixture",artists:["Fixture Singer"],
                   album:source == .netease ? nil : "Album",duration:120,response:response)]
        }
        let preferred = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            if source == .qqMusic || source == .netease { return hits(source,line) }
            if source == .kugou { return hits(source,full) }
            return []
        }
        XCTAssertEqual(preferred.source,.qqMusic)
        let fallback = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            if source == .netease { return hits(source,line) }
            if source == .kugou { return hits(source,full) }
            if source == .bodian { return hits(source,partial) }
            return []
        }
        XCTAssertEqual(fallback.source,.kugou)
        let partialOnly = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            if source == .netease { return hits(source,line) }
            if source == .bodian { return hits(source,partial) }
            return []
        }
        XCTAssertEqual(partialOnly.source,.bodian)
        XCTAssertFalse(LyricsParser.parse(partialOnly.response).hasCompleteAuthoredWordTiming)
        let last = try await AlternativeLyricsAPI.localAutomatic(track:track) { source in
            if source == .netease || source == .lrclib { return hits(source,line) }
            return []
        }
        XCTAssertEqual(last.source,.netease)
    }
}


extension LocalPlaybackAdmissionTests {
    @MainActor func testAutomaticArtworkSourcePriorityAndDecodeFallback() async throws {
        let track = Track(localID:1,relativePath:"Fixture.wav",title:"Fixture",
                          artists:[.init(id:0,name:"Fixture Singer")],albumName:"Album",seconds:120)
        let jpeg=UIGraphicsImageRenderer(size:CGSize(width:64,height:64)).jpegData(withCompressionQuality:0.8) {
            context in UIColor.purple.setFill(); context.fill(CGRect(x:0,y:0,width:64,height:64))
        }
        let hit: @Sendable (LyricsSource)->[AlternativeLyricsAPI.AutomaticArtworkHit] = { source in
            [.init(title:"Fixture",artists:["Fixture Singer"],album:"Album",duration:120,cover:"https://example.invalid/\(source.id).jpg")]
        }
        let qq = await AlternativeLyricsAPI.automaticArtwork(for:track,requiringAlbum:true,lookup:hit,
            download:{_ in jpeg})
        XCTAssertEqual(qq?.source,.qqMusic)
        let netease = await AlternativeLyricsAPI.automaticArtwork(for:track,requiringAlbum:true,lookup:hit,
            download:{address in address.contains("qqMusic") ? Data([0x01,0x02]) : jpeg})
        XCTAssertEqual(netease?.source,.netease)
        let other = await AlternativeLyricsAPI.automaticArtwork(for:track,requiringAlbum:true,lookup:hit,
            download:{address in address.contains("bodian") ? jpeg : nil})
        XCTAssertEqual(other?.source,.bodian)
        let absent = await AlternativeLyricsAPI.automaticArtwork(for:track,requiringAlbum:true,lookup:hit,
            download:{_ in nil})
        XCTAssertNil(absent)
        let wrong = await AlternativeLyricsAPI.automaticArtwork(for:track,requiringAlbum:true,lookup:{source in
            [.init(title:"Other Song",artists:["Different Singer"],album:"Album",duration:120,cover:"https://example.invalid/\(source.id).jpg")]
        },download:{_ in jpeg})
        XCTAssertNil(wrong)
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testAutomaticPairingDisplaySerialHandoffAndStaleTicket() {
        let display=LocalAutomaticPairingDisplay()
        let a=MusicAlignmentTrackKey(localTrack())
        let b=MusicAlignmentTrackKey(Track(localID:2,relativePath:"Other.wav",title:"Other",
                          artists:[.init(id:0,name:"Fixture")],albumName:"",seconds:1))
        let c=MusicAlignmentTrackKey(Track(localID:3,relativePath:"Third.wav",title:"Third",
                          artists:[.init(id:0,name:"Fixture")],albumName:"",seconds:1))
        var first:[Bool]=[], second:[Bool]=[], untouched:[Bool]=[]
        let subscriptions=[
            display.activePublisher(for:a).sink{first.append($0)},
            display.activePublisher(for:b).sink{second.append($0)},
            display.activePublisher(for:c).sink{untouched.append($0)}]
        let ticketA=display.begin(a)
        XCTAssertTrue(display.isActive(a))
        XCTAssertFalse(display.isActive(b))
        // No artificial delay or grid-wide invalidation on handoff.
        display.finish(ticketA)
        let ticketB=display.begin(b)
        display.finish(ticketA)
        XCTAssertTrue(display.isActive(b))
        display.finish(ticketB)
        XCTAssertNil(display.activeKey)
        XCTAssertEqual(first,[false,true,false])
        XCTAssertEqual(second,[false,true,false])
        XCTAssertEqual(untouched,[false])
        let stale=display.begin(a)
        let replacement=display.begin(a)
        display.finish(stale)
        XCTAssertTrue(display.isActive(a))
        display.retire(a)
        XCTAssertNil(display.activeKey)
        display.finish(replacement)
        XCTAssertNil(display.activeKey)
        XCTAssertEqual(subscriptions.count,3)
    }

    @MainActor func testNativePairingRingLivesInsideCoverTransformAndRetintsWithoutRestart() throws {
        guard #available(iOS 18,*) else {return}
        let window=UIWindow(frame:CGRect(x:0,y:0,width:393,height:852))
        let vc=UIViewController()
        window.rootViewController=vc
        window.isHidden=false
        let host=AppPageAlbumCoverHost(frame:CGRect(x:20,y:130,width:160,height:160))
        vc.view.addSubview(host)
        host.layoutIfNeeded()
        defer {host.stop();host.stopPairing();host.removeFromSuperview();window.isHidden=true}
        host.configure(image:nil,background:.gray,border:nil,cornerRadius:22,showsNote:true,
                       pairingActive:false,pairingColor:.systemRed,reduceMotion:false)
        XCTAssertNil(host.nativePairingLayer)
        host.configure(image:nil,background:.gray,border:nil,cornerRadius:22,showsNote:true,
                       pairingActive:true,pairingColor:.systemRed,reduceMotion:false)
        let ring=try XCTUnwrap(host.nativePairingLayer)
        let spinner=try XCTUnwrap(host.nativePairingSpinner)
        XCTAssertTrue(ring.superlayer === host.nativeCoverLayer)
        XCTAssertEqual(ring.position,CGPoint(x:80,y:80))
        XCTAssertFalse(host.isUserInteractionEnabled)
        let spokes=try XCTUnwrap(spinner.sublayers?.compactMap{$0 as? CAShapeLayer})
        XCTAssertEqual(spokes.count,8)
        let pulse=try XCTUnwrap(spokes[0].animation(forKey:NativeAutomaticPairingRing.pulseKey) as? CAKeyframeAnimation)
        XCTAssertTrue(pulse.repeatCount.isInfinite)
        XCTAssertEqual(pulse.keyPath,"opacity")
        XCTAssertEqual(pulse.values?.first as? Double,pulse.values?.last as? Double)
        XCTAssertTrue((spinner.animationKeys() ?? []).isEmpty)
        for (index,spoke) in spokes.enumerated() {
            XCTAssertEqual(spoke.strokeColor,UIColor.systemRed.cgColor)
            XCTAssertNotNil(spoke.path)
            let wave=try XCTUnwrap(spoke.animation(forKey:NativeAutomaticPairingRing.pulseKey))
            XCTAssertEqual(wave.beginTime,pulse.beginTime-NativeAutomaticPairingRing.pulsePeriod*Double(index)/8,accuracy:0.001)
        }
        let time=ProcessInfo.processInfo.systemUptime
        var cue=AppPageElementCue(date:Date(),entering:false,songTap:true,viewport:window.bounds)
        cue.batchAge=0;cue.batchUptime=time
        host.pulse(cue,uptime:time)
        XCTAssertNotNil(host.nativeCoverLayer.animation(forKey:"music.caption"))
        host.configure(image:nil,background:.gray,border:.systemGreen,cornerRadius:22,showsNote:true,
                       pairingActive:true,pairingColor:.systemGreen,reduceMotion:false)
        XCTAssertTrue(host.nativePairingLayer === ring)
        XCTAssertTrue(ring.superlayer === host.nativeCoverLayer)
        XCTAssertEqual(spokes[0].animation(forKey:NativeAutomaticPairingRing.pulseKey)?.beginTime,pulse.beginTime)
        XCTAssertTrue(spokes.allSatisfy{$0.strokeColor == UIColor.systemGreen.cgColor})
        XCTAssertNotNil(host.nativeCoverLayer.animation(forKey:"music.caption"))
        XCTAssertEqual(host.frame,CGRect(x:20,y:130,width:160,height:160))
        host.configure(image:nil,background:.gray,border:nil,cornerRadius:22,showsNote:true,
                       pairingActive:false,pairingColor:.systemGreen,reduceMotion:false)
        XCTAssertEqual(ring.opacity,0)
        XCTAssertTrue(ring.superlayer === host.nativeCoverLayer,"Fade keeps the circle mounted until completion")
        host.configure(image:nil,background:.gray,border:nil,cornerRadius:22,showsNote:true,
                       pairingActive:true,pairingColor:.systemGreen,reduceMotion:false)
        XCTAssertTrue(host.nativePairingLayer === ring)
        XCTAssertEqual(ring.opacity,1)
        host.configure(image:nil,background:.gray,border:nil,cornerRadius:22,showsNote:true,
                       pairingActive:true,pairingColor:.systemGreen,reduceMotion:true)
        XCTAssertTrue(spokes.allSatisfy{$0.animation(forKey:NativeAutomaticPairingRing.pulseKey)==nil})
        XCTAssertNotNil(host.nativeCoverLayer.animation(forKey:"music.caption"))
    }

    @MainActor func testPairingRingFadeRetargetAndNativeCleanup() async throws {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:393,height:852))
        let vc=UIViewController()
        window.rootViewController=vc;window.isHidden=false
        let host=AutomaticPairingRingHost(frame:CGRect(x:20,y:130,width:160,height:160))
        vc.view.addSubview(host);host.layoutIfNeeded()
        defer{host.ring.stop();host.removeFromSuperview();window.isHidden=true}
        host.configure(active:true,tint:.systemRed,reduceMotion:false)
        let ring=try XCTUnwrap(host.ring.rootLayer)
        let spokes=host.ring.spokeLayers
        XCTAssertEqual(spokes.count,8)
        try await Task.sleep(for:.milliseconds(80))
        host.configure(active:false,tint:.systemRed,reduceMotion:false)
        host.configure(active:true,tint:.systemBlue,reduceMotion:false)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertTrue(host.ring.rootLayer === ring)
        XCTAssertTrue(spokes.allSatisfy{$0.strokeColor == UIColor.systemBlue.cgColor})
        XCTAssertEqual(ring.opacity,1)
        XCTAssertFalse(host.isUserInteractionEnabled)
        host.configure(active:false,tint:.systemBlue,reduceMotion:false)
        try await Task.sleep(for:.milliseconds(500))
        CATransaction.flush()
        XCTAssertTrue(host.ring.rootLayer === ring)
        XCTAssertTrue(ring.isHidden)
        XCTAssertEqual(ring.opacity,0)
        XCTAssertTrue((ring.animationKeys() ?? []).isEmpty)
        XCTAssertTrue((host.ring.spinningLayer?.animationKeys() ?? []).isEmpty)
        XCTAssertTrue(host.ring.spokeLayers.allSatisfy{($0.animationKeys() ?? []).isEmpty})
        XCTAssertEqual((host.layer.sublayers ?? []).filter { $0 === ring }.count,1)
        // Reactivation reuses the exact stopped child, without reallocating
        // invisible sublayers or restarting unrelated cover motion.
        host.configure(active:true,tint:.systemGreen,reduceMotion:false)
        XCTAssertTrue(host.ring.rootLayer === ring)
        XCTAssertFalse(ring.isHidden)
        XCTAssertEqual((host.layer.sublayers ?? []).filter { $0 === ring }.count,1)
    }
}

extension LocalPlaybackAdmissionTests {
    @MainActor func testPairingImmediateCompletionDoesNotFlashFinalOpacity() throws {
        let parent=CALayer()
        parent.bounds=CGRect(x:0,y:0,width:160,height:160)
        let ring=NativeAutomaticPairingRing()
        defer{ring.stop()}
        ring.update(active:true,tint:.systemRed,reduceMotion:false,parent:parent,bounds:parent.bounds,attached:true)
        let root=try XCTUnwrap(ring.rootLayer)
        ring.update(active:false,tint:.systemRed,reduceMotion:false,parent:parent,bounds:parent.bounds,attached:true)
        let group=try XCTUnwrap(root.animation(forKey:NativeAutomaticPairingRing.visibilityKey) as? CAAnimationGroup)
        let fade=try XCTUnwrap(group.animations?.compactMap{$0 as? CABasicAnimation}.first{$0.keyPath=="opacity"})
        let from=try XCTUnwrap(fade.fromValue as? NSNumber).doubleValue
        XCTAssertLessThan(from,0.2,"A request which ends before its first present must not flash a fully opaque circle")
        XCTAssertEqual(NativeAutomaticPairingRing.visibilityFraction(0),0)
        XCTAssertEqual(NativeAutomaticPairingRing.visibilityFraction(1),1)
        var prior=0.0
        for i in 0...1000 {
            let value=NativeAutomaticPairingRing.visibilityFraction(Double(i)/1000)
            XCTAssertGreaterThanOrEqual(value,prior)
            XCTAssertLessThanOrEqual(value,1)
            prior=value
        }
    }
}

extension LocalPlaybackAdmissionTests {
    func testFirstNetworkConsentRetryBypassesOnlyIncompleteAttemptCooldown() throws {
        let t=Date(timeIntervalSince1970:1_000)
        var ledger=LocalAutomaticPairingRetryLedger(interval:900)
        let cached=try XCTUnwrap(ledger.begin("cached",now:t))
        XCTAssertFalse(ledger.finish(cached,unresolved:false))
        let completed=try XCTUnwrap(ledger.begin("completed",now:t))
        ledger.beginNetwork(completed)
        XCTAssertFalse(ledger.finish(completed,unresolved:false))
        let missing=try XCTUnwrap(ledger.begin("missing",now:t))
        ledger.beginNetwork(missing)
        XCTAssertFalse(ledger.finish(missing,unresolved:true))
        let flying=try XCTUnwrap(ledger.begin("flying",now:t))
        ledger.beginNetwork(flying)
        for path in ["cached","completed","missing","flying"] {
            XCTAssertFalse(ledger.permits(path,now:t.addingTimeInterval(1)))
        }
        XCTAssertTrue(ledger.recoverFromPermissionSheet())
        XCTAssertFalse(ledger.recoverFromPermissionSheet(),"Repeated ordinary inactive/active transitions must not keep clearing cooldown")
        XCTAssertTrue(ledger.needsRecovery("missing"))
        XCTAssertTrue(ledger.permits("missing",now:t.addingTimeInterval(2)))
        XCTAssertFalse(ledger.permits("cached",now:t.addingTimeInterval(2)))
        XCTAssertFalse(ledger.permits("completed",now:t.addingTimeInterval(2)))
        XCTAssertFalse(ledger.permits("flying",now:t.addingTimeInterval(2)))
        XCTAssertTrue(ledger.finish(flying,unresolved:true))
        XCTAssertTrue(ledger.permits("flying",now:t.addingTimeInterval(2)))
        let retry=try XCTUnwrap(ledger.begin("missing",now:t.addingTimeInterval(3)))
        ledger.beginNetwork(retry)
        XCTAssertFalse(ledger.finish(retry,unresolved:true))
        XCTAssertFalse(ledger.permits("missing",now:t.addingTimeInterval(4)))
        ledger.recover()
        XCTAssertTrue(ledger.permits("missing",now:t.addingTimeInterval(4)))
        let replacement=try XCTUnwrap(ledger.begin("missing",now:t.addingTimeInterval(5)))
        ledger.retire("missing")
        XCTAssertFalse(ledger.finish(replacement,unresolved:true))
        XCTAssertTrue(ledger.permits("missing",now:t.addingTimeInterval(5)))
        XCTAssertTrue(ledger.permits("completed",now:t.addingTimeInterval(900)))
    }
}
