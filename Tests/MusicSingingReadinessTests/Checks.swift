import Foundation
@main struct Checks {
    static func main() {
        var tested=0
        for trial in [false,true] {
            for recording in [false,true] {
                for ready in [false,true] {
                    for supports in [false,true] {
                        let expected:MusicSingingReadinessPolicy.LookupGate = trial ? .trial :
                            (!recording ? .recordingUnavailable : (!ready ? .waitingForDeck : (supports ? .eligible : .unsupportedDeck)))
                        precondition(MusicSingingReadinessPolicy.lookupGate(isTrial:trial,recordingReady:recording,deckReady:ready,deckSupports:supports)==expected)
                        tested+=1
                    }
                }
            }
        }
        for track in [false,true] { for pair in [false,true] {
            precondition(MusicSingingReadinessPolicy.controlReady(hasTrack:track,pairAttached:pair)==(track&&pair))
            tested+=1
        } }
        // Lyric presence and lyric model completion are deliberately not
        // arguments to singing control; every valid loaded pair is eligible.
        print("PASS \(tested) stem eligibility and deferred deck transition combinations")
    }
}
