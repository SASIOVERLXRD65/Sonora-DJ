import UIKit
import XCTest

@MainActor final class DJDragUITests: XCTestCase {
  private let app = XCUIApplication()
  private func find(_ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }
  private func require(
    _ id: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let predicate = NSPredicate(format: "label CONTAINS %@", expected)
    let condition = XCTNSPredicateExpectation(predicate: predicate, object: find(id))
    XCTAssertEqual(
      XCTWaiter.wait(for: [condition], timeout: 12), .completed,
      "\(id) expected \(expected), found \(find(id).label)", file: file, line: line)
  }
  private func drag(_ song: Int, _ side: Int) {
    let row = find("crate-row-\(song)")
    let platter = find("drop-deck-\(side)")
    XCTAssertTrue(row.waitForExistence(timeout: 12))
    XCTAssertTrue(row.isHittable)
    XCTAssertTrue(platter.isHittable)
    row.press(forDuration: 0.6, thenDragTo: platter)
  }
  func testManualDrop() {
    continueAfterFailure = false
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
    defer { XCUIDevice.shared.orientation = .portrait }
    app.launchArguments = ["-synthetic-crate"]
    app.launch()
    let open = find("open-crate")
    XCTAssertTrue(open.waitForExistence(timeout: 12))
    open.tap()
    drag(101, 0)
    require("deck-name-0", "Pulse 101")
    drag(102, 1)
    require("deck-name-1", "Pulse 102")
    find("transport-1").tap()
    require("transport-1", "暂停")
    let before = find("clock-1").label
    drag(103, 1)
    require("drop-notice", "暂停目标")
    require("deck-name-1", "Pulse 102")
    drag(103, 0)
    require("deck-name-0", "Pulse 103")
    XCTAssertNotEqual(before, find("clock-1").label)
    require("transport-1", "暂停")
    let row = find("crate-row-101")
    row.press(forDuration: 0.6, thenDragTo: find("drop-notice"))
    require("drop-notice", "取消")
    require("deck-name-0", "Pulse 103")
    let list = app.scrollViews.firstMatch
    if !find("crate-row-104").isHittable { list.swipeUp() }
    drag(104, 0)
    require("drop-notice", "未匹配音频")
    require("deck-name-0", "Pulse 103")
    if !find("crate-row-105").isHittable { list.swipeUp() }
    drag(105, 0)
    XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 8))
    app.alerts.firstMatch.buttons.firstMatch.tap()
    require("deck-name-0", "Pulse 103")
    require("transport-1", "暂停")
    find("transport-1").tap()
    require("transport-1", "播放")
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = tablet ? "iPad-drop" : "iPhone-drop"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    find("close-crate").tap()
    XCTAssertTrue(app.staticTexts["Pulse 103"].waitForExistence(timeout: 6))
  }
}
