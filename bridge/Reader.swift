import AppKit
import ScreenCaptureKit

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data(("STOP  " + message + "\n").utf8))
  exit(1)
}

private struct ReadError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@MainActor
private struct SkydiveDisplay {
  let app: NSRunningApplication

  init() throws {
    guard CGPreflightScreenCaptureAccess() else {
      throw ReadError("The calling app needs Screen Recording access for --read or --wait.")
    }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive")
    guard apps.count == 1, let app = apps.first else {
      throw ReadError("Open a single instance of Skydive first.")
    }
    self.app = app
  }

  private func snapshot(requireLauncher: Bool) async throws -> Overlay? {
    guard !app.isTerminated, let session = CGSessionCopyCurrentDictionary() as? [String: Any],
      session["CGSSessionScreenIsLocked"] as? Bool != true,
      session[kCGSessionOnConsoleKey] as? Bool != false
    else { throw ReadError("Keep the Mac unlocked and Skydive running.") }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let owned = content.windows.filter { window in
      window.owningApplication?.processID == app.processIdentifier
        && window.owningApplication?.bundleIdentifier == "com.openai.sky.dive"
    }
    // Reopening a hidden launcher may bring old text back after the baseline.
    if requireLauncher && !owned.contains(where: { $0.title == "Skydive Launcher" }) {
      throw ReadError("Show Skydive in typing mode before using --wait.")
    }
    // Never substitute the display, another app's window, or the prompt editor.
    let windows = owned.filter { window in
      window.windowLayer == 102 && (window.title ?? "").isEmpty
        && content.displays.contains { $0.frame == window.frame }
    }
    guard windows.count <= 1 else {
      throw ReadError("More than one Skydive overlay is visible.")
    }
    guard let window = windows.first else { return nil }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let scale = CGFloat(filter.pointPixelScale)
    let config = SCStreamConfiguration()
    config.width = Int(window.frame.width * scale)
    config.height = Int(window.frame.height * scale)
    config.captureResolution = .best
    config.ignoreShadowsSingleWindow = true
    config.includeChildWindows = false
    config.showsCursor = false
    config.backgroundColor = .clear
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    return try Overlay(image, scale: scale)
  }

  // Do not read individual frames of an animated or partially written answer.
  func read(after baseline: [String]? = nil, timeout: Int, requireLauncher: Bool = false)
    async throws -> [String]
  {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(timeout))
    var last: Int?
    var changed = clock.now
    var examined = false
    let delay: Duration = baseline == nil || timeout == 1 ? .milliseconds(300) : .seconds(1)
    while clock.now < deadline {
      let frame = try await snapshot(requireLauncher: requireLauncher)
      if frame?.fingerprint != last {
        changed = clock.now
        last = frame?.fingerprint
        examined = false
      }
      if !examined && clock.now - changed >= delay {
        let lines = try frame?.lines() ?? []
        guard let baseline else { return lines }
        let fresh = Overlay.newLines(lines, after: baseline)
        if !fresh.isEmpty { return fresh }
        examined = true
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw ReadError(
      baseline == nil
        ? "Skydive’s overlay did not settle."
        : "No distinct, readable reply appeared before the timeout.")
  }
}

@main
struct Reader {
  @MainActor static func main() async {
    let args = CommandLine.arguments.dropFirst()
    let mode = args.first
    guard mode == "--wait" || (mode == "--read" && args.count == 1) else {
      fail("Use --read without a prompt, or --wait with a prompt.")
    }
    let timeout = ProcessInfo.processInfo.environment["SKYDIVE_REPLY_TIMEOUT"] ?? "120"
    guard let seconds = Int(timeout), (1...900).contains(seconds) else {
      fail("SKYDIVE_REPLY_TIMEOUT must be 1–900 seconds.")
    }
    var prompt: Prompt?
    if mode == "--wait" {
      guard args.count > 1 || isatty(STDIN_FILENO) == 0 else { fail("Supply a prompt for --wait.") }
      let input =
        args.count > 1
        ? Data(args.dropFirst().joined(separator: " ").utf8)
        : FileHandle.standardInput.readDataToEndOfFile()
      guard let valid = Prompt(input) else {
        fail("Expected 1–4096 bytes of nonblank UTF-8 without NUL.")
      }
      prompt = valid
    }
    _ = NSApplication.shared.setActivationPolicy(.prohibited)
    var submitted = false
    do {
      let display = try SkydiveDisplay()
      let before = try await display.read(timeout: 5, requireLauncher: prompt != nil)
      guard let prompt else {
        if before.isEmpty { fail("No readable text in the visible Skydive overlay.") }
        print(before.joined(separator: "\n"))
        return
      }
      switch Delivery.send(prompt.text) {
      case .submitted: submitted = true
      case .failed(let reason): fail(reason)
      case .uncertain: fail("Delivery uncertain. Check Skydive before retrying.")
      }
      let lines = try await display.read(after: before, timeout: seconds)
      print(lines.joined(separator: "\n"))
    } catch {
      let reason = (error as? ReadError)?.message ?? "Could not read the Skydive overlay."
      fail(
        reason
          + (submitted
            ? " The prompt was submitted. Check Skydive before retrying."
            : " No prompt sent."))
    }
  }
}
