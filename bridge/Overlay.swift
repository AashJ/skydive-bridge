import CoreGraphics
import Foundation
import Vision

/// Each Skydive display has an independent transparent drawing surface. Recognize
/// its labels separately so a short answer doesn't disappear on a large display.
struct Overlay {
  enum Failure: Error { case invalidFrame, tooManyRegions }

  private let image: CGImage
  let fingerprint: Int
  let scale: CGFloat

  init(_ image: CGImage, scale: CGFloat) throws {
    guard scale >= 1, image.width > 0, image.height > 0,
      image.width <= 32_000_000 / image.height,
      [.premultipliedFirst, .premultipliedLast, .first, .last].contains(image.alphaInfo),
      let bytes = image.dataProvider?.data, let data = CFDataGetBytePtr(bytes)
    else { throw Failure.invalidFrame }
    var hash = Hasher()
    hash.combine(image.width)
    hash.combine(image.height)
    withExtendedLifetime(bytes) {
      hash.combine(bytes: UnsafeRawBufferPointer(start: data, count: CFDataGetLength(bytes)))
    }
    fingerprint = hash.finalize()
    self.image = image
    self.scale = scale
  }

  // Scan opaque spans. One-pixel gaps separate adjacent balloons. Letters
  // drawn without a background need a second pass to group them into words.
  private func regions() throws -> [CGRect] {
    let width = image.width
    let height = image.height
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ), let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
    else {
      throw Failure.invalidFrame
    }
    defer { withExtendedLifetime(context) {} }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var boxes: [CGRect] = []
    for y in 0..<height {
      let row = bytes.advanced(by: y * width * 4 + 3)
      var x = 0
      while x < width {
        if row[x * 4] < 64 {
          x += 1
          continue
        }
        let start = x
        while x < width && row[x * 4] >= 64 { x += 1 }
        var span = CGRect(x: start, y: y, width: x - start, height: 1)
        // Bridge the separate strokes of a glyph when they meet on this row.
        for i in boxes.indices.reversed() where boxes[i].insetBy(dx: -1, dy: -1).intersects(span) {
          span = span.union(boxes.remove(at: i))
        }
        boxes.append(span)
        guard boxes.count <= 512 else { throw Failure.tooManyRegions }
      }
    }
    var result: [CGRect] = []
    for box in boxes.sorted(by: { $0.minX < $1.minX }) {
      guard box.height >= 2 * scale, box.width >= scale else { continue }
      if box.height < 30 * scale,
        let index = result.lastIndex(where: {
          $0.height < 30 * scale && $0.insetBy(dx: -12 * scale, dy: -1).intersects(box)
        })
      {
        result[index] = result[index].union(box)
      } else {
        result.append(box)
      }
    }
    let labels = result.filter { $0.height >= 8 * scale && $0.width >= 2 * scale }
    guard labels.count <= 48 else { throw Failure.tooManyRegions }
    return labels.sorted { a, b in
      a.minY == b.minY ? a.minX < b.minX : a.minY < b.minY
    }
  }

  private func recognize(_ rect: CGRect) throws -> [String] {
    guard let crop = image.cropping(to: rect) else { throw Failure.invalidFrame }
    let glyph = rect.height < 30 * scale
    let factor = min((glyph ? 4 : 3) / scale, 4096 / rect.width, 2048 / rect.height)
    let pad = 14 * scale
    let width = Int(ceil((rect.width + 2 * pad) * factor))
    let height = Int(ceil((rect.height + 2 * pad) * factor))
    guard
      let canvas = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { throw Failure.invalidFrame }
    canvas.setFillColor(CGColor(gray: glyph ? 0 : 1, alpha: 1))
    canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
    canvas.scaleBy(x: factor, y: factor)
    canvas.interpolationQuality = .high
    canvas.draw(crop, in: CGRect(x: pad, y: pad, width: rect.width, height: rect.height))
    guard let prepared = canvas.makeImage() else { throw Failure.invalidFrame }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: prepared).perform([request])
    return (request.results ?? []).compactMap { observation in
      guard let best = observation.topCandidates(1).first, best.confidence >= 0.6 else {
        return nil
      }
      let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty,
        text.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control })
      else { return nil }
      return text
    }
  }

  func lines() throws -> [String] {
    try regions().flatMap { rect in try autoreleasepool { try recognize(rect) } }
  }

  /// A previous bubble may remain or move when a reply arrives. Never count an
  /// unchanged line as evidence of a new answer, even for a repeated request.
  static func newLines(_ lines: [String], after baseline: [String]) -> [String] {
    func key(_ text: String) -> String {
      text.filter { !$0.isWhitespace }.lowercased()
    }
    let previous = Set(baseline.map(key))
    return lines.filter { !previous.contains(key($0)) }
  }
}
