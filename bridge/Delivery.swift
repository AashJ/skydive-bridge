import Foundation

enum Delivery {
  case submitted
  case failed(String)
  case uncertain

  static func send(_ prompt: String) -> Self {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["./deliver.sh", "--submit"]
    let input = Pipe()
    let output = Pipe()
    task.standardInput = input
    task.standardOutput = output
    task.standardError = output
    do {
      // Keep the bounded prompt out of the relay subprocess arguments.
      try input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
      try input.fileHandleForWriting.close()
      try task.run()
    } catch {
      return .failed("Could not launch the relay.")
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    if task.terminationStatus == 0 && lines.contains(where: { $0.hasPrefix("SUBMITTED ") }) {
      return .submitted
    }
    guard !lines.contains(where: { $0.hasPrefix("ATTEMPTED ") }),
      let stop = lines.last(where: { $0.hasPrefix("STOP ") || $0.hasPrefix("DRAFT ") })
    else { return .uncertain }
    return .failed(String(stop))
  }
}
