// BufferAdvice.swift
//
// When to suggest raising the latency buffer (operator, 2026-11-28). Rare on purpose: a minority of
// cameras in a dead spot is those cameras' problem - their tiles say "Weak signal" - and a bigger
// buffer would slow every camera for them. When MOST cameras sending video are weak, the network
// itself is too slow for the buffer, and then the card over the buffer row says so:
//   - more than half of the cameras sending video are weak (BridgeChannel.signalWeak); a lone
//     camera counts - it is all of them;
//   - for `adviceAfter` (20 s) in a row, so a burst that clears by itself does not raise it;
//   - closed with its x, it stays closed until the cameras recover or the buffer changes.

import Foundation

extension BridgeModel {

    /// How long most cameras must be weak before the card appears. 5 s raised it for single Wi-Fi
    /// bursts; 10 s still did (operator, 2026-11-29): a ~10 s burst lit the card AFTER the network
    /// had recovered, advising a change for a problem already gone. At 20 s - with the tag going
    /// off 5 s after the stutter stops - the frames must keep coming late for ~15 s in a row: the
    /// real, lasting case. The weak tag shows at once either way.
    private static let adviceAfter: TimeInterval = 20

    /// The connected Airlive cameras that send video and stamp their send times - the only sources
    /// whose signal is judged. Screen Mirroring, HDMI/USB capture and cameras older than 1.1.5 are
    /// never weak, so counting them would hide a weak camera behind them (swift review, 2026-11-29).
    var sendingCameras: [BridgeChannel] {
        channels.filter { $0.kind == .airlive && $0.isConnected && $0.videoActive && $0.signalJudged }
    }

    /// More than half of the cameras sending video are weak (and there is at least one). A camera
    /// still being checked after a buffer change does not count yet: the advice is about the
    /// buffer the operator has now, not the one they just left.
    private var mostCamerasWeak: Bool {
        let sending = sendingCameras
        let weak = sending.filter { $0.signalWeak && !$0.signalChecking }.count
        return weak * 2 > sending.count
    }

    /// The card's title: one camera sending video, most of several, or - opened by hand - how many.
    /// No channel name - the operator may rename it to anything, and the weak tile says which one.
    var bufferAdviceTitle: String {
        let sending = sendingCameras
        if sending.count <= 1 { return "Weak signal on camera" }
        if mostCamerasWeak { return "Weak signal on most cameras" }
        let weak = sending.filter { $0.signalWeak && !$0.signalChecking }.count
        return "Weak signal on \(weak) of \(sending.count) cameras"
    }

    /// The operator clicked "Weak signal": the card at once, without the 20 s wait, or away again.
    func toggleBufferAdvice() {
        if bufferAdviceVisible { dismissBufferAdvice(); return }
        bufferAdviceWork?.cancel()
        bufferAdviceWork = nil
        bufferAdviceDismissed = false
        bufferAdviceRequested = true
        bufferAdviceVisible = true
    }

    /// Re-evaluate on any weak-signal or check flip, connect or buffer change. On main.
    func refreshBufferAdvice() {
        let summary = currentSignalSummary
        if signalSummary != summary { signalSummary = summary }
        // Opened by hand: kept while any camera is weak, gone (and the request with it) once none is.
        if bufferAdviceRequested {
            if summary == .weak { return }
            bufferAdviceRequested = false
        }
        guard mostCamerasWeak else {
            bufferAdviceWork?.cancel()
            bufferAdviceWork = nil
            // Recovered - no camera weak at all - the next spell may advise again. A camera only
            // being checked is not recovered: a card the operator closed stays closed through the
            // re-anchors of a weak network (swift review, 2026-11-28).
            if !channels.contains(where: \.signalWeak) { bufferAdviceDismissed = false }
            if bufferAdviceVisible { bufferAdviceVisible = false }
            return
        }
        guard !bufferAdviceVisible, !bufferAdviceDismissed, bufferAdviceWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.bufferAdviceWork = nil
            guard self.mostCamerasWeak, !self.bufferAdviceDismissed else { return }
            self.bufferAdviceVisible = true
            print("[Bridge] 🟡 most cameras weak for \(Int(Self.adviceAfter)) s - suggesting a bigger latency buffer")
        }
        bufferAdviceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.adviceAfter, execute: work)
    }

    /// The buffer changed: the card about the old one goes at once (it may come back, see
    /// `refreshBufferAdvice`). On main.
    func hideBufferAdvice() {
        bufferAdviceRequested = false
        bufferAdviceWork?.cancel()
        bufferAdviceWork = nil
        if bufferAdviceVisible { bufferAdviceVisible = false }
    }

    /// The operator closed the card.
    func dismissBufferAdvice() {
        bufferAdviceDismissed = true
        bufferAdviceRequested = false
        bufferAdviceVisible = false
    }

    /// The next rung up, or nil when the buffer is already the largest.
    var nextLatencyBuffer: LatencyPreset? {
        let all = LatencyPreset.allCases
        guard let i = all.firstIndex(of: latencyBuffer), i + 1 < all.count else { return nil }
        return all[i + 1]
    }
}
