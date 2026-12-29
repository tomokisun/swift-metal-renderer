import XCTest

final class RidgelineUITests: XCTestCase {
    @MainActor
    func testGalleryInteraction() throws {
        let app = XCUIApplication()
        app.launch()
        continueAfterFailure = false

        func button(_ title: String) -> XCUIElement {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), "Missing \(title)")
            return button
        }
        func ready(_ title: String) {
            XCTAssertTrue(button(title).isHittable)
            let camera = button("PNG を保存")
            XCTAssertTrue(camera.wait(for: \.isEnabled, toEqual: true, timeout: 20))
            XCTAssertFalse(app.staticTexts["描画できませんでした"].exists)
        }

        ready("雲海の稜線")
        button("一時停止").tap()
        XCTAssertTrue(button("再生").isHittable)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: end)
        button("描画設定").tap()
        let slider = app.sliders["太陽高度"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let before = slider.value as? String
        slider.adjust(toNormalizedSliderPosition: 0.64)
        XCTAssertNotEqual(slider.value as? String, before)
        button("設定を閉じる").tap()
        for title in ["珊瑚の浅瀬", "積雲の光", "風渡る草原", "礫の大地", "星の天球儀", "積み木の衝突"] {
            button("次のシーン").tap()
            ready(title)
        }
        button("積み木の衝突").tap()
        button("雲海の稜線").tap()
        ready("雲海の稜線")
        button("操作パネルを隠す").tap()
        XCTAssertTrue(app.buttons["次のシーン"].waitForNonExistence(timeout: 4))
        start.tap()
        ready("雲海の稜線")
    }
}
