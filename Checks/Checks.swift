import XCTest

/// Uses the app the way a person does, and looks at the places outside the app where it shows up. Pictures go to the folder named in OUT.
@MainActor final class Checks: XCTestCase {
    private let app = XCUIApplication(), home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    override func setUp() async throws { continueAfterFailure = true }
    private func shot(_ n: String) { let p = XCUIScreen.main.screenshot().pngRepresentation; if let o = env["OUT"] { try? p.write(to: URL(fileURLWithPath: o).appendingPathComponent("ui-\(n).png")) } }
    private func start(_ demo: String, _ more: [String] = []) { app.launchArguments = ["-demo", demo, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_Hans"] + more; app.launch() }
    private func find(_ q: XCUIElementQuery, _ s: String, _ t: Double = 8) -> XCUIElement { let e = q[s].firstMatch; _ = e.waitForExistence(timeout: t); return e }
    private func tap(_ e: XCUIElement, _ what: String) { if e.waitForExistence(timeout: 8) { e.tap() } else { XCTFail("missing: \(what)"); shot("missing-\(what)") } }

    /// Makes a smart playlist by hand and looks at what it holds.
    func test1Smart() {
        start("playlists"); sleep(12); shot("1-playlists")
        tap(find(app.buttons, "新建播放列表"), "menu"); tap(find(app.buttons, "新建智能播放列表"), "new smart")
        let name = app.textFields["名称"].firstMatch; tap(name, "name"); name.typeText("Loud and Clear")
        let text = app.textFields["文字"].firstMatch; tap(text, "text"); text.typeText("a"); sleep(1); shot("1-editor")
        tap(find(app.buttons, "保存"), "save"); XCTAssertTrue(app.navigationBars["Loud and Clear"].waitForExistence(timeout: 8), "the new list opens"); sleep(2); shot("1-made")
    }
    /// Connects to a real SMB server through the form, when there is one.
    func test2Share() throws {
        guard let v = env["SMB"]?.components(separatedBy: "|"), v.count > 3 else { throw XCTSkip("no server") }
        start("drives"); sleep(12); let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'SMB'")).firstMatch; for _ in 0..<4 where !row.isHittable { app.swipeUp() }; tap(row, "smb row"); sleep(2); shot("2-form")
        let a = app.textFields["192.168.1.10/Music"].firstMatch; tap(a, "address"); a.typeText(v[0] + "/" + v[3]); let u = app.textFields["用户名"].firstMatch; tap(u, "user"); u.typeText(v[1]); let p = app.secureTextFields["密码"].firstMatch; tap(p, "password"); p.typeText("wrong")
        tap(find(app.buttons, "连接"), "connect"); sleep(4); shot("2-refused"); p.tap(); p.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + v[2]); tap(find(app.buttons, "连接"), "connect again"); sleep(5); shot("2-connected")
        XCTAssertFalse(app.secureTextFields["密码"].exists, "the form closes")
    }
    /// Live Activity: Dynamic Island small and large, Lock Screen, its buttons, and a tap that leads back into the app.
    func test3Live() {
        start("player"); sleep(14); XCUIDevice.shared.press(.home); sleep(3); shot("3-island")
        let island = home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)); island.press(forDuration: 1.2); sleep(2); shot("3-island-large")
        XCUIDevice.shared.press(.home); sleep(1); let lock = NSSelectorFromString("pressLockButton"); if XCUIDevice.shared.responds(to: lock) { XCUIDevice.shared.perform(lock); sleep(2); XCUIDevice.shared.perform(lock); sleep(3); shot("3-lock"); let ok = home.buttons["Allow"].firstMatch; if ok.waitForExistence(timeout: 3) { ok.tap() }; sleep(9); shot("3-lock-later"); let n = home.buttons["Next"].firstMatch; if n.exists { n.tap(); sleep(3); shot("3-lock-next") }; home.swipeUp(); sleep(1); XCUIDevice.shared.press(.home) }
    }
    /// Puts the widget on the Home Screen, in three sizes, and presses its button.
    func test4Widget() {
        XCUIDevice.shared.press(.home); sleep(1); XCUIDevice.shared.press(.home); sleep(2); home.swipeLeft(); sleep(1)
        let icon = home.icons.firstMatch, space = home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)); _ = icon.exists
        for size in 0..<3 {
            space.press(forDuration: 2); sleep(1); if size == 0 { shot("4-jiggle") }
            let edit = home.buttons["Edit"].firstMatch; if edit.waitForExistence(timeout: 4) { edit.tap(); sleep(1); tap(home.buttons["Add Widget"].firstMatch, "add widget") } else { tap(home.buttons["Add Widget"].firstMatch, "add widget") }
            let field = home.searchFields.firstMatch; tap(field, "search widgets"); field.typeText("Overtone"); sleep(2); if size == 0 { shot("4-search") }
            let cell = home.cells.matching(NSPredicate(format: "label CONTAINS 'Overtone'")).firstMatch, any = home.staticTexts["Overtone"].firstMatch; if cell.waitForExistence(timeout: 4) { cell.tap() } else { tap(any, "overtone in the list") }
            sleep(2); for _ in 0..<size { home.swipeLeft(); sleep(1) }; shot("4-gallery-\(size)")
            let add = home.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch; tap(add, "add"); sleep(2); let done = home.buttons["Done"].firstMatch; if done.exists { done.tap() } else { XCUIDevice.shared.press(.home) }; sleep(3); shot("4-home-\(size)")
        }
        let b = home.buttons.matching(NSPredicate(format: "label CONTAINS 'Play' OR label CONTAINS 'Pause'")).firstMatch; if b.exists { b.tap(); sleep(6); shot("4-pressed"); let n = home.buttons.matching(NSPredicate(format: "label == 'Next'")).firstMatch; if n.exists { let titles = { Set(self.home.staticTexts.allElementsBoundByIndex.map(\.label)) }, before = titles(); n.tap(); sleep(3); shot("4-next"); let after = titles(); sleep(4); shot("4-next-later"); XCTAssertNotEqual(before, after, "the widget shows the next song") } }
        let tree = home.debugDescription; if let o = env["OUT"] { try? tree.write(toFile: o + "/springboard.txt", atomically: true, encoding: .utf8) }
    }
}
