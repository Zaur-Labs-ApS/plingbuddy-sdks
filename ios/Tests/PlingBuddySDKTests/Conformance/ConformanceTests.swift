import Foundation
import XCTest

/// Runs every scenario in `spec/conformance/` against the iOS brain. The
/// Android SDK runs the same files; a scenario that passes on one and fails on
/// the other is a bug, never a reason to fork it.
final class ConformanceTests: XCTestCase {
  @MainActor
  func testEveryScenario() async throws {
    let directory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("spec/conformance", isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    XCTAssertFalse(files.isEmpty, "No conformance scenarios in \(directory.path)")
    let only = ProcessInfo.processInfo.environment["PLINGBUDDY_SCENARIO"]
    var ran = 0
    for file in files {
      let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
      let scenarios = json?["scenarios"] as? [[String: Any]] ?? []
      // Otherwise a file in another layout would have its scenarios skipped without a failure.
      XCTAssertFalse(scenarios.isEmpty, "No scenarios found in \(file.lastPathComponent)")
      for scenario in scenarios {
        if let platforms = scenario["platforms"] as? [String], !platforms.contains("ios") { continue }
        if let only, scenario["name"] as? String != only { continue }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_conformance.\(UUID().uuidString)", isDirectory: true)
        let run = ConformanceRun(scenario: scenario, directory: scratch)
        await run.run()
        for failure in run.failures { XCTFail(failure) }
        try? FileManager.default.removeItem(at: scratch)
        ran += 1
      }
    }
    XCTAssertGreaterThan(ran, 0)
    print("Ran \(ran) conformance scenarios")
  }
}
