import XCTest

@MainActor
final class DesignAcceptance: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: DesignConfig.bundleID)

    private var selectionErrors = [String]()

    private func capture(_ name: String) {
        // An element can become hittable while the system sheet is still sliding up.
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        if let expected = ["Today":"任务", "Calendar":"日历", "Ledger":"记账", "Review":"复盘"][name] {
            let labels = ["任务","日历","记账","复盘"]
            let buttons = app.buttons.matching(NSPredicate(format: "label IN %@", labels))
            let threshold = app.frame.height * 0.82
            let tabs = buttons.allElementsBoundByIndex.filter { $0.frame.midY > threshold && $0.isHittable }
            let selected = tabs.filter { $0.isSelected }.map { $0.label }
            print("DESIGN_AX page=\(name) tabs=\(tabs.count) expected=\(expected) selected=\(selected.joined(separator: ","))")
            if tabs.count != 4 || selected != [expected] || !tabs.allSatisfy({ $0.frame.height >= 44 }) {
                selectionErrors.append(name)
            }
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Design-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func button(_ id: String) -> XCUIElement {
        let item = app.buttons.matching(identifier: id).firstMatch
        if !item.exists && !item.waitForExistence(timeout:6) {
            capture("Unavailable-" + id)
            XCTFail("Missing \(id)\n\(app.debugDescription)")
        }
        return item
    }

    private func tab(_ name: String) {
        let buttons = app.buttons.matching(NSPredicate(format:"label CONTAINS %@",name))
        let bottom = app.frame.height * 0.82
        guard let item = buttons.allElementsBoundByIndex.last(where:{ $0.frame.midY > bottom && $0.isHittable }) else {
            capture("Unavailable-tab-" + name)
            return XCTFail("Missing tab \(name)")
        }
        item.tap()
    }

    private func launch(_ fixture: Bool) {
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","-transactionDraft",""]
        if fixture { app.launchArguments += ["--phone-design-fixture","--review-fixture"] }
        app.launchEnvironment["LIFEOS_PREVIEW_DATA_DIR"] = DesignConfig.dataPath + "/Library/Application Support/AppleDesign-" + UUID().uuidString
        app.launch()
        let summary = app.buttons["finance.today.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout:25))
        XCTAssertTrue(summary.label.contains("今日支出"))
        if !fixture { XCTAssertTrue(summary.label.contains("0.00")) }
    }

    private func dismiss(_ id: String) {
        let item = button(id)
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout:5))
        XCTAssertTrue(button("life.chat").isHittable)
    }

    private func checkYearAndReturn() {
        let modes = app.segmentedControls.buttons
        modes["年"].tap()
        let plans = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "计划 "))
        XCTAssertTrue(plans.firstMatch.waitForExistence(timeout: 5))
        capture("CalendarYear")
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: Date())
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
        let weekday = calendar.component(.weekday, from: start)
        let sundayIndex = (8 - weekday) % 7
        let firstWeek = (0..<7).map { plans.element(boundBy: $0) }
        let frames = firstWeek.map(\.frame)
        let columns = frames.map(\.midX).sorted()
        XCTAssertTrue(zip(columns, columns.dropFirst()).allSatisfy { $0.1 - $0.0 > 3 })
        for day in 0..<7 {
            XCTAssertEqual(frames[day].midX, columns[(weekday - 1 + day) % 7], accuracy: 1)
        }
        let date = "\(year)年1月\(sundayIndex + 1)日"
        XCTAssertTrue(firstWeek[sundayIndex].label.contains(date))
        tab("记账")
        XCTAssertTrue(button("addTransaction").isHittable)
        tab("日历")
        XCTAssertTrue(modes["年"].isSelected)
        firstWeek[sundayIndex].tap()
        if app.buttons["查看日程"].exists { app.buttons["查看日程"].tap() }
        XCTAssertTrue(modes["日"].isSelected)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", date)).firstMatch.waitForExistence(timeout: 3))
        capture("CalendarSunday")
        modes["周"].tap()
        print("PHONE_YEAR PASS", year, weekday, sundayIndex + 1)
    }

    func testDesign() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { app.terminate() }
        launch(false)
        tab("复盘")
        XCTAssertTrue(button("life.chat").isHittable)
        capture("ReviewEmpty")
        app.terminate()
        launch(true)
        capture("Today")
        tab("日历")
        XCTAssertTrue(button("上一页").exists)
        capture("Calendar")
        if DesignConfig.interact { checkYearAndReturn() }
        tab("记账")
        XCTAssertTrue(button("addTransaction").exists)
        capture("Ledger")
        XCTAssertTrue(button("ledger.settings").isHittable)
        if DesignConfig.interact {
            button("ledger.settings").tap()
            XCTAssertTrue(button("完成").isHittable)
            capture("LedgerSettings")
            button("完成").tap()
            XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout:5))
            XCTAssertTrue(button("ledger.settings").isHittable)
        }
        app.segmentedControls.buttons["统计"].tap()
        XCTAssertTrue(app.segmentedControls["statsMetric"].waitForExistence(timeout:5))
        capture("Statistics")
        if DesignConfig.interact {
            let firstCategory = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'category-'")).firstMatch
            XCTAssertTrue(firstCategory.waitForExistence(timeout:5))
            if !firstCategory.isHittable { app.swipeUp() }
            firstCategory.tap()
            let back = app.navigationBars.buttons.firstMatch
            XCTAssertTrue(back.waitForExistence(timeout:5))
            capture("Category")
            back.tap()
            XCTAssertTrue(app.segmentedControls["statsMetric"].waitForExistence(timeout:5))
        }
        tab("复盘")
        XCTAssertTrue(button("life.chat").isHittable)
        capture("Review")
        defer { XCTAssertEqual(selectionErrors, [], "Bottom navigation labels, selected state and 44 pt targets") }
        guard DesignConfig.interact else { return }
        button("life.chat").tap()
        XCTAssertTrue(button("历史对话").exists)
        capture("Chat")
        dismiss("完成")
        button("reviewSettings").tap()
        XCTAssertTrue(button("关闭").exists)
        capture("About")
        dismiss("关闭")
        let custom = button("review.custom")
        XCTAssertTrue(custom.isEnabled)
        if !custom.isHittable { app.swipeUp() }
        custom.tap()
        XCTAssertTrue(button("取消").exists)
        capture("Custom")
        XCTAssertTrue(button("review.setup").isEnabled)
        button("review.setup").tap()
        XCTAssertTrue(button("关闭").exists)
        capture("Configure")
        button("关闭").tap()
        XCTAssertTrue(app.buttons["关闭"].waitForNonExistence(timeout:5))
        dismiss("取消")
        button("review.latest").tap()
        let add = button("review.adopt")
        capture("ReportDetail")
        add.tap()
        XCTAssertTrue(button("review.adopt.confirm").exists)
        capture("Adopt")
        button("取消").tap()
        XCTAssertTrue(app.buttons["取消"].waitForNonExistence(timeout:5))
        XCTAssertTrue(add.isEnabled)
        let correct = button("review.correct")
        if !correct.isHittable { app.swipeUp() }
        correct.tap()
        XCTAssertTrue(button("记住纠正").exists)
        capture("Correct")
        button("取消").tap()
        XCTAssertTrue(app.buttons["取消"].waitForNonExistence(timeout:5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(button("life.chat").isHittable)
        tab("任务")
        XCTAssertTrue(button("finance.today.summary").exists)
        capture("Return")
    }
}
