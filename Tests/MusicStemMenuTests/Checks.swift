import Foundation

@main struct Checks {
    static func main() {
        var count=0
        for active in [false,true] {
            for pausing in [false,true] {
                for paused in [false,true] {
                    for current in [false,true] {
                        for allowed in [false,true] {
                            let canGenerate=current && allowed
                            let result=MusicStemMenuAction.resolve(active:active,pausing:pausing,paused:paused,canGenerate:canGenerate)
                            let expected:MusicStemMenuAction=pausing ? .pausing : (active ? .pause : (paused ? .resume : (canGenerate ? .generate : .hidden)))
                            precondition(result == expected)
                            count+=1
                        }
                    }
                }
            }
        }
        // Re-opening a different row during generation has no effect on the
        // running recording's control; player switching must never mask Pause.
        precondition(MusicStemMenuAction.resolve(active:true,pausing:false,paused:false,canGenerate:false)==MusicStemMenuAction.pause)
        precondition(MusicStemMenuAction.resolve(active:false,pausing:false,paused:true,canGenerate:false)==MusicStemMenuAction.resume)
        precondition(MusicStemMenuAction.resolve(active:true,pausing:true,paused:false,canGenerate:true)==MusicStemMenuAction.pausing)
        precondition(MusicStemMenuAction.resolve(active:false,pausing:false,paused:false,canGenerate:true)==MusicStemMenuAction.generate)
        print("PASS \(count+4) stem menu state transitions, current/noncurrent tracks, duplicate action suppression and resume")
    }
}
