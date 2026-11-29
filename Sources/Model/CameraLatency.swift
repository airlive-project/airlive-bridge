// CameraLatency.swift
//
// The one Output latency number the operator types into the audio delay, built from the
// per-camera measurements (`BridgeChannel.cameraLatencyMs`, see CameraClock.swift).
//
// Rules agreed with the operator, 2026-11-22:
//   - the playout path is not changed; this only reports what it already does;
//   - the number comes from the first camera that has a measurement, and then holds - a new
//     camera never moves it (a different number with every new camera reads as broken);
//   - it follows that camera's own re-measure (a delay change re-locks every camera), and keeps
//     showing while that camera is briefly re-locking (a lens switch, a short outage);
//   - it moves to another camera only when that camera is gone (disconnected or removed), and
//     is nil when no camera has a measurement.
//   - shown rounded to 5 ms (`LatencyFigure`): the clock sample is good to a few ms, and single
//     milliseconds only made the figure flicker.
// Cameras whose own latency is outside the window people do not notice (EBU R37: sound at most
// 40 ms early, 60 ms late) get a note on their tile - a later step, after the live run.

import Foundation

extension BridgeModel {

    /// Re-derive `cameraLatencyMs` from the channels. On main, on any channel's change.
    func refreshCameraLatency() {
        if let id = cameraLatencySourceID,
           let source = channels.first(where: { $0.id == id }),
           source.isConnected {
            // Still here: follow its re-measure, and hold the shown number while it re-locks.
            if let ms = source.cameraLatencyMs { setCameraLatency(ms) } else { refreshProgramMeasured() }
            return
        }
        // No source, or it left: take the first camera, in list order, that has a measurement.
        let next = channels.first { $0.isConnected && $0.cameraLatencyMs != nil }
        cameraLatencySourceID = next?.id
        setCameraLatency(next?.cameraLatencyMs)
    }

    /// The latency buffer changed: the number belongs to the old one, gone now (every channel
    /// dropped its own in the same main-queue turn). The source camera stays the source.
    func dropCameraLatency() { setCameraLatency(nil) }

    private func setCameraLatency(_ ms: Int?) {
        if cameraLatencyMs != ms { cameraLatencyMs = ms }
        let measuring = ms == nil && channels.contains {
            $0.isConnected && $0.sendsMeasurableVideo
        }
        if cameraLatencyMeasuring != measuring { cameraLatencyMeasuring = measuring }
        refreshProgramMeasured()
    }

    /// Is the camera on air one whose latency is measured? On main, for the cards.
    private func refreshProgramMeasured() {
        let onAir = channels.first { $0.id == effectiveProgramID }
        let measured: Bool
        let pending: Bool
        if let onAir, onAir.isConnected {
            // A live source on air: its own figure, or "-" for one that is never measured
            // (Screen Mirroring, an older camera).
            measured = cameraLatencyMs != nil && onAir.videoActive && onAir.cameraLatencyMs != nil
            pending = !measured && onAir.sendsMeasurableVideo
        } else {
            // Black on air (nothing cut yet, or an empty channel): the audio delay is set BEFORE
            // going live, so the card shows the connected camera's figure (operator, 2026-11-29:
            // with Cam 1 staged in Preview at launch the card stayed "-").
            measured = cameraLatencyMs != nil
            pending = !measured && channels.contains { $0.isConnected && $0.sendsMeasurableVideo }
        }
        if programLatencyMeasured != measured { programLatencyMeasured = measured }
        if programLatencyPending != pending { programLatencyPending = pending }
    }
}
