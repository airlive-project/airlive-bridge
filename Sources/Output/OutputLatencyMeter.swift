// OutputLatencyMeter.swift
//
// A CHECK, not a source of any figure: how long the virtual camera's frames really waited for
// their tick, against the band its pacing keeps (VirtualCameraOutput, "Pacing"). The card
// shows the camera's latency plus the output's FIXED addition (`VideoOutput.addedLatencyMs`) -
// one figure that changes only with the latency buffer (operator, 2026-11-28: two figures that
// both moved made the total jump 200 / 235 / 300 at the same buffer). This meter is what proves
// that fixed addition true on a real show: one log line every `logInterval` with the range and
// how many frames went past the ceiling (a few, briefly, as the clocks drift across it - the
// pacing waits half a second before it drops one), and a loud line for a frame that waited a
// whole tick past it: a burst after a Wi-Fi hole, or the pacing queue stalled.
//
// Called on the virtual camera's pacing queue only, one frame per tick: no lock needed.

import Foundation
import QuartzCore

final class OutputLatencyMeter {
    /// One summary line this often while frames flow - enough to follow a long show, not a flood.
    private static let logInterval: TimeInterval = 10

    private let name: String
    private let ceilingNs: Int64
    private let burstNs: Int64
    // Since the last summary line:
    private var shortestNs = Int64.max
    private var longestNs: Int64 = 0
    private var overCeiling = 0
    private var frames = 0
    private var gridLowNs = Int64.max
    private var gridHighNs = Int64.min
    private var nextLogAt: TimeInterval = 0

    init(name: String, ceilingNs: Int64, burstNs: Int64) {
        self.name = name
        self.ceilingNs = ceilingNs
        self.burstNs = burstNs
    }

    /// A frame went out after waiting `waitNs` for its tick; the tick ran `gridOffsetNs` before the
    /// grid time it was stamped with (negative: after it).
    func record(waitNs: Int64, gridOffsetNs: Int64) {
        gridLowNs = min(gridLowNs, gridOffsetNs)
        gridHighNs = max(gridHighNs, gridOffsetNs)
        shortestNs = min(shortestNs, waitNs)
        longestNs = max(longestNs, waitNs)
        frames += 1
        if waitNs > ceilingNs { overCeiling += 1 }
        if waitNs > burstNs {
            print("[Latency] ⚠️ \(name): a frame waited \(Self.ms(waitNs)) ms - a burst after a hole, or the pacing stalled")
        }
        let now = CACurrentMediaTime()
        guard now >= nextLogAt else { return }
        if nextLogAt > 0 {
            print("[Latency] \(name): \(frames) frames waited \(Self.ms(shortestNs))-\(Self.ms(longestNs)) ms for their tick (band up to \(Self.ms(ceilingNs)) ms, \(overCeiling) past it); tick \(Self.ms(gridLowNs))…\(Self.ms(gridHighNs)) ms from the grid")
        }
        nextLogAt = now + Self.logInterval
        shortestNs = .max
        longestNs = 0
        overCeiling = 0
        frames = 0
        gridLowNs = .max
        gridHighNs = .min
    }

    private static func ms(_ ns: Int64) -> String { String(format: "%.1f", Double(ns) / 1_000_000) }
}

/// How every latency figure is set: rounded to 5 ms. The clock sample is good to a few ms, so
/// single milliseconds were false precision - and the reason figures flickered 199 / 201.
enum LatencyFigure {
    static let stepMs = 5.0
    static func rounded(_ ms: Double) -> Int { Int((ms / stepMs).rounded() * stepMs) }
}
