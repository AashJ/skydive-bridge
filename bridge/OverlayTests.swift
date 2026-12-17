import CoreGraphics
import CoreText
import Foundation

@main
struct OverlayTests {
  // Render an offscreen mock overlay without Screen Recording or a running app.
  static func frame(_ lines: [String], scale: Int = 1) throws -> Overlay {
    let c = CGContext(
      data: nil, width: 640 * scale, height: 360 * scale, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    for (index, text) in lines.enumerated() {
      let y = CGFloat(280 - index * 52)
      let font = CTFontCreateWithName("Helvetica" as CFString, 21, nil)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
      let width = CTLineGetTypographicBounds(line, nil, nil, nil)
      c.addPath(
        CGPath(
          roundedRect: CGRect(x: 40, y: y, width: width + 32, height: 44),
          cornerWidth: 22, cornerHeight: 22, transform: nil))
      c.setFillColor(CGColor(gray: 1, alpha: 1))
      c.fillPath()
      c.textPosition = CGPoint(x: 56, y: y + 15)
      CTLineDraw(line, c)
    }
    return try Overlay(c.makeImage()!, scale: CGFloat(scale))
  }

  static func main() throws {
    let empty = try frame([]).lines()
    precondition(empty.isEmpty)
    let text = ["1063", "How many people are in your group?"]
    for scale in [1, 2] {
      let recognized = try frame(text, scale: scale).lines()
      precondition(recognized == text, "Unexpected OCR: \(recognized)")
      precondition(Overlay.newLines(recognized, after: ["1063"]) == [text[1]])
    }
    precondition(Overlay.newLines(text, after: text.reversed()).isEmpty)
    precondition(Overlay.newLines(["3 hours 37 minutes"], after: ["3 Hours  37 minutes"]).isEmpty)
    precondition(Overlay.newLines(["12,744"], after: text) == ["12,744"])
    precondition(Overlay.newLines([], after: text).isEmpty)
    print("PASS  Local overlay OCR at two scales, line order and stale answer suppression")
  }
}
