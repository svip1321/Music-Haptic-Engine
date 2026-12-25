import XCTest
import AVFoundation
import AudioToolbox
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
