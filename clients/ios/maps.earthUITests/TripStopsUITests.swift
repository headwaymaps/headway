import XCTest

/// Editing a trip's stops: inserting, reordering, and removing them. Plans against the live server.
final class TripStopsUITests: XCTestCase {
  let app = XCUIApplication()

  override func setUpWithError() throws {
    continueAfterFailure = false
    app.launch()
    // Pike Place Market to the Space Needle, by bike.
    XCUIDevice.shared.system.open(
      URL(
        string:
          "mapsearth:///directions/bicycle/openstreetmap%3Avenue%3Away%2F12903132/openstreetmap%3Avenue%3Away%2F363400641"
      )!)
    XCTAssert(addStopButton.waitForExistence(timeout: 30))
    assertStops(["Pike Place Market", "Space Needle"])
  }

  func testDraggingAddStopInsertsThereOnceTapped() throws {
    drag(newStopHandle, to: stopHandles[1])
    XCTAssertFalse(isSearching, "dropping it shouldn't open search")

    addStop("Seattle Aquarium")
    assertStops(["Pike Place Market", "Seattle Aquarium", "Space Needle"])
    let y = addStopButton.frame.midY
    XCTAssert(
      stopFields[1].frame.midY < y && y < stopFields[2].frame.midY,
      "Add stop should stay just below the stop it added")
  }

  func testTappingAddAStopAddsAfterTheEnd() throws {
    addStop("Seattle Aquarium")
    assertStops(["Pike Place Market", "Space Needle", "Seattle Aquarium"])
  }

  func testDraggingAStopReordersIt() throws {
    drag(stopHandles[1], to: stopHandles[0])
    assertStops(["Space Needle", "Pike Place Market"])
  }

  func testRemovingAStop() throws {
    addStop("Seattle Aquarium")
    removeButtons[1].tap()
    assertStops(["Pike Place Market", "Seattle Aquarium"])
  }

  // MARK: Helpers

  private var stopFields: [XCUIElement] {
    app.buttons.matching(identifier: "stop").allElementsBoundByIndex.sorted {
      $0.frame.minY < $1.frame.minY
    }
  }

  /// The stops' names, top to bottom.
  private var stops: [String] {
    stopFields.map { field in
      let label = field.label
      return ["From:", "To:"].reduce(label) { $0.replacingOccurrences(of: $1, with: "") }
        .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
  }

  private var stopHandles: [XCUIElement] {
    app.descendants(matching: .any).matching(identifier: "reorder-stop").allElementsBoundByIndex
      .sorted { $0.frame.minY < $1.frame.minY }
  }

  private var newStopHandle: XCUIElement {
    app.descendants(matching: .any).matching(identifier: "reorder-new-stop").firstMatch
  }

  private var addStopButton: XCUIElement { app.buttons["Add stop"] }

  private var removeButtons: [XCUIElement] {
    app.buttons.matching(identifier: "Remove stop").allElementsBoundByIndex.sorted {
      $0.frame.minY < $1.frame.minY
    }
  }

  private var isSearching: Bool { app.staticTexts["Add a Stop"].waitForExistence(timeout: 1) }

  private func drag(_ handle: XCUIElement, to target: XCUIElement) {
    handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
      forDuration: 0.5,
      thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  private func addStop(_ query: String) {
    addStopButton.tap()
    XCTAssert(isSearching)
    let field = app.textFields.firstMatch
    XCTAssert(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(query)
    let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", query))
      .firstMatch
    XCTAssert(result.waitForExistence(timeout: 20))
    result.tap()
    XCTAssert(waitFor { self.stops.contains(query) }, "\(stops)")
  }

  private func assertStops(
    _ expected: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssert(waitFor { self.stops == expected }, "\(stops)", file: file, line: line)
  }

  private func waitFor(_ condition: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    return condition()
  }
}
