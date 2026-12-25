import XCTest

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
