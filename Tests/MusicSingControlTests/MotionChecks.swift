import Foundation

@main
struct MotionChecks {
    static func main() {
        typealias M = MusicSingSliderMotion
        func check(_ predicate: @autoclosure () -> Bool, _ name: String) {
            precondition(predicate(), name)
        }
        func zero(_ x: CGFloat, _ y: CGFloat = 0) -> Bool { abs(x - y) < 0.00001 }
        let middle = M.position(origin: 0.5, translationY: 0)
        check(middle.level == 0.5 && middle.edgeOffset == 0, "grab without snap")
        let up = M.position(origin: 0.5, translationY: -20)
        check(zero(CGFloat(up.level - 0.5) * M.travel, 20), "one-to-one up")
        let down = M.position(origin: 0.5, translationY: 20)
        check(zero(CGFloat(0.5 - down.level) * M.travel, 20), "one-to-one down")
        let over = M.position(origin: 1, translationY: -40)
        check(over.level == 1 && over.edgeOffset < 0 && abs(over.edgeOffset) < M.edgeLimit, "upper end clamp and resistance")
        let under = M.position(origin: 0, translationY: 40)
        check(under.level == 0 && under.edgeOffset > 0 && under.edgeOffset < M.edgeLimit, "lower end clamp and resistance")
        check(zero(over.edgeOffset, -under.edgeOffset), "symmetric elasticity")
        let farther = M.position(origin: 0, translationY: 80)
        check(farther.edgeOffset < 2 * under.edgeOffset && farther.edgeOffset > under.edgeOffset, "harder to pull farther")
        check(M.position(origin: 0, translationY: 90, reducedMotion: true).edgeOffset == 0, "reduce motion")
        check(M.position(origin: 0.2, translationY: .nan).level == 0.2, "invalid drag guarded")
        check(M.position(origin: 1, translationY: 20).level < 1, "inward movement is immediate")
        var armed = M.armedDetents(at: 0.4)
        check(M.crossedDetent(from: 0.4, to: 0.51, armed: &armed), "center detent on crossing")
        check(!M.crossedDetent(from: 0.51, to: 0.49, armed: &armed), "no jitter buzz")
        check(!M.crossedDetent(from: 0.49, to: 0.42, armed: &armed), "rearm away from center")
        check(M.crossedDetent(from: 0.4, to: 0.5, armed: &armed), "center retap after moving away")
        var quarter = M.armedDetents(at: 0.22)
        check(M.crossedDetent(from: 0.22, to: 0.27, armed: &quarter), "quarter detent")
        var threeQuarters = M.armedDetents(at: 0.78)
        check(M.crossedDetent(from: 0.78, to: 0.74, armed: &threeQuarters), "three-quarter detent")
        check(M.crossedDetent(from: 0.9, to: 1, armed: &armed), "end contact")
        check(!M.crossedDetent(from: 1, to: 1, armed: &armed), "no repeat while pushing end")
        let firstPull = M.position(origin: 1, translationY: -10)
        check(abs(firstPull.edgeOffset) >= 4 && abs(firstPull.edgeOffset) < 6, "resistance is perceptible immediately")
        let early = abs(M.position(origin: 1, translationY: -20).edgeOffset) - abs(firstPull.edgeOffset)
        let late = abs(M.position(origin: 1, translationY: -60).edgeOffset)
            - abs(M.position(origin: 1, translationY: -50).edgeOffset)
        check(early > late && late > 0, "progressively stronger resistance")
        check(M.position(origin: 1, translationY: -.leastNonzeroMagnitude).level == 1, "top remains exactly full")
        let neutral = M.railPose(edgeOffset: 0, bottomClearance: 5)
        check(neutral.widthScale == 1 && neutral.heightScale == 1 && neutral.down == 0, "resting footprint unchanged")
        let top = M.railPose(edgeOffset: -9, bottomClearance: 5)
        check(top.down == 0 && zero((top.heightScale - 1) * M.travel, 9), "top stretches with bottom pinned")
        check(top.widthScale < 1 && top.widthScale >= 0.88, "top pull narrows the rail")
        let bottom = M.railPose(edgeOffset: 13, bottomClearance: 5)
        check(bottom.down > 0 && zero((bottom.heightScale - 1) * M.travel, bottom.down),
              "bottom stretches with top pinned")
        check(bottom.widthScale < 1, "bottom pull narrows the rail")
        let limit = M.railPose(edgeOffset: 100, bottomClearance: 5)
        check(limit.down <= 4 && limit.down < 5, "bottom keeps separation from mic")
        check(M.railPose(edgeOffset: 10, bottomClearance: 1).down == 0, "narrow layout does not overlap the mic")
        let reduced = M.railPose(edgeOffset: M.position(origin: 1, translationY: -40, reducedMotion: true).edgeOffset,
                                 bottomClearance: 5)
        check(reduced.widthScale == 1 && reduced.heightScale == 1, "reduce motion suppresses deformation")
        check(M.railPose(edgeOffset: .infinity, bottomClearance: 5).heightScale == 1, "nonfinite input is safe")
        print("30 motion checks passed")
    }
}
