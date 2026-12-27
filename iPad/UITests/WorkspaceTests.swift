import XCTest

final class WorkspaceTests: XCTestCase {
  @MainActor func testBufferHashtags() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let edit = app.buttons["editHashtags"].firstMatch
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    edit.tap()
    let draft = app.textFields["Add hashtag"]
    draft.tap()
    draft.typeText("Planning")
    app.buttons["Add"].firstMatch.tap()
    app.buttons["Done"].firstMatch.tap()
    let chip = app.buttons["headerTag.planning"].firstMatch
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    chip.tap()
    let grouping = app.switches["Group by Hashtag"].firstMatch
    XCTAssertEqual(grouping.value as? String, "0")
    grouping.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertEqual(grouping.value as? String, "1")
    let direction = app.buttons["Sort direction"].firstMatch
    XCTAssertTrue(direction.waitForExistence(timeout: 3))
    XCTAssertEqual(direction.value as? String, "Ascending")
    direction.tap()
    XCTAssertEqual(direction.value as? String, "Descending")
    XCTAssertEqual(grouping.value as? String, "1")
    edit.tap()
    app.buttons["toggleTag.planning"].firstMatch.tap()
    if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
    XCTAssertTrue(app.staticTexts["Saved locally"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    XCTAssertFalse(chip.exists)
  }

  @MainActor func testBufferRoundTrip() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.tap()
    editor.typeText("First note")
    app.buttons["New Buffer"].firstMatch.tap()
    editor.tap()
    editor.typeText("Second note")
    XCTAssertTrue(app.staticTexts["Saved locally"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["1 line · 2 words · 11 characters"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Plain Text · 11B"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["bufferSyncState"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(editor.value as? String, "Second note")
    app.staticTexts["Buffer 1"].firstMatch.tap()
    XCTAssertEqual(editor.value as? String, "First note")
    XCTAssertTrue(app.staticTexts["1 line · 2 words · 10 characters"].waitForExistence(timeout: 5))
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "Buffer status"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  @MainActor func testSwitchBufferToolbar() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let new = app.buttons["New Buffer"].firstMatch
    let switcher = app.buttons["Switch Buffer"].firstMatch
    let assistant = app.buttons["Assistant"].firstMatch
    XCTAssertGreaterThan(switcher.frame.midX, new.frame.midX)
    XCTAssertLessThan(switcher.frame.midX, assistant.frame.midX)
    editor.tap()
    editor.typeText("First note")
    new.tap()
    switcher.tap()
    let original = app.buttons["Buffer 1"].firstMatch
    XCTAssertTrue(original.waitForExistence(timeout: 4))
    original.tap()
    XCTAssertEqual(editor.value as? String, "First note")
  }

  @MainActor func testJSONLinesValidationIdentifiesBadRecord() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.tap()
    editor.typeText("123\ninvalid\ntrue")
    app.buttons["languagePicker"].firstMatch.tap()
    app.buttons["JSON Lines"].firstMatch.tap()
    app.buttons["Buffer Options"].firstMatch.tap()
    app.buttons["Validate JSON Lines"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Line 2"].waitForExistence(timeout: 10))
    app.buttons["Done"].firstMatch.tap()
    XCTAssertEqual(editor.value as? String, "123\ninvalid\ntrue")
  }

  @MainActor func testLocalHTMLPreview() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    app.buttons["languagePicker"].firstMatch.tap()
    app.buttons["HTML"].firstMatch.tap()
    let source = "<p>Local preview</p>"
    editor.tap()
    editor.typeText(source)
    app.buttons["Buffer Options"].firstMatch.tap()
    app.buttons["HTML Preview"].firstMatch.tap()
    XCTAssertTrue(app.webViews.staticTexts["Local preview"].firstMatch.waitForExistence(timeout: 10))
    app.buttons["Done"].firstMatch.tap()
    XCTAssertEqual(editor.value as? String, source)
  }

  @MainActor func testTablePreviewUsesBufferType() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.tap()
    editor.typeText("City,State")
    for type in ["CSV", "TSV"] {
      app.buttons["languagePicker"].firstMatch.tap()
      app.buttons[type].firstMatch.tap()
      app.buttons["Buffer Options"].firstMatch.tap()
      app.buttons["Table Preview"].firstMatch.tap()
      let preview = app.scrollViews["tablePreview"].firstMatch
      XCTAssertTrue(preview.waitForExistence(timeout: 5))
      let expected = type == "CSV" ? "State" : "City,State"
      XCTAssertTrue(preview.staticTexts[expected].firstMatch.exists)
      app.buttons["Done"].firstMatch.tap()
      XCTAssertEqual(editor.value as? String, "City,State")
    }
  }

  @MainActor func testBufferMenuAndSettings() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let language = app.buttons["languagePicker"].firstMatch
    XCTAssertLessThan(language.frame.midY, editor.frame.minY)
    let gear = app.buttons["openSettings"].firstMatch
    XCTAssertGreaterThan(gear.frame.midY, editor.frame.maxY)
    gear.tap()
    XCTAssertTrue(app.buttons["Connections"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["General"].firstMatch.tap()
    XCTAssertTrue(app.switches["Reopen last buffer"].firstMatch.exists)
    XCTAssertTrue(editor.isHittable)
    app.buttons["Done"].firstMatch.tap()
    XCTAssertEqual(app.buttons.matching(identifier: "New Buffer").count, 1)
    app.buttons["Buffer Options"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 3))
    for label in ["Appearance", "Connections", "Storage", "Hide Quick Access", "Move to Recently Deleted"] {
      XCTAssertFalse(app.buttons[label].firstMatch.exists)
    }
    XCTAssertLessThan(app.buttons["Delete"].firstMatch.frame.midY,
                      app.buttons["Recently Deleted"].firstMatch.frame.midY)
    for title in ["Previous Buffer", "Next Buffer", "Delete Permanently"] {
      XCTAssertFalse(app.buttons[title].firstMatch.exists && app.buttons[title].firstMatch.isHittable)
    }
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Move this buffer to Recently Deleted?"].firstMatch.waitForExistence(timeout: 3))
  }

  @MainActor func testSpellingPreferenceAndBlocksAfterReopening() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Editor"].firstMatch.tap()
    let spelling = app.switches["Check spelling as you type"].firstMatch
    XCTAssertEqual(spelling.value as? String, "0")
    spelling.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertEqual(spelling.value as? String, "1")
    app.buttons["Done"].firstMatch.tap()
    let editor = app.textViews["editor"]
    editor.tap()
    editor.typeText("first")
    app.buttons["New Block"].firstMatch.tap()
    editor.typeText("second")
    XCTAssertEqual(editor.value as? String, "first\nsecond")
    XCTAssertTrue(app.staticTexts["Saved locally"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.035)).tap()
    editor.typeKey("a", modifierFlags: [.command, .shift])
    app.typeText("updated")
    let selectedFirst = editor.value as? String == "updated\nsecond"
    XCTAssertEqual(editor.value as? String, selectedFirst ? "updated\nsecond" : "first\nupdated")
    editor.typeKey("b", modifierFlags: [.command, .shift])
    editor.typeText("third")
    XCTAssertEqual(editor.value as? String, selectedFirst ? "updated\nthird\nsecond" : "first\nupdated\nthird")
  }

  @MainActor func testLineNumbers() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Editor"].firstMatch.tap()
    let toggle = app.switches["Show line numbers"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "0")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertEqual(toggle.value as? String, "1")
    app.buttons["Done"].firstMatch.tap()
    let editor = app.textViews["editor"]
    editor.tap()
    let source = "First line\nSecond line\n\nCurrent line"
    editor.typeText(source)
    XCTAssertEqual(editor.value as? String, source)
    let preview = XCTAttachment(screenshot: app.screenshot())
    preview.name = "Line numbers"
    preview.lifetime = .keepAlways
    add(preview)
  }

  @MainActor func testEditorFontPreference() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    func openEditorSettings() {
      XCTAssertTrue(app.buttons["openSettings"].firstMatch.waitForExistence(timeout: 10))
      app.buttons["openSettings"].firstMatch.tap()
      app.buttons["Editor"].firstMatch.tap()
    }
    openEditorSettings()
    app.buttons["Font, JetBrains Mono"].firstMatch.tap()
    app.buttons["Source Code Pro"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Font, Source Code Pro"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["Done"].firstMatch.tap()
    app.terminate()
    app.launch()
    openEditorSettings()
    XCTAssertTrue(app.buttons["Font, Source Code Pro"].firstMatch.waitForExistence(timeout: 3))
  }

  @MainActor func testEditorWidthPicker() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    XCTAssertTrue(app.textViews["editor"].waitForExistence(timeout: 10))
    app.buttons["openSettings"].firstMatch.tap()
    XCTAssertTrue(app.buttons["General"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["Editor"].firstMatch.tap()
    XCTAssertTrue(app.switches["Wrap long lines"].firstMatch.exists)
    app.buttons["Back to Settings"].firstMatch.tap()
    app.buttons["Appearance"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 3))
    let preview = XCTAttachment(screenshot: app.screenshot())
    preview.name = "Appearance layout"
    preview.lifetime = .keepAlways
    add(preview)
    app.buttons["Text width, Full"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Medium"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["Narrow"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Text width, Narrow"].firstMatch.waitForExistence(timeout: 3))
    let editor = app.textViews["editor"]
    app.buttons["Sidebar order, Date Created"].firstMatch.tap()
    for field in ["Date Created", "Date Modified", "Buffer Name", "Buffer Size"] {
      XCTAssertTrue(app.buttons[field].firstMatch.waitForExistence(timeout: 3), field)
    }
    app.buttons["Buffer Size"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Sidebar order, Buffer Size"].firstMatch.waitForExistence(timeout: 3))
    let splitWidth = editor.frame.width
    app.switches["Show buffer sidebar"].firstMatch.coordinate(
      withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(editor.isHittable)
    XCTAssertGreaterThan(editor.frame.width, splitWidth)
    app.buttons["openSettings"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Appearance"].firstMatch.waitForExistence(timeout: 3))
  }

  @MainActor private func assertBuffer(_ app: XCUIApplication, _ title: String, _ text: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
    let header = app.staticTexts["activeBufferTitle"]
    if header.label != title {
      XCTAssertTrue(header.wait(for: \.label, toEqual: title, timeout: 3),
                    "Expected \(title), selected \(header.label)", file: file, line: line)
    }
    let editor = app.textViews["editor"]
    if editor.value as? String == text { return }
    let value = NSPredicate(format: "value == %@", text)
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: value, object: editor)],
                                  timeout: 3), .completed, "Wrong contents in \(title)", file: file, line: line)
  }

  @MainActor func testKeyboardCyclesDistinctBuffers() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    for index in 1...3 {
      if index > 1 { app.typeKey("n", modifierFlags: .command) }
      assertBuffer(app, "Buffer \(index)", "")
      editor.tap()
      editor.typeText("Note \(index)")
    }
    // Start with the keyboard focused in the editor. Verify both directions and wraparound.
    for (key, index) in [("[", 2), ("[", 1), ("[", 3), ("]", 1), ("]", 2), ("]", 3)] {
      app.typeKey(key, modifierFlags: [.command, .shift])
      assertBuffer(app, "Buffer \(index)", "Note \(index)")
    }
  }

  @MainActor func testKeyboardAndAppearance() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    app.descendants(matching: .any)["languagePicker"].firstMatch.tap()
    app.buttons["Swift"].firstMatch.tap()
    editor.tap()
    editor.typeText("let count = 42")
    assertBuffer(app, "Buffer 1", "let count = 42")
    app.typeKey("n", modifierFlags: .command)
    assertBuffer(app, "Buffer 2", "")
    app.typeKey("[", modifierFlags: [.command, .shift])
    assertBuffer(app, "Buffer 1", "let count = 42")
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["Appearance"].firstMatch.tap()
    app.buttons["Dark"].firstMatch.tap()
    app.buttons["Done"].firstMatch.tap()
    let preview = XCTAttachment(screenshot: app.screenshot())
    preview.name = "Swift editor"
    preview.lifetime = .keepAlways
    add(preview)
    assertBuffer(app, "Buffer 1", "let count = 42")
  }

  @MainActor func testGeminiAndGrokPicker() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    XCTAssertTrue(app.textViews["editor"].waitForExistence(timeout: 10))
    app.buttons["Assistant"].firstMatch.tap()
    let missing = app.staticTexts["No API key · Settings → Connections"].firstMatch
    for provider in ["Gemini", "Grok", "Claude", "ChatGPT"] {
      app.descendants(matching: .any)["aiServicePicker"].firstMatch.tap()
      app.buttons[provider].firstMatch.tap()
      XCTAssertTrue(missing.waitForExistence(timeout: 4))
    }
    app.buttons["Close AI panel"].firstMatch.tap()
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Connections"].firstMatch.tap()
    let field = app.secureTextFields["Gemini API key"].firstMatch
    let grok = app.secureTextFields["Grok API key"].firstMatch
    XCTAssertTrue(app.buttons["Continue with ChatGPT"].firstMatch.waitForExistence(timeout: 5))
    let sidebar = app.buttons["Continue with ChatGPT"].firstMatch
    if !field.exists { sidebar.swipeUp() }
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    if !grok.exists { field.swipeUp() }
    XCTAssertTrue(grok.waitForExistence(timeout: 3))
  }

  @MainActor func testStorageAndAssistant() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.tap()
    editor.typeText("(")
    XCTAssertEqual(editor.value as? String, "()")
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Storage"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Set Up Encryption"].waitForExistence(timeout: 5))
    let refresh = app.buttons["Refresh storage usage"].firstMatch
    if !refresh.isHittable { app.buttons["Set Up Encryption"].firstMatch.swipeUp() }
    XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    refresh.tap()
    XCTAssertTrue(app.staticTexts["Total on disk"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Assistant"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["AI Assistance"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["AI prompt"].firstMatch.exists)
    let actions = app.buttons["AI actions"].firstMatch
    let send = app.buttons["Send prompt"].firstMatch
    XCTAssertTrue(actions.exists && send.exists)
    XCTAssertLessThan(actions.frame.midX, send.frame.midX)
    XCTAssertEqual(actions.frame.midY, send.frame.midY, accuracy: 4)
    XCTAssertFalse(send.isEnabled)
    actions.tap()
    let clear = app.buttons["Clear History…"].firstMatch
    XCTAssertTrue(clear.waitForExistence(timeout: 3))
    XCTAssertFalse(clear.isEnabled)
    XCTAssertFalse(app.buttons["Connections"].firstMatch.exists)
    XCTAssertFalse(app.buttons["Writing Tools"].firstMatch.exists)
    XCTAssertFalse(app.switches["Transform text"].firstMatch.exists)
  }

  @MainActor func testFormattingAndUndo() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    app.descendants(matching: .any)["languagePicker"].firstMatch.tap()
    app.buttons["JSON"].firstMatch.tap()
    editor.tap()
    editor.typeText("[1,2]")
    XCTAssertEqual(editor.value as? String, "[1,2]")
    app.typeKey("j", modifierFlags: [.command, .shift])
    let multiline = NSPredicate(format: "value CONTAINS %@", "\n")
    XCTAssertTrue(editor.waitForExistence(timeout: 3))
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: multiline, object: editor)], timeout: 4),
      .completed)
    app.typeKey("z", modifierFlags: .command)
    XCTAssertEqual(editor.value as? String, "[1,2]")
  }

  @MainActor func testLockAfterBackground() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    let editor = app.textViews["editor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Storage"].firstMatch.tap()
    app.buttons["Set Up Encryption"].firstMatch.tap()
    let saved = app.switches["I saved my recovery key"].firstMatch
    saved.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    let encrypt = app.buttons["Encrypt Library"].firstMatch
    if !encrypt.exists || !encrypt.isHittable { saved.swipeUp() }
    XCTAssertTrue(encrypt.waitForExistence(timeout: 4))
    encrypt.tap()
    XCTAssertTrue(app.buttons["Lock Now"].firstMatch.waitForExistence(timeout: 6))
    app.buttons["Done"].firstMatch.tap()
    editor.tap()
    editor.typeText("Latest edit")
    XCUIDevice.shared.press(.home)
    app.activate()
    let unlock = app.buttons["Unlock"].firstMatch
    XCTAssertTrue(unlock.waitForExistence(timeout: 6))
    XCTAssertFalse(editor.exists)
    unlock.tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    XCTAssertEqual(editor.value as? String, "Latest edit")
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Storage"].firstMatch.tap()
    app.buttons["Turn Off Encryption"].firstMatch.tap()
    app.buttons["Decrypt All Local Buffers"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Set Up Encryption"].firstMatch.waitForExistence(timeout: 5))
  }

  @MainActor func testSyncIsOptIn() {
    let app = XCUIApplication()
    app.launchEnvironment["PAD_TEST_LIBRARY"] = UUID().uuidString
    app.launch()
    XCTAssertTrue(app.textViews["editor"].waitForExistence(timeout: 10))
    app.buttons["openSettings"].firstMatch.tap()
    app.buttons["Storage"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Set Up Sync"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Join Existing Sync"].firstMatch.tap()
    XCTAssertFalse(app.buttons["Choose Existing Folder and Sync"].firstMatch.isEnabled)
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["Set Up Sync"].firstMatch.tap()
    XCTAssertFalse(app.buttons["Choose Empty Folder and Sync"].firstMatch.isEnabled)
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Set Up Sync"].firstMatch.exists)
  }
}
