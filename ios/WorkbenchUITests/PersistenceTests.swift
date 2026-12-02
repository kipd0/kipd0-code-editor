import XCTest

final class PersistenceTests: XCTestCase {
    func testEditSaveAndRestore() {
        let app = XCUIApplication()
        app.launch()
        let project = "Offline-" + UUID().uuidString.prefix(8)
        func button(_ title: String) { app.buttons[title].firstMatch.tap() }
        func enter(_ name: String) {
            let field = app.alerts.textFields.firstMatch
            field.tap()
            field.typeText(name)
            app.alerts.buttons["Apply"].tap()
        }
        button("New Project")
        enter(project)
        button("Add item")
        button("New Folder")
        enter("Sources")
        button("Actions for Sources")
        button("New File")
        enter("main.swift")
        let source = app.textViews["source"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        source.tap()
        source.typeText("let answer = 42")
        button("Save")
        button("Projects")
        button(project)
        button("Sources")
        button("main.swift")
        XCTAssertEqual(source.value as? String, "let answer = 42")
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        XCTAssertEqual(source.value as? String, "let answer = 42")
    }
}
