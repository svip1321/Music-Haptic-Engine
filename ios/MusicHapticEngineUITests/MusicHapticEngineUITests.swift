import XCTest
import UIKit

final class MusicHapticEngineUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func launchLocalApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        let agree=app.buttons["同意并继续"]
        if agree.waitForExistence(timeout:5) { agree.tap() }
        return app
    }

    @MainActor
    func testThreePagesAndNoLegacyAccountControls() throws {
        let app=launchLocalApp()
        XCTAssertTrue(app.descendants(matching:.any)["hapticsPreviewHome"].firstMatch.waitForExistence(timeout:12))
        let settings=app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:5)); settings.tap()
        XCTAssertTrue(app.descendants(matching:.any)["hapticsPreviewSettingsRoot"].firstMatch.waitForExistence(timeout:8))
        XCTAssertFalse(app.buttons["登录"].exists)
        XCTAssertFalse(app.buttons["收藏"].exists)
        let agreement=app.buttons["协议"].firstMatch
        XCTAssertTrue(agreement.waitForExistence(timeout:5)); agreement.tap()
        XCTAssertFalse(app.buttons["登录"].exists)
        let home=app.buttons["推荐"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout:5)); home.tap()
        XCTAssertTrue(app.descendants(matching:.any)["hapticsPreviewHome"].firstMatch.waitForExistence(timeout:8))
    }

    @MainActor
    func testSettingsRemainsSettingsOnRotation() throws {
        let app=launchLocalApp()
        let settings=app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:5)); settings.tap()
        let old=XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation=old }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching:.any)["hapticsPreviewSettingsRoot"].firstMatch.waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["收藏"].exists)
        XCTAssertFalse(app.buttons["登录"].exists)
    }

    @MainActor
    func testThemePalettesSwitchImmediatelyInBothAppearances() throws {
        let app = launchLocalApp()
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:8))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout:8))
        func drag(up: Bool) {
            let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.48,dy:up ? 0.71:0.39))
            let to = app.coordinate(withNormalizedOffset:CGVector(dx:0.48,dy:up ? 0.39:0.71))
            from.press(forDuration:0.12,thenDragTo:to)
        }
        func inWindow(_ e:XCUIElement) -> Bool {
            guard e.exists else { return false }
            let f=e.frame
            return f.midY>130 && f.midY<app.frame.height-120 && f.width>0
        }
        func reveal(_ name:String) -> XCUIElement {
            let e=app.staticTexts[name].firstMatch
            for _ in 0..<6 where !inWindow(e) {drag(up:false)}
            for _ in 0..<12 where !inWindow(e) {drag(up:true)}
            XCTAssertTrue(inWindow(e), "Could not reveal \(name); \(app.debugDescription)")
            return e
        }
        func tapRightOf(_ title:String) {
            let e=reveal(title)
            let point=app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:app.frame.width*0.81,dy:e.frame.midY))
            point.tap()
        }
        func chooseAppearance(_ title:String) {
            tapRightOf("外观")
            let option=app.buttons.matching(NSPredicate(format:"label == %@",title)).firstMatch
            if option.waitForExistence(timeout:3) {option.tap()}
            else {
                let text=app.staticTexts[title].firstMatch
                XCTAssertTrue(text.waitForExistence(timeout:5),app.debugDescription);text.tap()
            }
        }
        let options=[("smokePurple","烟紫"),("red","红色"),("mintGreen","浅翠绿"),("mistBlue","雾蓝"),("rosePink","豆沙粉")]
        for appearance in ["浅色","深色"] {
            chooseAppearance(appearance)
            for (id,title) in options {
                tapRightOf("主题颜色")
                let option=app.buttons["haptic-engine-theme-\(id)"].firstMatch
                XCTAssertTrue(option.waitForExistence(timeout:5),app.debugDescription)
                if id=="smokePurple" {
                    let menu=XCTAttachment(screenshot:app.screenshot());menu.name="menu-\(appearance)";menu.lifetime = .keepAlways;add(menu)
                }
                option.tap()
                let value=app.buttons["haptic-engine-theme-palette"].firstMatch
                let matches=NSPredicate(format:"value == %@",title)
                if value.exists {
                    expectation(for:matches,evaluatedWith:value);waitForExpectations(timeout:6)
                } else {
                    XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout:6))
                }
                let screenshot=XCTAttachment(screenshot:app.screenshot())
                screenshot.name="\(appearance)-\(id)";screenshot.lifetime = .keepAlways;add(screenshot)
            }
        }
        tapRightOf("主题颜色");app.buttons["haptic-engine-theme-smokePurple"].firstMatch.tap()
        chooseAppearance("跟随系统")
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testFiveThemeOptionsFitWhenPickerIsNearBottom() throws {
        let app=launchLocalApp()
        let settingsButton=app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout:12))
        settingsButton.tap()
        let root=app.descendants(matching:.any)["hapticsPreviewSettingsRoot"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout:10),app.debugDescription)
        let label=app.staticTexts["主题颜色"].firstMatch
        // Precisely move the theme row down close to the bottom edge when
        // it begins near the top; then check all five actual options.
        for _ in 0..<8 {
            if label.exists && label.frame.midY>app.frame.height*0.62 && label.frame.midY<app.frame.height*0.83 {break}
            let currentlyUpper=label.exists && label.frame.midY<app.frame.height*0.62
            let from=app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:currentlyUpper ? 0.37:0.74))
            let to=app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:currentlyUpper ? 0.66:0.45))
            from.press(forDuration:0.08,thenDragTo:to)
        }
        XCTAssertTrue(label.exists && label.frame.midY>0 && label.frame.midY<app.frame.height,app.debugDescription)
        let pickerY=label.frame.midY
        let picker=app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:app.frame.width*0.81,dy:pickerY))
        picker.tap()
        let ids=["smokePurple","red","mintGreen","mistBlue","rosePink"]
        for id in ids {
            let option=app.buttons["haptic-engine-theme-\(id)"].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout:5),app.debugDescription)
            XCTAssertTrue(option.isHittable,"Theme option \(id) clipped")
        }
        let attachment=XCTAttachment(screenshot:app.screenshot());attachment.name="ThemePaletteBottomPlacement";attachment.lifetime = .keepAlways;add(attachment)
        app.buttons["haptic-engine-theme-rosePink"].firstMatch.tap()
        XCTAssertFalse(app.buttons["haptic-engine-theme-mintGreen"].exists)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testSettingsRetainsPageThroughRepeatedBackgroundActivation() throws {
        let app=launchLocalApp()
        let settings=app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:12));settings.tap()
        let root=app.descendants(matching:.any)["hapticsPreviewSettingsRoot"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout:8))
        let row=app.staticTexts["主题颜色"].firstMatch
        for _ in 0..<5 {
            if row.exists && row.frame.midY > app.frame.height*0.30 && row.frame.midY < app.frame.height*0.76 {break}
            app.coordinate(withNormalizedOffset:CGVector(dx:0.48,dy:0.78)).press(forDuration:0.1,
                thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.48,dy:0.51)),withVelocity:.slow,thenHoldForDuration:0.35)
        }
        XCTAssertTrue(row.exists)
        XCTAssertTrue(row.isHittable)
        // A native inertial scroll can keep moving after the test drag has
        // ended. Measure the actual settled position before leaving the app.
        var before=row.frame.midY
        var settled=0
        for _ in 0..<18 {
            RunLoop.current.run(until:Date().addingTimeInterval(0.15))
            let current=row.frame.midY
            settled=abs(current-before)<0.5 ? settled+1:0
            before=current
            if settled>=4 {break}
        }
        XCTAssertGreaterThanOrEqual(settled,4,"Scroll must be stationary before backgrounding")
        XCTAssertGreaterThan(before,app.frame.height*0.08)
        XCTAssertLessThan(before,app.frame.height*0.82)
        for _ in 0..<5 {
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(root.waitForExistence(timeout:8))
            XCTAssertTrue(row.exists)
            XCTAssertEqual(row.frame.midY,before,accuracy:3,"Settings must retain its actual scroll position")
        }
        let capture=XCTAttachment(screenshot:app.screenshot());capture.name="SettingsAfterThreeBackgroundCycles";capture.lifetime = .keepAlways;add(capture)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testNativeHomeCoverTapAndLongPress() throws {
        let app=launchLocalApp()
        let home=app.buttons["推荐"].firstMatch
        if home.exists {home.tap()}
        func cover(_ name:String)->XCUIElement {
            app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",
                name,"previewSong.")).firstMatch
        }
        let nameA="MHE Layout 0",nameB="MHE Layout A deliberately long song title acoustic version"
        let first=cover(nameA),second=cover(nameB)
        XCTAssertTrue(first.waitForExistence(timeout:15),app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout:15),app.debugDescription)
        func tapPoint(_ e:XCUIElement,x:CGFloat,y:CGFloat) {
            let frame=e.frame
            XCTAssertTrue(e.isHittable)
            // Explicit screen coordinate; never invoke an accessibility
            // action that could bypass a missing physical hit region.
            app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(
                dx:frame.minX+frame.width*x-app.frame.minX,dy:frame.minY+frame.height*y-app.frame.minY)).tap()
        }
        func confirmsSelection(_ name:String)->Bool {
            let deadline=Date().addingTimeInterval(8)
            while Date()<deadline {
                let summaries=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",name)).allElementsBoundByIndex
                let correct=summaries.contains{ element in
                    !element.identifier.hasPrefix("previewSong.") &&
                    element.frame.midY>app.frame.height*0.70 && element.frame.height<120
                }
                // The mini bar must actually identify the clicked recording
                // and show a settled playing state, not just a hittable card.
                if correct && app.buttons["暂停"].firstMatch.exists {return true}
                RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            }
            return false
        }
        for (element,name,x,y) in [(first,nameA,CGFloat(0.24),CGFloat(0.24)),(second,nameB,0.76,0.76),(first,nameA,0.76,0.24),(second,nameB,0.24,0.76)] {
            tapPoint(element,x:x,y:y)
            XCTAssertTrue(confirmsSelection(name),"Coordinate tap failed to play \(name): \(app.debugDescription)")
        }
        let frame=second.frame
        app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX-app.frame.minX,
            dy:frame.midY-app.frame.minY)).press(forDuration:0.8)
        XCTAssertTrue(app.buttons["播放"].firstMatch.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertTrue(app.buttons["匹配专辑封面"].firstMatch.exists)
        let attachment=XCTAttachment(screenshot:app.screenshot())
        attachment.name="NativeCoverMenuAfterSwitching";attachment.lifetime = .keepAlways;add(attachment)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testHomePairAlignsLongAndShortTitlesAndMetadata() throws {
        let app=launchLocalApp()
        let home=app.buttons["推荐"].firstMatch
        if home.exists {home.tap()}
        let longName="MHE Layout A deliberately long song title acoustic version"
        let shortName="MHE Layout 0"
        func cover(_ name:String)->XCUIElement {
            app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",
                name,"previewSong.")).firstMatch
        }
        let a=cover(longName),b=cover(shortName)
        // Locate the actual adjacent mixed-title pair without assuming title
        // sorting directions; scan and saved slot ordering can differ.
        for _ in 0..<5 {
            if a.exists && b.exists && a.frame.minY>90 && b.frame.maxY<app.frame.height-135 {break}
            app.swipeUp()
        }
        XCTAssertTrue(a.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(b.waitForExistence(timeout:8),app.debugDescription)
        let left=a.frame,right=b.frame
        XCTAssertGreaterThan(abs(left.minX-right.minX),left.width/2,"The two fixtures must share one side-by-side row")
        XCTAssertEqual(left.minY,right.minY,accuracy:1.0)
        XCTAssertEqual(left.width,right.width,accuracy:1.0)
        XCTAssertEqual(left.height,left.width,accuracy:1.0)
        XCTAssertEqual(right.height,right.width,accuracy:1.0)
        let leftID=String(a.identifier.dropFirst("previewSong.".count))
        let rightID=String(b.identifier.dropFirst("previewSong.".count))
        let lt=app.descendants(matching:.any)["previewSong.title.\(leftID)"].firstMatch
        let rt=app.descendants(matching:.any)["previewSong.title.\(rightID)"].firstMatch
        let lm=app.descendants(matching:.any)["previewSong.metadata.\(leftID)"].firstMatch
        let rm=app.descendants(matching:.any)["previewSong.metadata.\(rightID)"].firstMatch
        XCTAssertTrue(lt.exists && rt.exists,app.debugDescription)
        XCTAssertTrue(lm.exists && rm.exists,app.debugDescription)
        XCTAssertEqual(lt.frame.minY,rt.frame.minY,accuracy:1.5)
        XCTAssertGreaterThan(lt.frame.height,rt.frame.height,"Fixture must genuinely wrap")
        XCTAssertEqual(lm.frame.midY,rm.frame.midY,accuracy:1.5)
        let capture=XCTAttachment(screenshot:app.screenshot())
        capture.name="HomePairAlignedDifferentTitleLengths";capture.lifetime = .keepAlways;add(capture)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testFullScreenLyricsFooterRetainsHitTargetsAndActions() throws {
        let app=launchLocalApp()
        let home=app.buttons["推荐"].firstMatch
        if home.exists {home.tap()}
        let name="MHE Layout 0"
        let cover=app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",name,"previewSong.")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout:12));cover.tap()
        let mini=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",name,"previewSong.")).firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout:10))
        let pause=app.buttons["暂停"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout:8));pause.tap()
        func tap(_ element:XCUIElement) {
            XCTAssertTrue(element.isHittable,element.debugDescription)
            let frame=element.frame
            app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX-app.frame.minX,dy:frame.midY-app.frame.minY)).tap()
        }
        var resting:CGRect?
        for cycle in 0..<3 {
            tap(mini)
            let toggle=app.buttons.matching(NSPredicate(format:"label == %@","歌词")).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout:10),app.debugDescription)
            if toggle.value as? String == "已收起" {tap(toggle)}
            XCTAssertEqual(toggle.value as? String,"已显示")
            let mic=app.descendants(matching:.any).matching(NSPredicate(format:"label == %@","演唱：原唱音量")).firstMatch
            XCTAssertTrue(mic.waitForExistence(timeout:5),app.debugDescription)
            XCTAssertTrue(mic.isEnabled,"Validated synthetic stems should enable singing")
            let frame=mic.frame
            if let previous=resting {
                XCTAssertEqual(frame.midX,previous.midX,accuracy:2)
                XCTAssertEqual(frame.midY,previous.midY,accuracy:2)
            } else {resting=frame}
            let route=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","隔空播放，当前设备：")).firstMatch
            XCTAssertTrue(route.waitForExistence(timeout:5));tap(route)
            let alert=app.alerts["播放设备"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout:5),app.debugDescription)
            alert.buttons["好"].tap()
            // Exercise the actual microphone hit region and the slider,
            // not just its native glyph or accessibility action.
            if cycle==0 {
                tap(mic)
                let expanded=mic.frame
                XCTAssertGreaterThan(expanded.height,frame.height+30)
                XCTAssertEqual(expanded.maxY,frame.maxY,accuracy:3)
                let start=app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX,dy:frame.midY))
                let railStart=app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX,dy:expanded.minY+40))
                let end=app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX,dy:expanded.minY+100))
                let before=mic.value as? String
                railStart.press(forDuration:0.08,thenDragTo:end)
                XCTAssertNotEqual(mic.value as? String,before)
                start.tap()
                XCTAssertEqual(mic.frame.height,frame.height,accuracy:3)
            }
            let annotation=app.buttons.matching(NSPredicate(format:"label == %@","歌词显示方式")).firstMatch
            if cycle==0 {
                XCTAssertTrue(annotation.waitForExistence(timeout:6),app.debugDescription)
                let before=annotation.value as? String
                tap(annotation)
                XCTAssertNotEqual(annotation.value as? String,before)
                XCTAssertEqual(mic.frame.midX,frame.midX,accuracy:2)
            }
            tap(toggle)
            XCTAssertEqual(toggle.value as? String,"已收起")
            tap(toggle)
            XCTAssertEqual(toggle.value as? String,"已显示")
            XCTAssertEqual(mic.frame.midX,frame.midX,accuracy:2)
            XCTAssertEqual(mic.frame.midY,frame.midY,accuracy:2)
            let origin=app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.087))
            origin.press(forDuration:0.06,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.75)))
            XCTAssertTrue(mini.waitForExistence(timeout:8))
        }
    }
}


extension MusicHapticEngineUITests {
    /// The two fixture recordings are imported in the simulator only:
    /// MHE Layout 0 has a complete original YRC, the long title has plain LRC.
    @MainActor func testOriginalWordTimingLocksOnlyAlignmentMenu() throws {
        func exercise(_ name: String, complete: Bool) {
            let app = launchLocalApp()
            defer { app.terminate() }
            let home = app.buttons["推荐"].firstMatch
            if home.exists { home.tap() }
            let cover = app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",
                name,"previewSong.")).firstMatch
            XCTAssertTrue(cover.waitForExistence(timeout:15),app.debugDescription)
            if complete {
                let id = cover.identifier.replacingOccurrences(of:"previewSong.",with:"previewSong.metadata.")
                let metadata = app.descendants(matching:.any)[id].firstMatch
                XCTAssertTrue(metadata.waitForExistence(timeout:8),app.debugDescription)
                let ring = metadata.descendants(matching:.any).matching(NSPredicate(format:"label == %@","歌词全部对齐")).firstMatch
                XCTAssertTrue(ring.waitForExistence(timeout:15),app.debugDescription)
            }
            let frame = cover.frame
            XCTAssertTrue(cover.isHittable)
            app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:frame.midX-app.frame.minX,
                dy:frame.midY-app.frame.minY)).press(forDuration:0.8)
            let expected = app.buttons[complete ? "歌词已完整对齐" : "逐字对齐歌词与触感"].firstMatch
            XCTAssertTrue(expected.waitForExistence(timeout:12),app.debugDescription)
            XCTAssertEqual(expected.isEnabled,!complete)
            let other = app.buttons[complete ? "逐字对齐歌词与触感" : "歌词已完整对齐"].firstMatch
            XCTAssertFalse(other.exists)
            let stem = app.buttons["用 Kim 生成人声与伴奏"].firstMatch
            XCTAssertTrue(stem.exists,app.debugDescription)
            XCTAssertTrue(stem.isEnabled)
        }
        exercise("MHE Layout 0",complete:true)
        exercise("MHE Layout A deliberately long song title acoustic version",complete:false)
    }
}

extension MusicHapticEngineUITests {
    /// This launch runs a serial synthetic workload in the DEBUG simulator
    /// only. The production app has no delay or fabricated work state.
    @MainActor func testAutomaticPairingCoverHandoffAndHitRegion() throws {
        let app=XCUIApplication()
        app.launchArguments += ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["MHE_AUTOMATIC_PAIRING_UI_TEST"]="1"
        app.launch()
        defer { app.terminate() }
        let agree=app.buttons["同意并继续"]
        if agree.waitForExistence(timeout:5) {agree.tap()}
        if app.buttons["推荐"].firstMatch.exists {app.buttons["推荐"].firstMatch.tap()}
        func cover(_ name:String)->XCUIElement {
            app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",name,"previewSong.")).firstMatch
        }
        let a="MHE Layout 0", b="MHE Layout A deliberately long song title acoustic version"
        let first=cover(a), second=cover(b)
        XCTAssertTrue(first.waitForExistence(timeout:15),app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout:15),app.debugDescription)
        // Explicitly arm the synthetic job after simulator launch/idle,
        // instead of racing an arbitrary device startup duration.
        first.tap()
        let active=NSPredicate(format:"value == %@","正在自动匹配")
        expectation(for:active,evaluatedWith:first)
        waitForExpectations(timeout:12)
        if app.buttons["暂停"].firstMatch.exists {app.buttons["暂停"].firstMatch.tap()}
        XCTAssertNotEqual(second.value as? String,"正在自动匹配")
        let before=XCTAttachment(screenshot:app.screenshot());before.name="PairingFirstCover";before.lifetime = .keepAlways;add(before)
        let f=first.frame, s=second.frame
        XCTAssertTrue(first.isHittable)
        // Tap the actual moving cover center rather than using AX activation.
        app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:f.midX-app.frame.minX,dy:f.midY-app.frame.minY)).tap()
        let deadline=Date().addingTimeInterval(8)
        var played=false
        while Date()<deadline {
            let candidate=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",a)).allElementsBoundByIndex
            played=candidate.contains{!$0.identifier.hasPrefix("previewSong.") && $0.frame.midY>app.frame.height*0.70 && $0.frame.height<120}
            if played && app.buttons["暂停"].firstMatch.exists {break}
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        }
        XCTAssertTrue(played,"The progress overlay must not absorb a short tap")
        expectation(for:active,evaluatedWith:second)
        waitForExpectations(timeout:20)
        XCTAssertNotEqual(first.value as? String,"正在自动匹配")
        XCTAssertEqual(first.frame.midX,f.midX,accuracy:2)
        XCTAssertEqual(second.frame.midX,s.midX,accuracy:2)
        let after=XCTAttachment(screenshot:app.screenshot());after.name="PairingSecondCover";after.lifetime = .keepAlways;add(after)
        let f2=second.frame
        XCTAssertEqual(second.value as? String,"正在自动匹配")
        XCTAssertTrue(second.isHittable)
        // Give the native system preview time to capture a live animated
        // cover. The coordinate is still the center of the actual hit area.
        app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:f2.midX-app.frame.minX,dy:f2.midY-app.frame.minY)).press(forDuration:1.25)
        XCTAssertTrue(app.buttons["手动匹配歌词"].firstMatch.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(app.buttons["匹配专辑封面"].firstMatch.exists)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testFullScreenLyricLockRemainsFixedAtFarRight() throws {
        let app=launchLocalApp()
        defer {app.terminate()}
        let home=app.buttons["推荐"].firstMatch
        if home.exists {home.tap()}
        let name="MHE Layout 0"
        let cover=app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",name,"previewSong.")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout:15),app.debugDescription)
        cover.tap()
        let mini=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",name,"previewSong.")).firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout:12),app.debugDescription)
        if app.buttons["暂停"].firstMatch.exists {app.buttons["暂停"].firstMatch.tap()}
        mini.tap()
        let lyricToggle=app.buttons.matching(NSPredicate(format:"label == %@","歌词")).firstMatch
        XCTAssertTrue(lyricToggle.waitForExistence(timeout:12),app.debugDescription)
        if lyricToggle.value as? String == "已收起" {lyricToggle.tap()}
        // The fullscreen portrait presentation can replace a descendant's
        // accessibility identifier with the presentation identifier. Locate
        // the actual physical visible lock by its stable labels.
        let lockQuery=app.buttons.matching(NSPredicate(format:"label IN %@",["锁定歌词触摸","解锁歌词触摸"]))
        let menuQuery=app.buttons.matching(NSPredicate(format:"label == %@","更多操作"))
        XCTAssertTrue(lockQuery.firstMatch.waitForExistence(timeout:10),app.debugDescription)
        func visibleLock()->XCUIElement {
            lockQuery.allElementsBoundByIndex.filter{$0.isHittable}
                .sorted{$0.frame.midY<$1.frame.midY}.first ?? lockQuery.firstMatch
        }
        func assertNoHeaderMenu(near y:CGFloat) {
            XCTAssertFalse(menuQuery.allElementsBoundByIndex.contains{abs($0.frame.midY-y)<12},
                           "The lyric header must not contain a More menu")
        }
        if visibleLock().value as? String == "已锁定" {visibleLock().tap()}
        let rest=visibleLock().frame
        assertNoHeaderMenu(near:rest.midY)
        XCTAssertGreaterThan(rest.midX,app.frame.width*0.80)
        func tapCenter(_ element:XCUIElement) {
            XCTAssertTrue(element.isHittable)
            let p=element.frame
            app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:p.midX-app.frame.minX,dy:p.midY-app.frame.minY)).tap()
        }
        func waitForValue(_ value:String) {
            let deadline=Date().addingTimeInterval(6)
            while Date()<deadline {
                if visibleLock().value as? String == value {return}
                RunLoop.current.run(until:Date().addingTimeInterval(0.1))
            }
            XCTFail("Expected lock state \(value); \(app.debugDescription)")
        }
        for _ in 0..<3 {
            tapCenter(visibleLock())
            waitForValue("已锁定")
            let locked=visibleLock()
            XCTAssertEqual(locked.frame.midX,rest.midX,accuracy:1)
            XCTAssertEqual(locked.frame.midY,rest.midY,accuracy:1)
            XCTAssertTrue(locked.isHittable)
            assertNoHeaderMenu(near:rest.midY)
            tapCenter(locked)
            waitForValue("未锁定")
            let unlocked=visibleLock()
            XCTAssertEqual(unlocked.frame.midX,rest.midX,accuracy:1)
            XCTAssertEqual(unlocked.frame.midY,rest.midY,accuracy:1)
            assertNoHeaderMenu(near:rest.midY)
        }
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="FixedFarRightLyricLock";shot.lifetime = .keepAlways;add(shot)
    }
}

extension MusicHapticEngineUITests {
    @MainActor func testColdLaunchFirstVisibleCoversAlreadyHavePixels() throws {
        for launch in 0..<2 {
            let app=launchLocalApp()
            let fixtures:[(String,[Int])] = [
                ("MHE Layout 0",[126,137,181]),
                ("MHE Layout A deliberately long song title acoustic version",[112,91,157])
            ]
            for (name,expected) in fixtures {
                let cover=app.buttons.matching(NSPredicate(format:"label == %@ AND identifier BEGINSWITH %@",name,"previewSong.")).firstMatch
                XCTAssertTrue(cover.waitForExistence(timeout:20))
                XCTAssertTrue(cover.isHittable)
                XCTAssertFalse(app.descendants(matching:.any)["previewInitialLibraryLoading"].firstMatch.exists)
                let screenshot=app.screenshot().image
                let cg=try XCTUnwrap(screenshot.cgImage)
                let sx=CGFloat(cg.width)/app.frame.width,sy=CGFloat(cg.height)/app.frame.height
                let x=floor((cover.frame.midX-app.frame.minX)*sx),y=floor((cover.frame.midY-app.frame.minY)*sy)
                let pixel=try XCTUnwrap(cg.cropping(to:CGRect(x:x,y:y,width:1,height:1)))
                var raw=[UInt8](repeating:0,count:4)
                let ok=raw.withUnsafeMutableBytes { bytes -> Bool in
                    guard let ctx=CGContext(data:bytes.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                            space:CGColorSpace(name:CGColorSpace.sRGB)!,
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return false}
                    ctx.draw(pixel,in:CGRect(x:0,y:0,width:1,height:1));return true
                }
                XCTAssertTrue(ok)
                for i in 0..<3 {
                    XCTAssertLessThanOrEqual(abs(Int(raw[i])-expected[i]),20,"Missing decoded fixture artwork on cold launch \(launch): \(name), RGB \(raw)")
                }
            }
            app.terminate()
        }
    }
}
