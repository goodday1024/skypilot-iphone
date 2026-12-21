import XCTest

final class SkydiveUITests: XCTestCase {
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDemoRunAndBackHome() {
        let app = XCUIApplication(bundleIdentifier: "com.skydive.iphone")
        app.launchArguments = ["-demoChat", "YES", "-demoAutoAnswer", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        XCTAssertTrue(app.staticTexts["任务完成"].firstMatch.waitForExistence(timeout: 20), "demo run did not finish")
        attach("final-demo-completed")
        let back = app.buttons["返回"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        XCTAssertTrue(app.staticTexts["你的 iPhone，听你指挥。"].waitForExistence(timeout: 5))
        attach("final-home")
    }

    func testSidebarSettingsModelAndVoiceProviders() {
        let app = XCUIApplication(bundleIdentifier: "com.skydive.iphone")
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        app.buttons["打开侧边栏"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["iPhone 工作区"].waitForExistence(timeout: 4))
        attach("final-sidebar")
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["把 iPhone 交给 SkyPilot"].waitForExistence(timeout: 6))
        sleep(1)
        attach("final-settings")

        let modelRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型 API Key,")).firstMatch
        XCTAssertTrue(modelRow.waitForExistence(timeout: 3))
        modelRow.tap()
        XCTAssertTrue(app.staticTexts["模型服务"].waitForExistence(timeout: 4))
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型服务,")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        let openAI = app.buttons["OpenAI（ChatGPT）"].firstMatch
        XCTAssertTrue(openAI.waitForExistence(timeout: 3))
        openAI.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型服务, OpenAI")).firstMatch.waitForExistence(timeout: 3))
        sleep(1)
        attach("final-model-openai")

        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }
        sleep(1)
        let voiceRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "语音输入,")).firstMatch
        XCTAssertTrue(voiceRow.waitForExistence(timeout: 4))
        voiceRow.tap()
        XCTAssertTrue(app.staticTexts["转写服务商"].waitForExistence(timeout: 4))
        let voicePicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "转写服务商,")).firstMatch
        XCTAssertTrue(voicePicker.waitForExistence(timeout: 3))
        voicePicker.tap()
        let voiceOpenAI = app.buttons["OpenAI"].firstMatch
        XCTAssertTrue(voiceOpenAI.waitForExistence(timeout: 3))
        voiceOpenAI.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "转写服务商, OpenAI")).firstMatch.waitForExistence(timeout: 3))
        sleep(1)
        attach("final-voice-openai")
    }

    func testQwenVoiceProviderOption() {
        let app = XCUIApplication(bundleIdentifier: "com.skydive.iphone")
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        app.buttons["打开侧边栏"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["iPhone 工作区"].waitForExistence(timeout: 4))
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["把 iPhone 交给 SkyPilot"].waitForExistence(timeout: 6))
        let voiceRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "语音输入,")).firstMatch
        XCTAssertTrue(voiceRow.waitForExistence(timeout: 4))
        voiceRow.tap()
        XCTAssertTrue(app.staticTexts["转写服务商"].waitForExistence(timeout: 4))
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "转写服务商,")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        let qwen = app.buttons["阿里云百炼"].firstMatch
        XCTAssertTrue(qwen.waitForExistence(timeout: 3), "Bailian Qwen realtime provider missing")
        qwen.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "转写服务商, 阿里云百炼")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["实时 WebSocket 端点"].waitForExistence(timeout: 3))
        let modelField = app.textFields.matching(NSPredicate(format: "value == %@", "qwen-audio-3.1-realtime-flash")).firstMatch
        XCTAssertTrue(modelField.waitForExistence(timeout: 3))
        sleep(1)
        attach("final-voice-qwen-realtime")
    }
}
