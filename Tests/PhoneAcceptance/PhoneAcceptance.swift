import XCTest

/// This test launches the actual prebuilt simulator app by identifier. The
/// XcodeGen host is empty and never substitutes for the shipping screens.
@MainActor
final class PhoneAcceptance: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: A01Configuration.bundleID)
    private let title = "A01 Garden"
    private let tabs = ["任务", "日历", "记账", "复盘"]

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func find(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 6) {
        if !element.waitForExistence(timeout: timeout) {
            capture("Unavailable-" + label)
            XCTFail("找不到 \(label)\n\(app.debugDescription)")
        }
    }

    private func button(_ id: String) -> XCUIElement {
        let element = app.buttons.matching(identifier: id).firstMatch
        find(element, id)
        return element
    }

    private func tab(_ name: String) -> XCUIElement {
        let candidates = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name))
        let tab = candidates.allElementsBoundByIndex.first { $0.frame.midY > app.frame.height * 0.82 && $0.isHittable }
        guard let tab else {
            XCTFail("找不到底栏入口 \(name)\n\(app.debugDescription)")
            return app.buttons[name]
        }
        return tab
    }

    func testTodayAndFourModules() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let isolated = A01Configuration.dataPath + "/Library/Application Support/A01-" + UUID().uuidString
        app.launchEnvironment["LIFEOS_PREVIEW_DATA_DIR"] = isolated
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-transactionDraft", ""]
        app.launch()
        defer { app.terminate() }
        let summary = app.buttons["finance.today.summary"]
        find(summary, "今日财务摘要", timeout: 30)
        XCTAssertTrue(summary.label.contains("今日支出"))
        XCTAssertTrue(summary.label.contains("0.00"))
        let row = button("finance.today.add")
        XCTAssertEqual(summary.frame.midY, row.frame.midY, accuracy: 2)
        let positions = tabs.map { tab($0).frame.midX }
        XCTAssertEqual(positions.sorted(), positions)
        XCTAssertEqual(Set(positions).count, 4)
        capture("A01-01-Today")

        button("添加任务").tap()
        let field = app.textFields.firstMatch
        find(field, "直接新增任务")
        field.tap()
        field.typeText(title)
        button("添加").tap()
        let task = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        find(task, "任务回读")
        let taskY = task.frame.minY
        capture("A01-02-Task")
        button("finance.today.add").tap()
        find(app.buttons["entryNext"], "记账键盘")
        button("清空").tap()
        button("3").tap()
        button("5").tap()
        button("entryNext").tap()
        find(app.staticTexts["一级分类"], "分类")
        button("餐饮").tap()
        button("外卖").tap()
        capture("A01-03-NewEntry")
        button("saveTransaction").tap()
        XCTAssertTrue(app.buttons["saveTransaction"].waitForNonExistence(timeout: 6))
        find(summary, "保存后仍在今天")
        XCTAssertTrue(summary.label.contains("35.00"), summary.label)
        XCTAssertEqual(task.frame.minY, taskY, accuracy: 3)
        if app.buttons["关闭提示"].exists { app.buttons["关闭提示"].tap() }
        capture("A01-04-TodayAfterEntry")
        tab("日历").tap()
        find(app.buttons["上一页"], "日历")
        capture("A01-05-Calendar")
        tab("记账").tap()
        find(app.buttons["addTransaction"], "账本明细")
        capture("A01-06-Ledger")
        app.segmentedControls.buttons["统计"].tap()
        find(app.segmentedControls["statsMetric"], "统计")
        capture("A01-07-Stats")
        tab("复盘").tap()
        find(app.staticTexts["综合复盘"], "综合复盘")
        find(app.buttons["life.chat"], "AI 对话")
        find(app.buttons["reviewSettings"], "关于我")
        capture("A01-08-Review")
        tab("任务").tap()
        find(summary, "回到今天")
        summary.tap()
        find(app.buttons["addTransaction"], "金额直达明细")
        app.terminate()
        app.launch()
        find(summary, "重开后财务摘要", timeout: 20)
        XCTAssertTrue(summary.label.contains("35.00"))
        find(task, "重开后任务")
        capture("A01-09-Relaunch")

        // Editing in place keeps the same SwiftData object and row order.
        // Check both retained pages before a month change can refresh the query.
        func checkMonthExpense(_ amount: String) {
            let metric = app.descendants(matching: .any).matching(
                NSPredicate(format: "label == %@ AND value CONTAINS %@", "当月支出", amount)
            ).firstMatch
            find(metric, "当月支出 \(amount)")
        }
        tab("记账").tap()
        checkMonthExpense("35.00")
        button("todayExpenseToggle").tap()
        button("todayExpenseRow").tap()
        find(app.navigationBars["编辑账目"], "编辑原账目")
        button("清空").tap()
        button("3").tap()
        button("8").tap()
        button("entryNext").tap()
        find(app.staticTexts["一级分类"], "保留原分类")
        button("entryNext").tap()
        button("saveTransaction").tap()
        XCTAssertTrue(app.buttons["saveTransaction"].waitForNonExistence(timeout: 6))
        checkMonthExpense("38.00")
        XCTAssertTrue(button("todayExpenseToggle").label.contains("38.00"))
        if app.buttons["关闭提示"].exists { app.buttons["关闭提示"].tap() }
        tab("任务").tap()
        find(summary, "修改后回到今天")
        XCTAssertTrue(summary.label.contains("38.00"), summary.label)
        tab("记账").tap()
        checkMonthExpense("38.00")
        button("上个月").tap()
        find(app.staticTexts["本月暂无记录"], "上月为空")
        checkMonthExpense("0.00")
        button("下个月").tap()
        checkMonthExpense("38.00")
        capture("A01-10-EditedAfterMonthChange")
    }
}
