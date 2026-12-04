import XCTest

final class FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        executionTimeAllowance = 900
    }

    private func launch(_ options: [String], language: String = "en", template: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-ui-test", "-AppleLanguages", "(\(language))",
                               "-AppleLocale", language == "en" ? "en_US" : language] + options
        if let template { app.launchEnvironment["BILL_TEMPLATE"] = template }
        app.launch()
    }

    private func button(_ id: String) -> XCUIElement { app.buttons.matching(identifier: id).firstMatch }

    private func tap(_ id: String, scroll: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let element = button(id)
        _ = element.waitForExistence(timeout: 3)
        let hittableBy = Date().addingTimeInterval(5)
        while !scroll && !(element.exists && element.isHittable) && Date() < hittableBy {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        if scroll {
            for _ in 0..<4 {
                if element.exists && element.isHittable { break }
                app.swipeUp()
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, id, file: file, line: line)
        element.tap()
    }

    private func add(_ name: String) {
        tap("home.add")
        let nameField = app.textFields.matching(identifier: "editor.name").firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        let field = app.textFields.matching(identifier: "editor.amount").firstMatch
        field.tap()
        field.typeText("12.50")
        tap("editor.save")
    }

    func testSeedPaymentAddEightAndNineThenShareAndPreviewTemplate() {
        launch(["-reset", "-seed", "-skip-first-paywall"], template: "BILL1:rent,video")
        XCTAssertTrue(app.staticTexts.matching(identifier: "home.title").firstMatch.waitForExistence(timeout: 6))
        let firstPay = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "bill.pay.")).firstMatch
        if !firstPay.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(firstPay.waitForExistence(timeout: 6))
        firstPay.tap()
        XCTAssertTrue(button("payment.undo").waitForExistence(timeout: 3))
        add("Water")
        add("Internet")
        add("Insurance")
        add("Ninth")
        XCTAssertTrue(app.staticTexts.matching(identifier: "paywall.title").firstMatch.waitForExistence(timeout: 6))
        tap("paywall.close")
        XCTAssertTrue(button("editor.close").waitForExistence(timeout: 12))
        XCTAssertEqual(app.textFields.matching(identifier: "editor.name").firstMatch.value as? String, "Ninth")
        tap("editor.close")
        tap("tab.subscriptions")
        tap("subscriptions.share")
        XCTAssertTrue(button("share.send").waitForExistence(timeout: 6))
        tap("share.close")
        tap("tab.settings")
        tap("settings.templates")
        XCTAssertTrue(app.staticTexts.matching(identifier: "templates.preview").firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.switches.matching(identifier: "templates.select.rent").firstMatch.exists)
        XCTAssertTrue(app.switches.matching(identifier: "templates.select.video").firstMatch.exists)
        XCTAssertEqual(app.alerts.count, 0)
    }

    func testFirstOpenOfferAppearsOnlyOnce() {
        launch(["-reset", "-seed", "-first-paywall"])
        XCTAssertTrue(button("paywall.close").waitForExistence(timeout: 6))
        tap("paywall.close")
        XCTAssertTrue(button("home.add").waitForExistence(timeout: 6))
        app.terminate()
        launch(["-seed"])
        XCTAssertTrue(button("home.add").waitForExistence(timeout: 6))
        XCTAssertFalse(button("paywall.close").exists)
    }

    func testHomeOpensAccountGroupsAndIncome() {
        launch(["-reset", "-seed", "-skip-first-paywall"])
        tap("home.accounts", scroll: true)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home.account.unassigned")
            .firstMatch.waitForExistence(timeout: 5))
        tap("home.income")
        XCTAssertTrue(app.staticTexts["income.title"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["income.name"].exists)
        tap("income.close")
        XCTAssertTrue(button("home.income").waitForExistence(timeout: 5))
    }

    func testForecastAndReconciliationRespectPremium() {
        launch(["-reset", "-seed", "-skip-first-paywall"])
        tap("home.forecast")
        XCTAssertTrue(app.staticTexts["forecast.timeline"].firstMatch.waitForExistence(timeout: 5))
        tap("forecast.next")
        XCTAssertTrue(button("paywall.close").waitForExistence(timeout: 6))
        tap("paywall.close")
        tap("forecast.close")
        tap("tab.settings")
        tap("settings.reconcile")
        XCTAssertFalse(button("reconcile.choose").exists)
        tap("reconcile.unlock")
        XCTAssertTrue(button("paywall.close").waitForExistence(timeout: 6))
    }

    func testReconciliationPreviewAppliesAndUndoesSplitPayment() {
        launch(["-reset", "-seed", "-store-demo", "-feature-demo", "-skip-first-paywall"])
        tap("tab.settings")
        tap("settings.reconcile")
        XCTAssertTrue(button("reconcile.apply").waitForExistence(timeout: 6))
        tap("reconcile.apply")
        XCTAssertTrue(button("reconcile.undo").waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "reconcile.usedRow").firstMatch.exists)
        XCTAssertFalse(button("reconcile.apply").exists)
        tap("reconcile.undo")
        XCTAssertTrue(button("reconcile.apply").waitForExistence(timeout: 6))
    }

    func testReviewDemo() {
        launch(["-reset", "-seed", "-first-paywall"])
        XCTAssertTrue(app.staticTexts["paywall.title"].firstMatch.waitForExistence(timeout: 12))
        sleep(2)
        tap("paywall.close")
        XCTAssertTrue(app.staticTexts["home.title"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["home.hero"].firstMatch.waitForExistence(timeout: 8))
        sleep(2)

        tap("home.add")
        XCTAssertTrue(app.staticTexts["editor.title"].firstMatch.waitForExistence(timeout: 8))
        let billName = "Cloud Backup"
        enterReviewText(billName, in: "editor.name")
        enterReviewText("12.50", in: "editor.amount")
        sleep(2)
        tap("editor.save")
        XCTAssertTrue(button("home.add").waitForExistence(timeout: 8))
        sleep(2)

        tap("tab.subscriptions")
        XCTAssertTrue(app.staticTexts["subscriptions.title"].firstMatch.waitForExistence(timeout: 8))
        let renewal = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "subscription.detail.")).firstMatch
        revealForReview(renewal)
        sleep(2)
        renewal.tap()
        expectReviewText("detail.name", billName)
        expectReviewText("detail.amount.bill.due", "$12.50")
        sleep(2)

        tap("detail.partial")
        enterReviewText("5.00", in: "operation.amount")
        sleep(2)
        tap("operation.confirm", scroll: true)
        expectReviewText("detail.amount.bill.paid", "$5.00")
        expectReviewText("detail.amount.bill.balance", "$7.50")
        sleep(2)
        tap("detail.pay")
        expectReviewText("detail.amount.bill.paid", "$12.50")
        expectReviewText("detail.amount.bill.balance", "$0.00")
        sleep(2)
        let payments = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "detail.undo."))
        revealForReview(payments.element(boundBy: 1))
        sleep(2)
        tap("detail.close")

        tap("tab.bills")
        tap("home.forecast")
        XCTAssertTrue(app.staticTexts["forecast.status.USD"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["forecast.timeline"].firstMatch.waitForExistence(timeout: 8))
        sleep(2)
        tap("forecast.jump")
        revealForReview(app.descendants(matching: .any)["forecast.shortageDay.USD"].firstMatch)
        sleep(3)
        revealForReview(button("forecast.close"), upward: false)
        tap("forecast.close")

        app.terminate()
        launch(["-seed", "-store-demo", "-feature-demo", "-skip-first-paywall"])
        tap("tab.settings")
        tap("settings.reconcile")
        XCTAssertTrue(app.staticTexts["reconcile.preview"].firstMatch.waitForExistence(timeout: 8))
        let transactions = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "reconcile.row."))
        revealForReview(transactions.element(boundBy: 1))
        sleep(3)
        tap("reconcile.apply")
        revealForReview(app.staticTexts["reconcile.message"].firstMatch, upward: false)
        revealForReview(app.descendants(matching: .any)["reconcile.usedRow"].firstMatch)
        sleep(3)
        revealForReview(button("reconcile.close"), upward: false)
        tap("reconcile.close")

        app.terminate()
        launch(["-seed", "-skip-first-paywall"])
        tap("tab.settings")
        let upgrade = button("settings.pro")
        revealForReview(upgrade)
        sleep(2)
        upgrade.tap()
        XCTAssertTrue(app.staticTexts["paywall.title"].firstMatch.waitForExistence(timeout: 8))
        sleep(2)
        revealForReview(button("paywall.buy"))
        sleep(3)
        revealForReview(button("paywall.close"), upward: false)
        tap("paywall.close")
        XCTAssertTrue(upgrade.waitForExistence(timeout: 8))
        sleep(2)
        XCTAssertTrue(upgrade.isHittable)
        XCTAssertFalse(button("paywall.close").exists)
    }

    private func enterReviewText(_ text: String, in id: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), id, file: file, line: line)
        field.tap()
        field.typeText(text)
    }

    private func expectReviewText(_ id: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let match = app.staticTexts.matching(identifier: id)
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 8), "\(id) should show \(label)", file: file, line: line)
    }

    private func revealForReview(_ target: XCUIElement, upward: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<5 {
            if target.waitForExistence(timeout: 1) && target.isHittable { return }
            if upward { app.swipeUp(velocity: .slow) }
            else { app.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 6) && target.isHittable, file: file, line: line)
    }

    private func shot(_ name: String) throws {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let env = ProcessInfo.processInfo.environment
        if let path = env["SHOTS_DIR"] ?? env["TEST_RUNNER_SHOTS_DIR"] {
            do {
                let root = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try screenshot.pngRepresentation.write(to: root.appendingPathComponent(name + ".png"))
            } catch {
                let note = XCTAttachment(string: "Use the named xcresult attachment.")
                note.lifetime = .keepAlways
                add(note)
            }
        }
    }

    func testStoreScreenshots() throws {
        for language in ["en", "zh-Hans", "zh-Hant", "ja"] {
            let prefix = "store-\(language)-"
            launch(["-reset", "-seed", "-store-demo", "-feature-demo", "-skip-first-paywall"], language: language)
            tap("home.forecast")
            XCTAssertTrue(app.staticTexts["forecast.status.USD"].firstMatch.isHittable)
            XCTAssertTrue(app.staticTexts["forecast.timeline"].firstMatch.isHittable)
            let shortage = app.descendants(matching: .any).matching(identifier: "forecast.shortageDay.USD").firstMatch
            XCTAssertTrue(shortage.isHittable)
            try shot(prefix + "01-forecast")
            tap("forecast.close")
            tap("tab.settings")
            tap("settings.reconcile")
            XCTAssertTrue(button("reconcile.apply").waitForExistence(timeout: 6))
            XCTAssertTrue(app.staticTexts["reconcile.preview"].firstMatch.isHittable)
            let transaction = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "reconcile.row.")).firstMatch
            XCTAssertTrue(transaction.isHittable)
            try shot(prefix + "02-reconcile")
            app.terminate()
            launch(["-reset", "-seed", "-store-demo", "-skip-first-paywall"], language: language)
            let add = button("home.add")
            XCTAssertTrue(add.waitForExistence(timeout: 6))
            let history = button("home.history")
            for _ in 0..<3 where !history.isHittable || history.frame.maxY + 8 > add.frame.minY {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(history.isHittable)
            XCTAssertLessThanOrEqual(history.frame.maxY + 8, add.frame.minY)
            try shot(prefix + "03-home")
            tap("home.add")
            XCTAssertTrue(button("editor.save").waitForExistence(timeout: 6))
            try shot(prefix + "04-add")
            tap("editor.close")
            tap("tab.settings")
            tap("settings.notifications")
            XCTAssertTrue(button("notifications.close").waitForExistence(timeout: 6))
            XCTAssertTrue(app.staticTexts.matching(identifier: "notifications.upcoming").firstMatch.exists)
            let reminder = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "notifications.bill.")).firstMatch
            XCTAssertTrue(reminder.waitForExistence(timeout: 6))
            try shot(prefix + "05-reminders")
            tap("notifications.close")
            tap("tab.subscriptions")
            tap("subscriptions.annual", scroll: true)
            XCTAssertTrue(button("report.close").waitForExistence(timeout: 6))
            for category in ["video", "music", "cloud", "fitness"] {
                let label = app.staticTexts.matching(identifier: "report.category." + category).firstMatch
                XCTAssertTrue(label.isHittable, category)
            }
            try shot(prefix + "06-stats")
            app.terminate()
            launch(["-seed", "-store-demo", "-first-paywall"], language: language)
            XCTAssertTrue(button("paywall.close").waitForExistence(timeout: 6))
            try shot(prefix + "07-paywall")
            app.terminate()
        }
    }
}
