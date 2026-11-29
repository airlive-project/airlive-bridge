// NetworkPath.swift
//
// How long a frame spends on the network, judged the SRT way: from the moment the camera handed it
// to its socket (`sendTime` in a `sampleSent` packet, camera chat 2026-11-29) to the moment it
// arrived here. Whatever the camera does BEFORE sending - starting or stopping a recording, a lens
// switch, a format change - moves the send time with it, so it never reads as the network.
//
// The camera's clock and this Mac's are not synchronised, so the transit's absolute value means
// nothing; its GROWTH over the best of the last `window` does: that is the queueing the network
// added. The phone-Mac drift on this setup is under ~16 ppm, about 1 ms a minute, far inside the
// window. A change of the camera's clock (`clockChanged`) restarts it.
//
// Pure value, confined to the receiver's queue.

import Foundation

struct NetworkPath {
    /// The baseline is the shortest transit of the last minute.
    static let window: TimeInterval = 60

    /// Shortest transit per whole second (Mac clock), the last `window` of them.
    private var secondMins: [(second: Int, transit: Double)] = []
    /// The shortest of `secondMins`: rescanned once a second when a second drops out, otherwise
    /// kept by one comparison per frame (no allocation on the frame path).
    private var best = Double.infinity

    /// Record one frame's transit (arrival minus send time, seconds, clocks not aligned) and return
    /// how far it is over the best of the window.
    mutating func record(transit: Double, at now: TimeInterval) -> Double {
        let second = Int(now.rounded(.down))
        if let last = secondMins.last, last.second == second {
            secondMins[secondMins.count - 1].transit = min(last.transit, transit)
            best = min(best, transit)
        } else {
            secondMins.append((second, transit))
            secondMins.removeAll { Double(second - $0.second) > Self.window }
            best = secondMins.reduce(Double.infinity) { min($0, $1.transit) }
        }
        return transit - best
    }

    /// The camera's clock changed: transits measured on the old one say nothing about the new.
    mutating func reset() {
        secondMins.removeAll()
        best = .infinity
    }
}
