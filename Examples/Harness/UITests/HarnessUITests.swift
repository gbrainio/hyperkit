import XCTest

/// Taps (on a Mac, clicks) through every kind of screen the fixtures make,
/// and on each one reached asserts three things:
///
/// 1. the page was told what the app drew (`data-shell-drawn`), and it is
///    the set this platform draws for that screen;
/// 2. there is a way out the app drew (‹, ✕, Done, a tab), found by its
///    accessibility identifier, never a page's own link;
/// 3. the way out works: tapped, the screen before is back.
///
/// Every tap is a real one, through the accessibility tree, as a person's
/// finger or pointer would land: no page script clicks anything.
final class HarnessUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        sees("index", home)
    }

    // MARK: - What each platform draws

    #if os(macOS)
    private let home = "bar title sidebar tabs add"
    private let pushed = "bar title back"
    private let menuPage = "bar title title-menu back"
    private let inPlace = "bar title back tabs add"
    private let inPlaceRow = "bar title back sidebar tabs add"
    private let barePage = "bar title back"
    private let sheetWithItem = "bar title close action"
    #else
    private let home = "bar title tabs add action"
    private let pushed = "bar title back"
    private let menuPage = "bar title title-menu back"
    private let inPlace = "bar title back tabs add action"
    private let inPlaceRow = "bar title back tabs add" // a phone pushes a sidebar's row
    private let barePage = "bar back"
    private let sheetWithItem = "bar title close action"
    #endif
    private let presented = "bar title close"

    // MARK: - The walks

    func testAPushChainHasBackOnEveryScreen() {
        open("Push one")
        sees("push-1", pushed)
        open("Push two")
        sees("push-2", "bar title back action")
        leave(by: "shell.back", to: "push-1", pushed)
        leave(by: "shell.back", to: "index", home)
    }

    func testASheetAndItsFlowHaveClose() {
        open("Open sheet")
        sees("sheet", presented)
        open("Next step")
        sees("sheet-2", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testASheetWithItsOwnCloseIsClosedByIt() {
        open("Sheet with own close")
        sees("sheet-close", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testASheetWithAnItemKeepsItsClose() {
        open("Sheet with item")
        sees("sheet-item", sheetWithItem)
        XCTAssertTrue(element("shell.item.action").waitForExistence(timeout: 5), "the page's item is drawn")
        leave(by: "shell.close", to: "index", home)
    }

    func testAPopoverHasClose() {
        open("Open popover")
        sees("popover", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testAFitSheetHasClose() {
        open("Fit sheet")
        sees("fit", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testASheetAResponseAskedForHasClose() {
        open("Sheet by response")
        sees("answer", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testAFlowsLandingOnTheRootHasBack() {
        open("Open sheet")
        sees("sheet", presented)
        open("Finish")
        sees("landed", "bar title back")
        leave(by: "shell.back", to: "index", home)
    }

    func testATitleMenuChoiceAndItsWayBack() {
        open("Menu page")
        sees("menu", menuPage)
        let title = element("shell.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.press()
        #if os(macOS)
        let choice = app.menuItems["Landed"]
        #else
        let choice = app.buttons["Landed"]
        #endif
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the title's menu opened")
        choice.press()
        sees("landed", "bar title back")
        leave(by: "shell.back", to: "index", home)
    }

    func testATitlePopoverClosesWithATapOutsideAndEscape() {
        open("Switcher host")
        sees("switcher-host", pushed)
        let title = element("shell.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.press()
        sees("switcher", "-")
        #if os(macOS)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        #else
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        #endif
        gone("switcher")
        #if os(macOS)
        title.press()
        sees("switcher", "-")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).click()
        gone("switcher")
        #endif
        leave(by: "shell.back", to: "index", home)
    }

    func testALinkThatStaysInPlaceOnTheRootHasBack() {
        open("Archive in place")
        sees("archive", inPlace)
        leave(by: "shell.back", to: "index", home)
        open("Bare in place")
        sees("bare", barePage)
        leave(by: "shell.back", to: "index", home)
    }

    func testASidebarRowHasBack() {
        open("Inbox row")
        sees("inbox", inPlaceRow)
        leave(by: "shell.back", to: "index", home)
    }

    func testASheetFromAPopoverRisesOnceThePopoverHasGone() {
        open("Open popover")
        sees("popover", presented)
        open("New sheet from popover")
        sees("new", presented)
        gone("popover")
        leave(by: "shell.close", to: "index", home)
    }

    func testAPopoverFromASheetStandsOverIt() {
        open("Open sheet")
        sees("sheet", presented)
        open("Popover from sheet")
        sees("popover", presented)
        leave(by: "shell.close", to: "sheet", presented)
        leave(by: "shell.close", to: "index", home)
    }

    #if os(iOS)
    func testARootWithNoHeaderIsTheTabsAndItsInPlacePageHasBack() {
        let lists = app.buttons["Lists"].firstMatch
        XCTAssertTrue(lists.waitForExistence(timeout: 5), "the tab bar is drawn")
        lists.tap()
        sees("lists", "tabs")
        open("Bare in place")
        sees("bare", barePage)
        leave(by: "shell.back", to: "lists", "tabs")
    }
    #endif

    #if os(macOS)
    /// A click with Command held on a link that says sheet, in an app that
    /// opens no windows: a sheet, as the link says (it loaded in place).
    func testACommandClickOpensAsTheLinkSays() {
        let link = app.webViews.links["Open sheet"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCUIElement.perform(withKeyModifiers: .command) { link.click() }
        sees("sheet", presented)
        leave(by: "shell.close", to: "index", home)
    }

    func testEscapeClosesASheetAndAPopover() {
        open("Open sheet")
        sees("sheet", presented)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        sees("index", home)
        gone("sheet")
        open("Open popover")
        sees("popover", presented)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        gone("popover")
    }

    /// Done takes a click anywhere in its capsule, not only on its glyph.
    func testDoneTakesAClickOffItsCentre() {
        open("Open sheet")
        sees("sheet", presented)
        let done = wayOut("shell.close")
        done.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.2)).click()
        sees("index", home)
        gone("sheet")
    }
    #endif

    // MARK: - Helpers

    /// The page says what it was told: "<page>: <roles>".
    private func sees(_ page: String, _ roles: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = "\(page): \(roles)"
        if app.staticTexts[text].waitForExistence(timeout: 20) { return }
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", page + ":"))
            .allElementsBoundByIndex.map(\.label)
        XCTFail("expected “\(text)”, the page says \(said)", file: file, line: line)
    }

    private func gone(_ page: String, file: StaticString = #filePath, line: UInt = #line) {
        let readout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", page + ":")).firstMatch
        let deadline = Date().addingTimeInterval(10)
        while readout.exists, Date() < deadline { usleep(100_000) }
        XCTAssertFalse(readout.exists, "\(page) is still on screen", file: file, line: line)
    }

    /// Taps a link in the page in view.
    private func open(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        // The newest web view's: a lane not showing is still in the tree
        // that a UI test reads.
        let links = app.webViews.links.matching(identifier: name) // its words: label or title
        XCTAssertTrue(links.firstMatch.waitForExistence(timeout: 10), "no link “\(name)”", file: file, line: line)
        let all = links.allElementsBoundByIndex
        (all.last(where: \.isHittable) ?? all.last!).press()
    }

    /// A control the app drew, by its identifier: a button, else anything
    /// (a title with no link is words). Typed queries first: walking every
    /// element of a web page's tree on a Mac takes many seconds.
    private func element(_ id: String) -> XCUIElement {
        let button = app.buttons.matching(identifier: id).firstMatch
        if button.waitForExistence(timeout: 3) { return button }
        #if os(macOS)
        let menu = app.menuButtons.matching(identifier: id).firstMatch
        if menu.exists { return menu }
        let popUp = app.popUpButtons.matching(identifier: id).firstMatch
        if popUp.exists { return popUp }
        #endif
        return app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The way out the app drew: the top one that can be tapped. On an
    /// iPhone a pushed screen's ‹ is the system's own.
    private func wayOut(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let deadline = Date().addingTimeInterval(10)
        repeat {
            let ours = app.buttons.matching(identifier: id).allElementsBoundByIndex.filter(\.isHittable)
            if let top = ours.last { return top }
            #if os(iOS)
            if id == "shell.back" {
                let system = app.navigationBars.buttons["BackButton"]
                if system.exists, system.isHittable { return system }
            }
            #endif
            usleep(150_000)
        } while Date() < deadline
        XCTFail("no way out drawn (\(id))", file: file, line: line)
        return element(id)
    }

    /// Takes the way out and asserts the screen before is back.
    private func leave(by id: String, to page: String, _ roles: String, file: StaticString = #filePath, line: UInt = #line) {
        wayOut(id, file: file, line: line).press()
        sees(page, roles, file: file, line: line)
    }
}

extension XCUIElement {
    /// A tap on a phone, a click on a Mac.
    func press() {
        #if os(macOS)
        click()
        #else
        tap()
        #endif
    }
}
