//
//  LaunchMetrics.swift
//  Reynard
//

import Foundation

/// Lightweight launch timing markers. Kept intentionally small so it can be
/// called from `main.swift` before UIKit or Gecko starts.
enum LaunchMetrics {
    private static let launchUptime = ProcessInfo.processInfo.systemUptime
    private static var didLogFirstBrowserFrame = false
    private static var didLogHomepageFrame = false

    static func elapsedMilliseconds() -> Double {
        return (ProcessInfo.processInfo.systemUptime - launchUptime) * 1000.0
    }

    static func markBrowserFirstFrame() {
        guard !didLogFirstBrowserFrame else {
            return
        }
        didLogFirstBrowserFrame = true
        NSLog("[ReynardLaunch] browser first frame: %.0f ms", elapsedMilliseconds())
    }

    static func markHomepageFirstFrame() {
        guard !didLogHomepageFrame else {
            return
        }
        didLogHomepageFrame = true
        NSLog("[ReynardLaunch] homepage first frame: %.0f ms", elapsedMilliseconds())
    }
}
