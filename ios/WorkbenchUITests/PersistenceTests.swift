import XCTest

final class PersistenceTests: XCTestCase {
    func testTerminalFullscreenRestoresWorkbench() {
        let app = XCUIApplication()
        app.launch()
        continueAfterFailure = false
        let projects = app.buttons["Projects"].firstMatch
        if projects.waitForExistence(timeout: 3) { projects.tap() }
        let newProject = app.buttons["New Project"].firstMatch
        XCTAssertTrue(newProject.waitForExistence(timeout: 15), app.debugDescription)
        newProject.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Terminal-" + UUID().uuidString.prefix(8))
        app.alerts.buttons["Apply"].tap()
        XCTAssertTrue(projects.waitForExistence(timeout: 15))
        let terminal = app.webViews["terminal.alpine"].firstMatch
        if !terminal.isHittable {
            let development = app.buttons["Development Tools"].firstMatch
            XCTAssertTrue(development.waitForExistence(timeout: 10))
            development.tap()
        }
        XCTAssertTrue(terminal.waitForExistence(timeout: 10), app.debugDescription)
        let expand = app.buttons["Fullscreen Terminal"].firstMatch
        let exit = app.buttons["Exit Fullscreen Terminal"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 10), app.debugDescription)
        expand.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(projects.exists)
        XCTAssertTrue(terminal.isHittable)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Shell ready"), object: terminal)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed)
        terminal.tap()
        terminal.typeText("test -f /etc/alpine-release && mkdir sample && cd sample && touch proof && cd .. && ls sample | tr a-z A-Z\n")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "PROOF")).firstMatch.waitForExistence(timeout: 30))
        // Each terminal has an independent environment. Closing the second
        // shell must leave the first session and its environment intact.
        terminal.typeText("export TAB_MARKER=alive\n")
        let newTerminal = app.buttons["New terminal"].firstMatch
        XCTAssertTrue(newTerminal.waitForExistence(timeout: 10))
        newTerminal.tap()
        let secondTab = app.buttons["Terminal 2"].firstMatch
        XCTAssertTrue(secondTab.waitForExistence(timeout: 10))
        let secondTerminal = app.webViews["terminal.alpine"].firstMatch
        let secondReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Shell ready"), object: secondTerminal)
        XCTAssertEqual(XCTWaiter.wait(for: [secondReady], timeout: 45), .completed)
        secondTerminal.tap()
        secondTerminal.typeText("test -z \"$TAB_MARKER\" && printf '%s%s\\n' SECOND _OK\n")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "SECOND_OK")).firstMatch.waitForExistence(timeout: 30))
        app.buttons["Close terminal 2"].tap()
        XCTAssertTrue(app.buttons["Terminal 1"].firstMatch.waitForExistence(timeout: 10))
        let firstTerminal = app.webViews["terminal.alpine"].firstMatch
        firstTerminal.tap()
        firstTerminal.typeText("test \"$TAB_MARKER\" = alive && printf '%s%s\\n' FIRST _OK\n")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "FIRST_OK")).firstMatch.waitForExistence(timeout: 30))
        exit.tap()
        XCTAssertTrue(projects.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(expand.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(exit.exists)
        projects.tap()
    }

    func testEditSaveAndRestore() {
        let app = XCUIApplication()
        app.launch()
        let project = "Offline-" + UUID().uuidString.prefix(8)
        func button(_ title: String) {
            let control = app.buttons[title].firstMatch
            let ready = NSPredicate(format: "exists == true AND hittable == true AND enabled == true")
            let expectation = XCTNSPredicateExpectation(predicate: ready, object: control)
            guard XCTWaiter.wait(for: [expectation], timeout: 12) == .completed else {
                XCTFail("Could not activate \(title). \(app.debugDescription)")
                return
            }
            control.tap()
        }
        continueAfterFailure = false
        func enter(_ name: String) {
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
            field.tap()
            field.typeText(name)
            app.alerts.buttons["Apply"].tap()
        }
        button("New Project")
        enter(project)
        button("New Folder")
        enter("Sources")
        button("Sources")
        button("explorer.newFile")
        enter("main.swift")
        var source: XCUIElement { app.textViews["source"].firstMatch }
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        source.tap()
        source.typeText("let answer = 42")
        button("Save")
        button("explorer.newFile")
        enter("test.rs")
        XCTAssertTrue(app.buttons["Open tab main.swift"].waitForExistence(timeout: 8))
        let quickOpen = app.textFields["Search project files"]
        XCTAssertTrue(quickOpen.waitForExistence(timeout: 10))
        quickOpen.tap()
        quickOpen.typeText("main.sw")
        let match = app.buttons["quickOpen.result.Sources/main.swift"]
        XCTAssertTrue(match.waitForExistence(timeout: 10), app.debugDescription)
        match.tap()
        XCTAssertFalse(match.exists)
        XCTAssertEqual(source.value as? String, "let answer = 42")
        button("Projects")
        button(project)
        button("Sources")
        button("main.swift")
        XCTAssertEqual(source.value as? String, "let answer = 42")
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        XCTAssertEqual(source.value as? String, "let answer = 42")
        button("Command Palette")
        button("Toggle Comment")
        XCTAssertEqual(source.value as? String, "// let answer = 42")
        let saved = app.staticTexts["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        XCTAssertEqual(source.value as? String, "// let answer = 42")
        button("Command Palette")
        button("Go to Line")
        let line = app.textFields["Line number"]
        line.tap()
        line.typeText("1\n")
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: line)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed, app.debugDescription)
        XCTAssertEqual(source.value as? String, "// let answer = 42")

        button("Command Palette")
        button("Toggle Zen Mode")
        XCTAssertTrue(app.buttons["Exit Zen Mode"].waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "// let answer = 42")
        XCTAssertFalse(app.buttons["Projects"].exists)
        button("Exit Zen Mode")
        XCTAssertTrue(app.buttons["Projects"].waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "// let answer = 42")

        button("Settings")
        let autosave = app.switches["settings.autosave"]
        func setAutosave(_ enabled: Bool) {
            XCTAssertTrue(autosave.waitForExistence(timeout: 10))
            let value = enabled ? "1" : "0"
            if autosave.value as? String != value {
                // Some iPadOS versions expose both the form row and the trailing native switch.
                let nativeSwitch = autosave.switches.firstMatch
                let control = nativeSwitch.exists ? nativeSwitch : autosave
                XCTAssertTrue(control.isHittable && control.isEnabled, app.debugDescription)
                control.tap()
            }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: autosave)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, app.debugDescription)
        }
        setAutosave(false)
        button("Done")
        source.tap()
        source.typeText("x")
        XCTAssertTrue(app.staticTexts["Unsaved changes"].waitForExistence(timeout: 5), app.debugDescription)
        button("Projects")
        let prompt = app.alerts.containing(.button, identifier: "Discard Changes").firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(prompt.label == "Unsaved changes" || prompt.staticTexts["Unsaved changes"].exists, app.debugDescription)
        prompt.buttons["Cancel"].tap()
        XCTAssertTrue((source.value as? String)?.contains("x") == true)
        button("Projects")
        prompt.buttons["Discard Changes"].tap()
        button(project)
        button("Sources")
        button("main.swift")
        XCTAssertEqual(source.value as? String, "// let answer = 42")

        source.tap()
        source.typeText("manual")
        let manuallySaved = source.value as? String
        XCTAssertTrue(manuallySaved?.contains("manual") == true)
        XCTAssertTrue(app.staticTexts["Unsaved changes"].waitForExistence(timeout: 5), app.debugDescription)
        button("Projects")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), app.debugDescription)
        prompt.buttons["Save"].tap()
        button(project)
        button("Sources")
        button("main.swift")
        XCTAssertEqual(source.value as? String, manuallySaved)
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        XCTAssertEqual(source.value as? String, manuallySaved)
        button("Settings")
        XCTAssertTrue(autosave.waitForExistence(timeout: 10))
        XCTAssertEqual(autosave.value as? String, "0", app.debugDescription)
        setAutosave(true)
        button("Done")
    }

    func testGitWorkingAndStagedDiff() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        if app.buttons["Projects"].firstMatch.waitForExistence(timeout: 3) {
            app.buttons["Projects"].firstMatch.tap()
        }
        let project = "Git-" + UUID().uuidString.prefix(8)
        func tap(_ label: String, in buttons: XCUIElementQuery? = nil) {
            let control = (buttons ?? app.buttons)[label].firstMatch
            let ready = NSPredicate(format: "exists == true AND hittable == true AND enabled == true")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: control)],
                                          timeout: 20), .completed, label)
            control.tap()
        }
        func name(_ value: String) {
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(value)
            app.alerts.buttons["Apply"].tap()
        }
        tap("New Project")
        name(project)
        tap("explorer.newFile")
        name("notes.txt")
        let editor = app.textViews["source"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.tap()
        editor.typeText("offline Git test")
        tap("Projects")
        tap("Manage " + project)
        tap("Git Repository")
        tap("Initialize Repository")
        tap("Working diff")
        let patch = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "+offline Git test")).firstMatch
        XCTAssertTrue(patch.waitForExistence(timeout: 15))
        func closePreview() {
            let bar = app.navigationBars["notes.txt"]
            tap("Done", in: bar.buttons)
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bar)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        }
        closePreview()
        tap("Stage")
        tap("Staged diff")
        XCTAssertTrue(patch.waitForExistence(timeout: 15))
        closePreview()
        tap("Unstage")
        XCTAssertTrue(app.buttons["Working diff"].firstMatch.waitForExistence(timeout: 15))
    }
}
