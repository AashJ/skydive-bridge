// A local, disposable target for a two-turn Skydive demo. No network, files,
// clipboard, or bridge integration. Only a click generates the proof number.
import AppKit

private func color(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: a)
}

private let ink = color(0x1c1e21)
private let paper = color(0xf3f1eb)
private let prints = ["Solstice", "Eclipse"]

private func label(
  _ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ tint: NSColor, center: Bool = false,
  tracking: CGFloat = 0
) {
  let text = NSAttributedString(
    string: s, attributes: [.font: font, .foregroundColor: tint, .kern: tracking])
  text.draw(at: CGPoint(x: x - (center ? text.size().width / 2 : 0), y: y))
}

private func serif(_ size: CGFloat) -> NSFont {
  let base = NSFont.systemFont(ofSize: size, weight: .medium)
  return NSFont(descriptor: base.fontDescriptor.withDesign(.serif)!, size: size) ?? base
}

// Render the artwork once. The same print expands when the proof opens.
private func artwork(night: Bool) -> CGImage {
  let width = 1080
  let height = 1350
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let ctx = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.translateBy(x: 0, y: CGFloat(height))
  ctx.scaleBy(x: 1, y: -1)
  var seed: UInt64 = night ? 564 : 502
  func random() -> CGFloat {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1
    return CGFloat(seed >> 32) / 4_294_967_296
  }
  func gradient(_ top: CGFloat, _ bottom: CGFloat, _ colors: [Int]) {
    let g = CGGradient(
      colorsSpace: space, colors: colors.map { color($0).cgColor } as CFArray,
      locations: nil)!
    ctx.drawLinearGradient(
      g, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  }
  gradient(
    0, 1120,
    night ? [0x080e2d, 0x16306c, 0x3279cd, 0xb2e9fa] : [0xc42d21, 0xf25829, 0xff9652, 0xffeb9b])
  let center = CGPoint(x: 540, y: 654)
  func disk(_ radius: CGFloat, _ tint: NSColor) {
    ctx.setFillColor(tint.cgColor)
    ctx.fillEllipse(
      in: CGRect(
        x: center.x - radius, y: center.y - radius,
        width: 2 * radius, height: 2 * radius))
  }
  let glow = night ? 0xc6f5ff : 0xffed98
  let halo = CGGradient(
    colorsSpace: space,
    colors: [color(glow).cgColor, color(glow, 0.55).cgColor, color(glow, 0.0).cgColor] as CFArray,
    locations: [0, 0.18, 1])!
  ctx.drawRadialGradient(
    halo, startCenter: center, startRadius: 255, endCenter: center,
    endRadius: 590, options: [])
  if night {
    for _ in 0..<700 {
      let r = 0.6 + random() * 2.9
      ctx.setFillColor(color(0xe9fdff, random()).cgColor)
      ctx.fillEllipse(in: CGRect(x: random() * 1080, y: random() * 975, width: r, height: r))
    }
    disk(270, color(0xf0ffff))
    disk(257, color(0x07112e))
    ctx.setStrokeColor(color(0xc9f9ff, 0.62).cgColor)
    ctx.setLineWidth(2.5)
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: -0.55)
    ctx.strokeEllipse(in: CGRect(x: -569, y: -125, width: 1138, height: 250))
    ctx.restoreGState()
  } else {
    disk(291, color(0xfff3af))
  }
  let hills =
    night
    ? [0x7daada, 0x527bc0, 0x305798, 0x213e80, 0x0e2658, 0x081635]
    : [0xf8924f, 0xe56232, 0xd04321, 0xa5321b, 0x7e261a, 0x3e1714]
  for (i, shade) in hills.enumerated() {
    let phase = CGFloat(i) * 1.78
    ctx.beginPath()
    ctx.move(to: CGPoint(x: -2, y: 1352))
    for x in stride(from: CGFloat(-2), through: 1082, by: 2) {
      var y = (night ? 892.0 : 788.0) + CGFloat(i) * 82
      y += 94 * cos(x * 0.0046 + phase) + 48 * sin(x * 0.006 + phase * 2)
      if night {
        y += 24 * sin(x * 0.024 + phase * 3) + 11 * sin(x * 0.084 + phase) + 6 * random()
      }
      ctx.addLine(to: CGPoint(x: x, y: y))
    }
    ctx.addLine(to: CGPoint(x: 1082, y: 1352))
    ctx.closePath()
    ctx.setFillColor(color(shade).cgColor)
    ctx.fillPath()
  }
  let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
  for i in 0..<(width * height) {
    let grain = Int((random() + random() - 1) * 22)
    for k in 0..<3 { pixels[4 * i + k] = UInt8(clamping: Int(pixels[4 * i + k]) + grain) }
  }
  return ctx.makeImage()!
}

private final class Gallery: NSView {
  override var isFlipped: Bool { true }
  private let art = [artwork(night: false), artwork(night: true)]
  private var selected: Int?
  private var proof = 0
  private var opened: TimeInterval = 0
  private var timer: Timer?
  private let sheets = [
    CGRect(x: 110, y: 125, width: 464, height: 580),
    CGRect(x: 666, y: 125, width: 464, height: 580),
  ]
  private let back = CGRect(x: 37, y: 31, width: 185, height: 52)
  private let clock = ProcessInfo.processInfo

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var acceptsFirstResponder: Bool { true }

  private func hit(_ i: Int) -> CGRect {
    sheets[i].insetBy(dx: -16, dy: -8).union(
      CGRect(x: sheets[i].minX, y: 705, width: sheets[i].width, height: 115))
  }

  override func resetCursorRects() {
    if selected != nil {
      addCursorRect(back, cursor: .pointingHand)
    } else {
      for i in 0...1 { addCursorRect(hit(i), cursor: .pointingHand) }
    }
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if selected != nil {
      guard back.contains(point) else { return }
      selected = nil
    } else {
      guard let i = sheets.indices.first(where: { hit($0).contains(point) }) else { return }
      selected = i
      proof = Int.random(in: 1000...9999)
      opened = clock.systemUptime
      timer?.invalidate()
      timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] timer in
        guard let self else {
          timer.invalidate()
          return
        }
        self.needsDisplay = true
        if self.clock.systemUptime - self.opened >= 0.55 { timer.invalidate() }
      }
    }
    window?.invalidateCursorRects(for: self)
    needsDisplay = true
  }

  private func sheet(_ i: Int, at rect: CGRect) {
    let c = NSGraphicsContext.current!.cgContext
    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -9), blur: 18, color: color(0x191717, 0.23).cgColor)
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(art[i], in: CGRect(origin: .zero, size: rect.size))
    c.restoreGState()
    let scale = rect.width / 464
    label(
      "C E L E S T I A L     /     0\(i+1)", rect.midX, rect.minY + 27 * scale,
      .systemFont(ofSize: 13 * scale, weight: .medium), .white, center: true)
    label(
      prints[i], rect.midX, rect.minY + 47 * scale, serif(84 * scale), .white,
      center: true, tracking: -3 * scale)
  }

  override func draw(_ dirtyRect: NSRect) {
    paper.setFill()
    bounds.fill()
    let c = NSGraphicsContext.current!.cgContext
    let mono = NSFont.monospacedSystemFont(ofSize: 18, weight: .medium)
    let font = NSFont.systemFont(ofSize: 23, weight: .medium)
    let secondary = color(0x595954)
    if let i = selected {
      let progress = max(0, min(1, (clock.systemUptime - opened) / 0.49))
      let u = CGFloat(1 - pow(1 - progress, 3))
      let start = sheets[i]
      let end = CGRect(x: 94, y: 105, width: 548, height: 685)
      let rect = CGRect(
        x: start.minX + (end.minX - start.minX) * u, y: start.minY + (end.minY - start.minY) * u,
        width: start.width + (end.width - start.width) * u,
        height: start.height + (end.height - start.height) * u)
      sheet(i, at: rect)
      c.saveGState()
      c.setAlpha(max(0, u * 3 - 2))
      label("‹  All prints", 52, 44, font, secondary)
      label("PRINT PROOF", 730, 255, mono, secondary, tracking: 2.4)
      label(prints[i], 725, 286, serif(85), ink, tracking: -2.6)
      color(0xc8c5bd).setFill()
      CGRect(x: 730, y: 425, width: 421, height: 1.5).fill()
      label("Proof number", 730, 476, font, secondary)
      label(
        String(proof), 724, 506, .monospacedDigitSystemFont(ofSize: 114, weight: .semibold), ink,
        tracking: -4.4)
      c.restoreGState()
    } else {
      label(
        "Choose a print", 620, 31, .systemFont(ofSize: 38, weight: .semibold), ink,
        center: true, tracking: -1.1)
      for i in 0...1 {
        sheet(i, at: sheets[i])
        let rect = CGRect(x: sheets[i].minX, y: 746, width: sheets[i].width, height: 64)
        ink.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 32, yRadius: 32).fill()
        label(
          "Open \(prints[i])  ↗", rect.midX, rect.minY + 16,
          .systemFont(ofSize: 25, weight: .semibold), .white, center: true)
      }
    }
  }
}

private final class App: NSObject, NSApplicationDelegate {
  var window: NSWindow!
  func applicationDidFinishLaunching(_ notification: Notification) {
    let bounds = NSScreen.main!.visibleFrame
    let scale = min(1, (bounds.width - 60) / 1240, (bounds.height - 100) / 860)
    let rect = CGRect(x: 0, y: 0, width: 1240 * scale, height: 860 * scale)
    let frame = NSWindow(
      contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
      backing: .buffered, defer: false)
    frame.title = "Print Room"
    frame.appearance = NSAppearance(named: .aqua)
    frame.backgroundColor = paper
    let gallery = Gallery(frame: rect)
    frame.contentView = gallery
    gallery.bounds = CGRect(x: 0, y: 0, width: 1240, height: 860)
    frame.isReleasedWhenClosed = false
    frame.center()
    frame.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window = frame
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
private let delegate = App()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
