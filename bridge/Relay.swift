import AppKit
import ApplicationServices

private func logLine(_ line: String) {
  FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

private func stop(_ message: String) -> Never {
  logLine("STOP  " + message)
  exit(1)
}

private func pause(_ seconds: Double) {
  RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}

private func eventually(_ seconds: Double, _ condition: () -> Bool) -> Bool {
  let end = ProcessInfo.processInfo.systemUptime + seconds
  repeat {
    if condition() { return true }
    pause(0.07)
  } while ProcessInfo.processInfo.systemUptime < end
  return condition()
}

private func unlocked() -> Bool {
  guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
  return session["CGSSessionScreenIsLocked"] as? Bool != true
    && session[kCGSessionOnConsoleKey] as? Bool != false
}

extension AXUIElement {
  fileprivate func attr(_ name: String) -> CFTypeRef? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, name as CFString, &raw) == .success else {
      return nil
    }
    return raw
  }

  fileprivate func element(_ name: String) -> AXUIElement? {
    guard let raw = attr(name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    return (raw as! AXUIElement)
  }

  fileprivate var role: String? { attr(kAXRoleAttribute) as? String }
  fileprivate var value: String? { attr(kAXValueAttribute) as? String }
  fileprivate var pid: pid_t {
    var result: pid_t = -1
    AXUIElementGetPid(self, &result)
    return result
  }

  fileprivate func descendants() -> [AXUIElement] {
    walkTree(from: self) { node in node.attr(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
  }

  fileprivate func moveToEnd(of text: String) -> Bool {
    var range = CFRange(location: text.utf16.count, length: 0)
    guard let raw = AXValueCreate(.cfRange, &range),
      AXUIElementSetAttributeValue(self, kAXSelectedTextRangeAttribute as CFString, raw)
        == .success,
      let selection = attr(kAXSelectedTextRangeAttribute),
      CFGetTypeID(selection) == AXValueGetTypeID()
    else { return false }
    var current = CFRange()
    return AXValueGetValue(selection as! AXValue, .cfRange, &current)
      && current.length == 0 && current.location == range.location
  }

  fileprivate func perform(_ action: String) -> AXError {
    AXUIElementPerformAction(self, action as CFString)
  }
}

private struct Launcher {
  let app: NSRunningApplication
  let root: AXUIElement
  let pid: pid_t

  init() {
    let instances = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.openai.sky.dive")
    guard instances.count == 1, let target = instances.first else {
      stop("Open Skydive in ChatGPT first. Expected one running instance.")
    }
    app = target
    pid = target.processIdentifier
    root = AXUIElementCreateApplication(target.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 1.5)
  }

  var frontmost: Bool {
    unlocked() && !app.isTerminated && app.isActive
      && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }

  var windows: [AXUIElement] { root.attr(kAXWindowsAttribute) as? [AXUIElement] ?? [] }

  var editor: AXUIElement? {
    let fields = windows.flatMap { $0.descendants() }.filter { $0.role == "AXTextArea" }
    guard fields.count == 1, let field = fields.first, field.pid == pid,
      field.attr(kAXEnabledAttribute) as? Bool != false,
      field.attr(kAXSubroleAttribute) as? String != "AXSecureTextField",
      let window = field.element(kAXWindowAttribute)
        ?? windows.first(where: { $0.descendants().contains(field) })
    else { return nil }
    // Skydive also has settings and feedback windows. Scope entry to the launcher.
    let title = window.attr(kAXTitleAttribute) as? String
    let instructions = field.attr(kAXDescriptionAttribute) as? String
    let placeholder = field.attr(kAXPlaceholderValueAttribute) as? String
    let launcherButton = window.descendants().contains { node in
      node.role == "AXButton"
        && [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].contains { key in
          ["Speak to Skydive", "Stop Skydive"].contains(node.attr(key) as? String ?? "")
        }
    }
    guard
      title == "Skydive Launcher" || instructions == "Instructions"
        || placeholder == "Control computer" || launcherButton
    else { return nil }
    return field
  }

  func focused(_ field: AXUIElement) -> Bool {
    guard frontmost, field.pid == pid, root.element(kAXFocusedUIElementAttribute) == field,
      field.attr(kAXFocusedAttribute) as? Bool != false
    else { return false }
    if let current = AXUIElementCreateSystemWide().element(kAXFocusedUIElementAttribute),
      current.pid != pid || (current.role == "AXTextArea" && current != field)
    {
      return false
    }
    return true
  }

  func activate() {
    guard unlocked(), let url = app.bundleURL, !app.isTerminated else {
      stop("Unlock the Mac and open Skydive.")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = false
    config.addsToRecentItems = false
    config.promptsUserIfNeeded = false
    var opened: Bool?
    NSWorkspace.shared.openApplication(at: url, configuration: config) { result, error in
      opened = error == nil && result?.processIdentifier == pid
    }
    guard eventually(6, { opened != nil }), opened == true else {
      stop("Could not reopen Skydive.")
    }
  }

  func prepare(for prompt: Prompt) -> AXUIElement {
    if let current = editor, !prompt.canUse(current.value) {
      stop("Existing Skydive draft left untouched.")
    }
    if let current = editor, focused(current) { return current }
    activate()
    if !eventually(0.6, { editor != nil }),
      let menu = root.element(kAXMenuBarAttribute),
      let show = menu.descendants().first(where: {
        $0.role == "AXMenuItem" && $0.attr(kAXTitleAttribute) as? String == "Show Composer"
      })
    {
      _ = show.perform(kAXPressAction)
    }
    guard eventually(3, { frontmost && editor != nil }), let field = editor else {
      stop("No active Skydive launcher. Open it in typing mode.")
    }
    guard prompt.canUse(field.value) else { stop("Existing Skydive draft left untouched.") }
    return field
  }

  func unchanged(_ field: AXUIElement, _ expected: String) -> Bool {
    frontmost && editor == field && field.value?.utf8.elementsEqual(expected.utf8) == true
  }

  /// The visible panel can still belong to the backdrop. Dismissing its menu
  /// by transferring activation releases that state, unlike Escape or AXRaise.
  func resetFocus(_ field: AXUIElement, original: String) {
    guard unchanged(field, original) else {
      stop("Draft or active app changed before focus recovery.")
    }
    guard field.perform(kAXShowMenuAction) == .success else { stop("Cannot open the editor menu.") }
    guard eventually(1, { windows.contains { $0.descendants().contains { $0.role == "AXMenu" } } })
    else {
      stop("Could not confirm the editor menu. No prompt sent.")
    }
    let helper = NSApplication.shared
    _ = helper.setActivationPolicy(.regular)
    let panel = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 288, height: 48), styleMask: [.titled],
      backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.title = "Skydive Relay"
    let label = NSTextField(labelWithString: "Focusing Skydive…")
    label.frame = NSRect(x: 16, y: 14, width: 256, height: 20)
    label.alignment = .center
    panel.contentView?.addSubview(label)
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    helper.activate(ignoringOtherApps: true)
    defer { panel.orderOut(nil) }
    guard eventually(2, { helper.isActive && !app.isActive }) else {
      stop("Could not release the backdrop.")
    }
    pause(0.45)
    guard helper.isActive && unlocked() && !app.isTerminated else {
      stop("Focus changed during activation.")
    }
    helper.yieldActivation(to: app)
    _ = app.activate(options: [.activateAllWindows])
    guard eventually(2, { frontmost && editor == field }) else {
      stop("Skydive did not regain focus.")
    }
    pause(0.55)
    guard unchanged(field, original),
      !windows.contains(where: { $0.descendants().contains { $0.role == "AXMenu" } })
    else {
      stop("Draft changed or menu stayed open. Nothing submitted.")
    }
  }

  /// Post only to the Skydive PID. A printable key makes its actual text view
  /// the first responder. A programmatic AXValue write alone does not.
  func wake(_ field: AXUIElement, prompt: Prompt, original: String) -> String {
    guard unchanged(field, original) else { stop("Skydive changed. No key sent.") }
    if focused(field) { return original }
    guard original.isEmpty || field.moveToEnd(of: original), CGPreflightPostEventAccess() else {
      stop("Could not position the caret or verify keyboard access.")
    }
    let marker = "a"
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
    else { stop("Cannot create text input.") }
    for event in [down, up] {
      event.flags = []
      var character: UniChar = 97
      event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
    }
    guard unchanged(field, original) else { stop("Draft changed before typing.") }
    down.postToPid(pid)
    pause(0.06)
    up.postToPid(pid)
    _ = eventually(1.2, { focused(field) && field.value != original })
    pause(0.12)
    guard frontmost, editor == field, let value = field.value,
      prompt.afterKey(value, original: original, key: marker)
    else {
      stop("Unexpected edit during activation. Review the draft. Nothing submitted.")
    }
    if !focused(field) {
      if value != original && unchanged(field, value) {
        _ = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, original as CFString)
      }
      stop("Skydive did not focus the text area. Nothing submitted.")
    }
    return value
  }

  func send(_ prompt: Prompt, mode: String) {
    let draftOnly = mode == "--draft"
    let field: AXUIElement
    if mode == "--resume-focus" {
      guard frontmost, let visible = editor else {
        stop("The Skydive editor must already be visible.")
      }
      field = visible
    } else {
      field = prepare(for: prompt)
    }
    guard let original = field.value, prompt.canUse(original) else {
      stop("Existing draft left untouched.")
    }
    var expected = original
    if !draftOnly && !eventually(0.35, { focused(field) }) {
      logLine("Focusing the Skydive launcher.")
      if mode != "--resume-focus" {
        resetFocus(field, original: original)
      }
      expected = wake(field, prompt: prompt, original: original)
    }
    guard unchanged(field, expected) else { stop("Draft changed. Nothing submitted.") }
    if !prompt.matches(expected) {
      guard
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, prompt.text as CFString)
          == .success
      else {
        stop("Skydive declined the draft. Nothing submitted.")
      }
    }
    guard eventually(1.2, { prompt.matches(field.value) }) else {
      stop("Could not verify the draft. Nothing submitted.")
    }
    pause(0.22)
    guard unchanged(field, prompt.text) else { stop("Draft or foreground changed. No submission.") }
    guard mode == "--submit" else {
      logLine("DRAFT  Verified your text. No submission requested.")
      return
    }
    var attempt = Submission()
    guard CGPreflightPostEventAccess(),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false),
      editor == field,
      attempt.begin(
        prompt: prompt, draft: field.value, foreground: frontmost, focused: focused(field))
    else {
      logLine("DRAFT  Verified the text but could not confirm keyboard focus. No Return sent.")
      exit(2)
    }
    down.flags = []
    up.flags = []
    logLine("ATTEMPTED  Sending Return once to Skydive.")
    down.postToPid(pid)
    up.postToPid(pid)
    _ = eventually(6) {
      if !app.isTerminated && editor == field { attempt.observe(field.value) }
      return attempt.state == .cleared
    }
    guard attempt.state == .cleared else {
      stop("Return sent. Draft clearing unconfirmed. Check Skydive before retrying.")
    }
    logLine("SUBMITTED  Skydive cleared the verified prompt. Check Skydive for the result.")
  }
}

@main
struct SkydiveRelay {
  static func main() {
    let mode = CommandLine.arguments.dropFirst().first ?? "--check"
    if mode == "--setup" {
      if !AXIsProcessTrusted() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        logLine(
          "SETUP  Enable Skydive Relay under Privacy & Security → Accessibility.\n\(Bundle.main.bundlePath)"
        )
      } else {
        logLine("SETUP  Accessibility is already enabled for Skydive Relay.")
      }
      return
    }
    if mode == "--check" {
      logLine("Helper: \(Bundle.main.bundlePath)")
      guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
        stop("Enable Skydive Relay in Accessibility.")
      }
      guard unlocked() else { stop("Mac is locked.") }
      let launcher = Launcher()
      let state =
        launcher.editor.map { launcher.focused($0) ? "focused" : "visible" }
        ?? "hidden or unavailable"
      logLine("READY  Accessibility enabled. Skydive editor is \(state).")
      return
    }
    guard ["--submit", "--prepare", "--draft", "--dry-run", "--resume-focus"].contains(mode) else {
      stop("Unknown mode.")
    }
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let prompt = Prompt(input) else {
      stop("Expected 1–4096 bytes of nonblank UTF-8 without NUL.")
    }
    if mode == "--dry-run" {
      FileHandle.standardOutput.write(input)
      return
    }
    guard unlocked() else { stop("Unlock the Mac first.") }
    let lock = open(
      NSTemporaryDirectory() + "local.skydivebridge.relay.lock", O_CREAT | O_RDWR | O_NOFOLLOW,
      0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      stop("Another request is in progress.")
    }
    defer { close(lock) }
    guard AXIsProcessTrusted() else { stop("Run ./bridge/ask --setup to enable Skydive Relay.") }
    Launcher().send(prompt, mode: mode)
  }
}
