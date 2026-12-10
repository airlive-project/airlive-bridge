// Channel.swift — one camera channel.
//
// A `BridgeChannel` is one receiver slot the iPhone connects to: it owns a
// `ChannelReceiver` (the TCP listener + Bonjour service + decoder, built in the
// receiver phase), publishes the latest decoded frame for preview, mirrors the
// camera's reported state, and fans every frame out to its downstream outputs.
//
// This file is FOUNDATION: the published surface and the public methods are
// final, but `start()` / `stop()` / `send(_:)` only wire to `receiver` once the
// receiver type exists.  The bodies here are minimal-but-correct — they manage
// the model-side state (isConnected, output fan-out gating) and forward to the
// receiver when present, so the receiver-phase agent only has to set `receiver`
// and implement `ChannelReceiver`.

import Foundation
import CoreVideo
import AVFoundation
import AppKit

/// One camera channel in the Bridge.  `ObservableObject` (not `@Observable`) so
/// it works on macOS 13 — the deployment target — where the `@Observable`
/// macro is unavailable.
final class BridgeChannel: ObservableObject, Identifiable {

    /// Stable routing id — survives rename and list reorder.
    let id: UUID

    /// What feeds this channel: the Airlive app (ARLV), a UVC capture card (HDMI),
    /// or AirPlay.  Decides which receiver `start()` builds.
    let kind: ChannelKind

    /// For `.capture` channels: the `AVCaptureDevice.uniqueID` of the capture card.
    let captureDeviceID: String?

    /// Renameable, iPhone-facing source label.  Published in the receiver's
    /// Bonjour TXT (`src`) so a channels-aware iPhone shows this name.  Setting
    /// it directly only updates the model; use `rename(_:)` to also push the new
    /// name to the receiver.
    @Published var name: String

    /// True while an iPhone is connected to this channel's receiver.
    @Published var isConnected: Bool = false {
        didSet { if isConnected != oldValue { onConnectivityChanged?() } }
    }

    /// Fired on main when EITHER transport's connected state flips (see `controlConnected`).
    /// The model uses it to re-assert tally to a (re)connected camera and clear a stale tally
    /// border from a fully-disconnected one.  Set by `BridgeModel` at channel creation.
    var onConnectivityChanged: (() -> Void)?

    /// Fired on main when the derived `videoActive` flips (camera toggles control-only ↔ video via
    /// delivery mode) WITHOUT a connectivity edge — the case `onConnectivityChanged` misses.  The
    /// model re-picks the program feed mode so the program keeps flowing to every output across the
    /// change.  Set by `BridgeModel` at channel creation.
    var onVideoActiveChanged: (() -> Void)?

    /// The camera has sent nothing for `BridgeChannelReceiver.silenceThreshold` while still
    /// connected: it lost its route and will resume on the same connection, or the connection
    /// will close on its own. Set by the receiver (main); the picture side reads `signalLost`.
    @Published var linkSilent = false {
        didSet { if linkSilent != oldValue { onSignalLostChanged?() } }
    }

    /// Weak signal: the network keeps making frames miss their slot - the picture visibly
    /// stutters, though it is still there (rules in BridgeChannelReceiver.noteSignalQuality). A
    /// yellow "Weak signal" tag on the channel's rail row and a yellow Wi-Fi icon on its multiview
    /// tile; the director can cut away before it fails. Set by the receiver (main).
    @Published var signalWeak = false {
        didSet { if signalWeak != oldValue { onSignalWeakChanged?() } }
    }

    /// A weak camera started a new timeline (the delay changed, or the camera's path re-anchored)
    /// and is being judged again: `signalWeak` stays true, the rail tag turns into a grey
    /// "Checking" and the tile icon hides, and the verdict either clears both or brings the
    /// yellow back. A reconnect does not check: it starts the camera from good. Set by the
    /// receiver (main).
    @Published var signalChecking = false {
        didSet { if signalChecking != oldValue { onSignalWeakChanged?() } }
    }

    /// The camera stamps its frames with their send time (camera 1.1.5+), so its signal is judged.
    /// An older camera is never weak and never counts towards the advice or the status row: without
    /// the stamp a late frame cannot be told from a pause on the phone (operator, 2026-11-30). Set
    /// by the receiver (main).
    @Published var signalJudged = false {
        didSet { if signalJudged != oldValue { onSignalWeakChanged?() } }
    }

    /// Fired on main when `signalWeak`, `signalChecking` or `signalJudged` flips. Set by `BridgeModel` (the
    /// raise-the-buffer advice).
    var onSignalWeakChanged: (() -> Void)?

    /// Connected, meant to send video, and silent: no picture is coming. Shown as "No signal",
    /// kept off the program (black instead) and out of Auto Cut's draw. A Control-only camera is
    /// quiet by nature, so silence there is not a lost picture.
    var signalLost: Bool { linkSilent && isConnected && videoActive }

    /// Fired on main when `linkSilent` flips. Set by `BridgeModel` at channel creation.
    var onSignalLostChanged: (() -> Void)?

    /// Fired on main for each state snapshot the camera sends (coalesced to ~1 Hz). A camera whose
    /// route dropped darkens its lamp and sends its state when the route returns (camera
    /// `handleLinkViability`), so the model answers every state with the current tally; the camera
    /// ignores an unchanged cue. Set by `BridgeModel`.
    var onStateReceived: (() -> Void)?

    /// Fired on main when the camera's own Tally switch flips (`tallyAllowed`). Tally is sent only
    /// when a bus changes, so a camera that turns tally back ON would otherwise stay dark until the
    /// next cut; the model sends it its current cue. Set by `BridgeModel` at channel creation.
    var onTallyAllowedChanged: (() -> Void)?

    /// This camera's measured time from its sensor to Bridge output, in ms (`CameraClock`). nil
    /// until the delay has locked and a fast clock sample exists, and for anything that cannot be
    /// measured (Screen Mirroring, a camera without `clockSync`). Set once per playout timeline by
    /// the receiver (main), so it never flickers. The model turns these into one program number.
    @Published var cameraLatencyMs: Int? {
        didSet { if cameraLatencyMs != oldValue { onCameraLatencyChanged?() } }
    }

    /// Fired on main when `cameraLatencyMs` changes. Set by `BridgeModel` at channel creation.
    var onCameraLatencyChanged: (() -> Void)?
    /// Fired on main when `extraDelayMs` changes. The model otherwise HOLDS its figure while the
    /// source camera re-locks (right for a lens switch or an outage), which here would show the
    /// figure of the old delay for ~3 s (swift review, 2026-11-29).
    var onExtraDelayChanged: (() -> Void)?

    /// "Has a live picture" gate for the no-signal overlay — a LOW-FREQUENCY
    /// published flag, NOT the per-frame buffer.  Set once when video starts,
    /// nil on disconnect/clear; views read `latestFrame == nil` only to decide
    /// whether to show the "no signal" overlay (per-frame pixels go via the
    /// mirror path below, never through `@Published`, which froze preview on one
    /// frame and re-rendered the whole tree).
    @Published var latestFrame: CVPixelBuffer?

    // MARK: - Live frame mirroring (Studio's "decode once → show in many")
    //
    // The receiver calls `publishFrame` with each decoded buffer; MirrorVideoView
    // tiles observe `newFrameNotification` and point their OWN `CALayer.contents`
    // at `latestPixelBuffer`.  The same IOSurface-backed buffer can feed any
    // number of mirrors (multiview thumbnail + big Program + big Preview) with
    // zero extra decodes and no single-parent layer problem.

    static let newFrameNotification = Notification.Name("AirliveBridgeChannelNewFrame")

    private var _latestPixelBuffer: CVPixelBuffer?
    private let pixelBufferLock = NSLock()
    /// Thread-safe snapshot of the most recent decoded frame (read off-main by
    /// mirror tiles in their notification handler).
    var latestPixelBuffer: CVPixelBuffer? {
        pixelBufferLock.lock(); defer { pixelBufferLock.unlock() }
        return _latestPixelBuffer
    }

    /// Clockwise present rotation (0/90/180/270) from the camera's snapshot.  Written on main (the
    /// receiver's StateSnapshot apply), read OFF main by the mirror + aspect path — a plain Int there
    /// is a formal data race (a torn 0→90 read desyncs aspect vs transform). Guarded by its own lock.
    private var _outputRotation: Int = 0
    private let rotationLock = NSLock()
    var outputRotation: Int {
        get { rotationLock.lock(); defer { rotationLock.unlock() }; return _outputRotation }
        set { rotationLock.lock(); _outputRotation = newValue; rotationLock.unlock() }
    }

    /// On-screen aspect (width/height) derived from the LIVE buffer's real pixel
    /// dimensions: AirPlay reports a portrait iPhone screen, Airlive a landscape
    /// frame.  Preview panes bind to this so the image fits instead of floating in
    /// a fixed 16:9 box.  Updated only when it actually changes (never per frame).
    @Published var displayAspect: Double = 16.0 / 9.0
    private var _lastAspect: Double = 16.0 / 9.0
    /// Guards the `_lastAspect` compare-and-set.  `updateDisplayAspect` runs off main
    /// on the receiver's present thread; a combined "Screen Mirroring + Control" channel
    /// has TWO receivers (AirPlay video + control-side ARLV) that can both call
    /// `publishFrame`, so the read-compare-write must be atomic — same reasoning as
    /// `rotationLock` above.
    private let aspectLock = NSLock()

    /// Receiver entry point: store the latest frame and notify mirrors.  Called on
    /// the receiver's present thread (OFF main) so a busy main thread can never
    /// freeze the live preview.  Pass nil to blank every mirror ("no signal").
    func publishFrame(_ buffer: CVPixelBuffer?) {
        pixelBufferLock.lock(); _latestPixelBuffer = buffer; pixelBufferLock.unlock()
        if let buffer { updateDisplayAspect(buffer) }
        NotificationCenter.default.post(name: Self.newFrameNotification, object: self)
    }

    /// Recompute the display aspect from the buffer's real dims.  A 90/270 rotation
    /// hint (Airlive Option-B vertical: landscape buffer shown upright) swaps W/H.
    /// Off-main; publishes on main only on a real change to avoid per-frame hops.
    private func updateDisplayAspect(_ buffer: CVPixelBuffer) {
        let w = Double(CVPixelBufferGetWidth(buffer))
        let h = Double(CVPixelBufferGetHeight(buffer))
        guard w > 0, h > 0 else { return }
        let aspect = (outputRotation % 180 != 0) ? h / w : w / h
        aspectLock.lock()
        if abs(aspect - _lastAspect) < 0.001 { aspectLock.unlock(); return }
        _lastAspect = aspect
        aspectLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.displayAspect = aspect }
    }

    /// The camera's last-reported state (ISO, lens, fps, …).  Drives the remote
    /// control UI.  nil until the first `.control` snapshot arrives.
    @Published var remote: StateSnapshot? {
        didSet {
            // Program feed mode keys off `videoActive` (control-only ↔ video+control).  A mid-stream
            // delivery-mode flip changes it with NO connectivity edge, so fire a dedicated hook the
            // model uses to re-pick the program feed mode — else an on-air camera going control-only
            // strands the program in `.passthrough` (raw H.264 that stopped coming) → dead air, or the
            // reverse leaves it on black.  A combined channel is always video-active (AirPlay side), so
            // its ARLV `videoActive=false` must not fire this.
            if kind != .screenMirroringPlusControl,
               (oldValue?.videoActive ?? true) != (remote?.videoActive ?? true) {
                onVideoActiveChanged?()
            }
            // The camera's own Tally switch. Fires on the flip only, never per snapshot: the camera
            // reports its state often, and a cue answered to every report is a stream of packets
            // the phone has to handle for nothing.
            if (oldValue?.tallyEnabled ?? true) != tallyAllowed {
                onTallyAllowedChanged?()
            }

            // STICKY optimistic-lens reconcile.  Keep showing the operator's pick until EITHER the
            // camera confirms it, OR the camera moves to a genuinely DIFFERENT lens (changed on the
            // phone).  Do NOT drop it on a mere stale readback: some cameras keep reporting the old
            // lens for a beat after a switch, so a timeout-revert lit the OLD tile again even though
            // the video already changed — the "clicked 0.5×, top still shows 1×" bug.  No timeout.
            guard let p = pendingLens else { return }
            let newLens = remote?.lens
            if newLens == p {
                pendingLens = nil                 // confirmed → the camera drives the highlight again
            } else if newLens != oldValue?.lens {
                pendingLens = nil                 // camera jumped to a DIFFERENT lens (phone) → follow it
            }
            // else: lens unchanged and ≠ our pick → command still in flight → keep showing the pick
        }
    }

    // ── Peer protocol caps (from the camera's hello) ─────────────────────────────
    /// Capability strings the connected camera declared in its `hello` (e.g. "lut",
    /// "stabilization", "colorSpace", "focusPoint", "exposurePoint").  New-surface pickers gate
    /// on these — no flag (legacy camera) → that picker is hidden.  Cleared on disconnect.
    @Published var peerCaps: [String] = [] {
        // A camera that can be measured just introduced itself: the latency row starts its spinner.
        didSet { if peerCaps != oldValue { onCameraLatencyChanged?() } }
    }
    func hasCap(_ c: String) -> Bool { peerCaps.contains(c) }

    // ── Optimistic lens selection ─────────────────────────────────────────────────
    /// Set the INSTANT the operator taps a lens tile (or hits its shortcut) so the blue highlight
    /// moves immediately on the Mac — instead of waiting the network round-trip for the camera's
    /// confirming `StateSnapshot`.  Sticky (see `remote.didSet`): the pick holds until the camera
    /// confirms it or genuinely switches to another lens.  nil → `remote.lens` drives the highlight.
    @Published var pendingLens: String?

    /// The lens the UI highlights: the optimistic pick if one is in flight, else the camera truth.
    var selectedLens: String? { pendingLens ?? remote?.lens }

    /// Tap/shortcut a lens: highlight it instantly (optimistic) AND send the command.
    func selectLens(_ label: String) {
        pendingLens = label
        send(.setLens(label))
    }

    // ── Delivery-mode / operator-gate accessors (read off `remote`; the camera is
    //    the source of truth — see docs/DELIVERY-MODE-DESIGN.md).  A nil snapshot
    //    (AirPlay / capture / pre-connect) reads the safe legacy default. ──────────
    /// Is the camera CURRENTLY sending its own Airlive video?  The UI keys its video
    /// tile off THIS, never off a requested mode (protocol invariant W1).  nil remote
    /// (AirPlay / capture) → true: those sources always carry their own video.  A combined
    /// "Screen Mirroring + Remote Control" channel is ALWAYS video-active — its picture is the
    /// AirPlay side, even though its ARLV control side reports `videoActive=false` (control-only).
    var videoActive: Bool {
        if kind == .screenMirroringPlusControl { return true }
        return remote?.videoActive ?? true
    }
    /// Operator's "Remote control" gate (default on).  Off → camera drops set-commands.
    var remoteControlAllowed: Bool { remote?.remoteControlAllowed ?? true }
    /// Operator's "Tally light" gate (default on).  Off → camera ignores tally cues.
    var tallyAllowed: Bool { remote?.tallyEnabled ?? true }
    /// Camera-side operator name (Settings → Live), for display / AirPlay binding.
    /// Empty unless an Airlive camera reported one.
    var cameraDeviceName: String { remote?.deviceName ?? "" }

    /// Operator toggle to hide this channel's preview (saves the per-frame
    /// CALayer update when the operator isn't watching it).  The receiver
    /// consults it to gate preview repaints.
    @Published var previewEnabled: Bool = true

    /// Jitter-buffer depth applied to this channel's output.  Forwarded live to
    /// the receiver so a mid-stream change re-anchors the playout timeline.
    // Default .normal (+120 ms, SRT's own default): a stream that hitches on air is worse than one
    // that runs 120 ms later — real Wi-Fi jitter is what an operator actually meets, and the
    // out-of-the-box picture should be STEADY.  .lowest stays one click away for a wired/strong link
    // (it feeds both the preview mirrors and the program/NDI output, so it cuts both together).
    @Published var delay: LatencyPreset = .normal {
        didSet {
            guard delay != oldValue else { return }
            // The figure belongs to the old delay: gone NOW, on main, before any card redraws
            // (field, 2026-11-28: a card added the old figure up at once and kept it - lower
            // buffer, BIGGER figure). A publish of the old timeline still on its way is turned away
            // by `publishCameraLatency`, which checks the delay it was measured at.
            cameraLatencyMs = nil
            receiver?.updateDelay(delay)
        }
    }

    /// The playout delay a camera latency must have been measured at to be shown, seconds.
    private var effectiveDelaySeconds: Double { delay.seconds + Double(extraDelayMs) / 1000 }

    /// The receiver measured a timeline's camera latency at `bufferSeconds`. Shown only if that is
    /// still this channel's delay - never a stale figure from before a change. On main.
    func publishCameraLatency(_ ms: Int, bufferSeconds: Double) {
        guard abs(bufferSeconds - effectiveDelaySeconds) < BridgeChannelReceiver.delayChangeEpsilon else { return }
        cameraLatencyMs = LatencyFigure.rounded(Double(ms))   // rounded ONCE, here: every view shows it as is
    }

    /// New timeline or gone: the figure goes, and so does a give-up - the next timeline tries again.
    func clearCameraLatency() {
        cameraLatencyMs = nil
        cameraLatencyUnavailable = false
    }

    /// The receiver gave up on a figure for this timeline: the link never answered a clock request
    /// fast enough to state it (BridgeChannelReceiver.giveUpCameraLatency). The card shows "-"
    /// rather than a spinner that never ends. On main.
    @Published var cameraLatencyUnavailable = false {
        didSet { if cameraLatencyUnavailable != oldValue { onCameraLatencyChanged?() } }
    }

    /// Video this Bridge can measure: an Airlive Camera's own stream, from a build that answers
    /// clock requests, on a link that has not been given up on. A combined channel's picture is
    /// Screen Mirroring - never measured.
    var sendsMeasurableVideo: Bool {
        kind == .airlive && videoActive && hasCap("clockSync") && !cameraLatencyUnavailable
    }

    /// Hard ceiling for `extraDelayMs`.  This delay is paid in DECODED frames held in RAM
    /// (BridgeChannelReceiver's `frameRing`; the AirPlay path retains one closure per frame), so
    /// the cost is ~3.1 MB per 1080p frame — ≈190 MB per SECOND at 60 fps, per channel.  2 s is
    /// already far past any real use: this control exists to line a fast source up with a slower
    /// one (AirPlay mirroring ≈200-500 ms, capture cards ≈100 ms), so legitimate values are tens
    /// to a few hundred ms.  Without a cap a typo ("10000") quietly eats gigabytes and starves the
    /// decoder's buffer pool.
    static let maxExtraDelayMs = 2000

    /// Precise ADDITIONAL playout delay (ms) on top of `delay`'s preset — set in the
    /// channel's gear settings to align this source with slower cameras (multicam sync).
    /// Forwarded live to the receiver.  CLAMPED here, the one choke point every path goes
    /// through (UI field, ± steppers, profile load), so no caller can smuggle a huge value in.
    @Published var extraDelayMs: Int = 0 {
        didSet {
            let clamped = Swift.min(Swift.max(0, extraDelayMs), Self.maxExtraDelayMs)
            if clamped != extraDelayMs { extraDelayMs = clamped; return }   // re-entry settles at the bound
            guard extraDelayMs != oldValue else { return }
            cameraLatencyMs = nil   // measured at the old delay, see `delay`
            onExtraDelayChanged?()  // the model drops the shown figure too if it was this channel's
            receiver?.updateExtraDelay(extraDelayMs)
        }
    }

    // MARK: - "Screen Mirroring + Remote Control" — two transports, one channel ("killer combo")
    //
    // A `.screenMirroringPlusControl` channel runs BOTH receivers for the SAME phone: an AirPlay
    // (UxPlay) receiver for VIDEO (`receiver`) and a control-only ARLV receiver for CONTROL +
    // tally (`controlReceiver`).  The phone screen-mirrors (video) AND connects the Airlive app
    // (control-only — no second encode, cool phone) to the same-named channel.  Video state
    // (isConnected / latestFrame / publishFrame) comes from the AirPlay side; control state
    // (`remote`, `controlConnected`) from the ARLV side.  See docs/DELIVERY-MODE-DESIGN.md.

    /// True while the ARLV control connection (Airlive app) is up.  Separate from `isConnected`
    /// (the video / AirPlay side) so one transport connecting doesn't imply the other.
    @Published var controlConnected: Bool = false {
        didSet { if controlConnected != oldValue { onConnectivityChanged?() } }
    }

    /// Whether the remote-control connection is live: the ARLV control side for a combined
    /// channel, else the channel's single connection.  Drives the control panel's enabled state.
    var remoteControlConnected: Bool {
        kind == .screenMirroringPlusControl ? controlConnected : isConnected
    }

    /// True when EITHER transport is live — the video side (`isConnected`) or the control side
    /// (`controlConnected`).  For a combined channel control can be up while video is down (or
    /// vice-versa); the rail status icon + delete-confirm guard key off this so a live control
    /// link is never shown as "disconnected".
    var anyConnected: Bool { isConnected || controlConnected }

    /// Only an ARLV (Airlive Camera) channel emits raw H.264 access units that the PASSTHROUGH
    /// outputs (RTSP / SRT) re-publish without transcoding.  AirPlay, combined
    /// (its video is AirPlay), and capture (BGRA) produce only DECODED frames — they can feed
    /// NDI but NOT the passthrough outputs.  The model warns the operator when the program lacks
    /// this so those outputs don't go silently black.
    var producesRawH264: Bool { kind == .airlive }

    /// Program taps: set by `BridgeModel` on the channel that is currently the
    /// program source (PGM in Multiview, the selected camera in Solo) and nil on
    /// every other channel.  Switching the source just moves the closures.
    ///
    /// `onProgramFrame` — the DECODED frame, for buffer outputs (NDI).
    /// `onProgramSample` / `onProgramFormat` — the RAW H.264 ARLV payloads, for
    /// the passthrough outputs (forward the camera's existing encode, no transcode).  `onProgramFormat` carries the length-prefixed SPS/PPS the
    /// camera sends once per connection and again with each keyframe a receiver asks for.
    // ALL THREE taps are written on MAIN (BridgeModel, on a program switch) and read on the
    // receiver's network queue, once per encoded frame.  They are lock-guarded so the receiver can
    // call them DIRECTLY from that queue.  Previously the receiver hopped every packet through
    // `DispatchQueue.main.async` just to read these safely — which put the outgoing video for
    // RTSP / SRT in the same queue as SwiftUI's rendering of the multiview, previews and controls.
    // The operator saw exactly that: a picture that was perfectly smooth INSIDE the Bridge (its
    // preview is paced off-main from the decoded ring) but juddered once sent out, because the
    // outgoing path inherited the UI thread's scheduling.  The taps only hand a payload to an output that
    // immediately re-dispatches to its own queue, so nothing here needs the main thread at all.
    //
    // `onProgramFrame` was left on main in that first pass, because NDI / HDMI / the virtual
    // camera take a decoded CVPixelBuffer rather than raw bytes.  It carried the same defect for
    // the same reason and is now guarded the same way — see ProgramBus.swift for the other half,
    // the output list those outputs are read from.
    private let programTapLock = NSLock()
    private var _onProgramFrame: ((CVPixelBuffer, UInt64) -> Void)?
    private var _onProgramSample: ((Data, Int64) -> Void)?
    private var _onProgramFormat: ((Data) -> Void)?

    var onProgramFrame: ((CVPixelBuffer, UInt64) -> Void)? {
        get { programTapLock.lock(); defer { programTapLock.unlock() }; return _onProgramFrame }
        set { programTapLock.lock(); _onProgramFrame = newValue; programTapLock.unlock() }
    }

    var onProgramSample: ((Data, Int64) -> Void)? {
        get { programTapLock.lock(); defer { programTapLock.unlock() }; return _onProgramSample }
        set { programTapLock.lock(); _onProgramSample = newValue; programTapLock.unlock() }
    }
    var onProgramFormat: ((Data) -> Void)? {
        get { programTapLock.lock(); defer { programTapLock.unlock() }; return _onProgramFormat }
        set { programTapLock.lock(); _onProgramFormat = newValue; programTapLock.unlock() }
    }

    // Receiver-password auth is GLOBAL (one password for the whole Bridge) and
    // lives on `BridgeModel`; the model pushes it to this channel's receiver via
    // `receiver.updateAuth(...)` on start and on change.  Nothing per-channel here.

    /// The owned receiver — TCP listener + Bonjour + decoder.  For a combined channel this is
    /// the AirPlay (video) receiver; for every other kind it's the single receiver.
    var receiver: ChannelReceiver?

    /// The ARLV control-only receiver — ONLY for a `.screenMirroringPlusControl` channel (the
    /// Airlive app connects here for control + tally; the camera gates its video encoder).
    var controlReceiver: ChannelReceiver?

    init(id: UUID = UUID(), name: String, kind: ChannelKind = .airlive,
         captureDeviceID: String? = nil, delay: LatencyPreset = .normal) {
        self.id = id
        self.name = name
        self.kind = kind
        self.captureDeviceID = captureDeviceID
        self.delay = delay
    }

    // MARK: - Lifecycle

    /// Bring the channel online: start the receiver (listener + Bonjour).
    /// Idempotent.  Outputs are NOT per-channel — they live on the model's program
    /// bus, fed via `onProgramFrame` when this channel is the program source.
    ///
    /// The concrete `BridgeChannelReceiver` is created lazily here (not in
    /// `init`) so an unstarted channel holds no listener / Bonjour service, and
    /// so the model layer can construct channels cheaply in tests.
    func start(order: Int = 0) {
        if receiver == nil {
            switch kind {
            case .capture:
                receiver = CaptureDeviceReceiver(channel: self, deviceID: captureDeviceID)
            case .airplay:
                receiver = AirPlayReceiver(channel: self, name: name)   // advertises as this Apple-TV name
            case .airlive:
                receiver = BridgeChannelReceiver(channel: self, order: order)
            case .screenMirroringPlusControl:
                // ONE channel, TWO transports for the same phone: AirPlay = video,
                // ARLV (control-only) = control + tally.  Same name so the phone sees one
                // "Camera X" in both Screen Mirroring and the Airlive app.
                receiver = AirPlayReceiver(channel: self, name: name)                       // video
                controlReceiver = BridgeChannelReceiver(channel: self, order: order, controlSide: true)  // control-only
            }
        }
        receiver?.start()
        controlReceiver?.start()
        // The global auth config is pushed to this channel's receiver(s) by `BridgeModel`
        // (right after start, and whenever it changes) — see BridgeModel.applyAuth.
    }

    /// Take the channel offline: stop the receiver, blank the mirrors, and clear
    /// the transient connection state so the UI reflects "not connected".
    ///
    /// The `@Published` writes must run on the main thread (SwiftUI state).  The
    /// sole current caller (`BridgeModel.removeChannel`) is already on main, but a
    /// future off-main caller must not tear SwiftUI state from a background thread
    /// — so the UI-side cleanup is hopped to main explicitly while the receiver
    /// teardown (thread-safe) runs inline.
    func stop() {
        onProgramFrame = nil
        onProgramFormat = nil
        onProgramSample = nil
        receiver?.stop()
        controlReceiver?.stop()
        publishFrame(nil)   // blank every mirror tile to black ("no signal")
        let clearUI = { [weak self] in
            guard let self else { return }
            self.isConnected = false
            self.controlConnected = false
            self.latestFrame = nil
        }
        if Thread.isMainThread {
            clearUI()
        } else {
            DispatchQueue.main.async(execute: clearUI)
        }
    }

    // MARK: - Remote control

    /// Send a control command to the connected iPhone (Mac → iPhone).  Routes to the control
    /// connection — the ARLV control receiver for a combined channel (AirPlay has no
    /// back-channel), else the single receiver.  No-op when nothing is connected.
    func send(_ msg: ControlMessage) {
        (controlReceiver ?? receiver)?.send(msg)
    }

    // MARK: - Rename

    /// Rename the channel and push the new label to both receivers so the Bonjour TXT (`src`)
    /// and the AirPlay advertise name update for the iPhone.
    func rename(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        name = trimmed
        receiver?.rename(trimmed)
        controlReceiver?.rename(trimmed)
    }

    // MARK: - Fan-out to both receivers (combined channel)

    /// Push the global auth config to every receiver this channel owns.  AirPlay no-ops it;
    /// the ARLV receiver(s) apply it.
    func updateAuth(require: Bool, password: String, disconnectNow: Bool) {
        receiver?.updateAuth(require: require, password: password, disconnectNow: disconnectNow)
        controlReceiver?.updateAuth(require: require, password: password, disconnectNow: disconnectNow)
    }

    /// Advertise this channel's order on every receiver (ARLV uses it; AirPlay no-ops).
    func updateOrder(_ index: Int) {
        receiver?.updateOrder(index)
        controlReceiver?.updateOrder(index)
    }

    /// Mark whether this channel feeds the program bus, on every receiver (H1 gate).
    func setProgramSource(_ isProgram: Bool) {
        receiver?.setProgramSource(isProgram)
        controlReceiver?.setProgramSource(isProgram)
    }
}
