// Output.swift — the downstream-output contract.
//
// A `VideoOutput` is one re-publishing sink for a channel's decoded frames:
// NDI on the LAN, SRT to a remote ingest, or RTSP for a local server.  A
// channel owns zero or more of them and fans every decoded frame out to each.
//
// Concrete implementations (NDIOutput / SRTOutput / RTSPOutput) land in later
// phases — they depend on SDKs (NDI xcframework, HaishinKit) added to
// project.yml per phase.  This protocol is the stable seam they conform to so
// the channel/model layer is written against it now and never changes when the
// real outputs arrive.

import Foundation
import CoreVideo

/// The kind of downstream transport an output publishes to.  Raw values are
/// stable identifiers (persistable, shown in the UI as a badge).
///
/// Every kind below is a shipping transport — Virtual Camera was the last
/// placeholder and now runs like the rest.  The raw values are PERSISTED in saved
/// profiles, so never rename one.  `CaseIterable` so the "Add output" menu lists every
/// kind without a hand-maintained array that could drift from this enum.
enum OutputKind: String, CaseIterable, Identifiable {
    case ndi
    case hdmi   // fullscreen program on an external display (HDMI / any second screen)
    case srt
    case rtsp
    case vcam   // macOS Virtual Camera (sink-as-webcam)

    var id: String { rawValue }

    /// Operator-facing protocol name for badges, cards and the add menu.  The
    /// rawValue is a lowercase wire/identifier token; this is the human label.
    var displayName: String {
        switch self {
        case .ndi:  return "NDI"
        case .hdmi: return "HDMI Out"
        case .srt:  return "SRT"
        case .rtsp: return "RTSP"
        case .vcam: return "Virtual Camera"
        }
    }

    /// Short tag for the compact output-card badge.  `displayName` can be long
    /// ("Virtual Camera") and overflows the fixed badge slot — the long name
    /// lives in the card's name field; the badge stays a tight code.
    var badgeLabel: String {
        switch self {
        case .hdmi: return "HDMI"          // rawValue "hdmi" is already the tag, but be explicit
        // "VCAM" is a made-up abbreviation nobody has seen before; the kind has a short
        // real name, so it is used as-is.
        case .vcam: return "Virtual Camera"
        default:    return rawValue.uppercased()   // ndi → "NDI", srt → "SRT", …
        }
    }

    /// The tag in the collapsed Outputs strip, which is 48 pt wide: "Virtual Camera" wrapped and
    /// squeezed there (operator, 2026-10-25), so it is "VC" in the strip only - the card keeps the
    /// full name.
    var stripLabel: String { self == .vcam ? "VC" : badgeLabel }

    /// SF Symbol for the kind badge / add menu.  All chosen names exist on
    /// macOS 13 (no SF5 / macOS-14-only glyphs, no gen-numbered variants) so they
    /// render on the deployment target — a blank badge would look broken.
    var symbolName: String {
        switch self {
        case .ndi:  return "antenna.radiowaves.left.and.right"
        case .hdmi: return "display"
        case .srt:  return "dot.radiowaves.right"
        case .rtsp: return "network"
        case .vcam: return "video"
        }
    }

    /// Whether this transport is actually implemented.  Drives the "Soon" pill /
    /// disabled controls on placeholder cards and the add menu — the single
    /// source of truth so the card and the menu can never disagree about which
    /// kinds are real.
    var isImplemented: Bool { true }   // every kind ships now — Virtual Camera was the last placeholder

    /// Kinds there can only ever be ONE of, so the "Add output" menu stops offering a second.
    ///
    /// Virtual Camera: macOS publishes exactly ONE camera device, and the extension keeps one
    /// set of books for it — two cards would fight over the same sink, the second one's frames
    /// would be silently dropped, and switching either card off would kill the other's picture
    /// while its own card still read "on".
    var isSingleton: Bool { self == .vcam }
}

/// One downstream re-publishing sink.  Reference type (`AnyObject`) because an
/// output owns live resources — an NDI sender, an SRT socket, an encoder — that
/// have identity and a start/stop lifecycle; it is not a value.
///
/// Frame contract: the channel calls `send(_:timeNs:)` for every decoded frame
/// while the output `isLive`.  `timeNs` is a monotonic host timestamp in
/// nanoseconds used to pace / stamp the outgoing stream; the output must not
/// retain `pixelBuffer` past the call (copy if it needs to defer encoding).
protocol VideoOutput: AnyObject {
    /// Stable identity — survives rename and list reorder.
    var id: UUID { get }
    /// Operator-facing display name (e.g. "NDI: Studio LAN").  Renameable.
    var label: String { get set }
    /// Which transport this output publishes to.
    var kind: OutputKind { get }
    /// True once `start()` has brought the transport up and frames are flowing.
    var isLive: Bool { get }

    /// What this output adds to the camera's latency, at most, in ms - a FIXED property of how it
    /// hands frames on, never a measurement (operator, 2026-11-28: one figure that changes only
    /// with the latency buffer). nil = no figure (SRT / RTSP relay the camera's own stream).
    /// A REQUIREMENT, not only an extension default: the cards read it through `any VideoOutput`,
    /// and an extension-only member would always answer the default there.
    var addedLatencyMs: Int? { get }
    /// The program switched to another source. An output that paces frames on its own clock may
    /// drop a spare frame right there, where the picture changes anyway. A requirement for the
    /// same reason as `addedLatencyMs`.
    func programCut()

    /// Last transport failure as an operator-facing one-liner (nil = healthy).
    /// Set by start/bind/connect failures and CLEARED on the next success — the
    /// card renders it in red, so a failed toggle never collapses into the same
    /// silent "off" look as a never-clicked one.
    var lastError: String? { get }
    /// What the card shows under its controls: the line, its tone (red / yellow / grey) and at most
    /// one action (OutputNotice). Defaults to `lastError` in red.
    /// A requirement for the same reason as `addedLatencyMs`.
    var notice: OutputNotice? { get }

    /// Bring the transport up (open socket / create NDI sender / start encoder).
    func start()
    /// Tear the transport down and release all resources.
    func stop()
    /// Publish one decoded frame.  `timeNs` is a monotonic host time in
    /// nanoseconds.  No-op when not live.
    func send(_ pixelBuffer: CVPixelBuffer, timeNs: UInt64)

    /// Raw-H.264 passthrough hooks — used by RTSP and SRT (they forward the program
    /// camera's existing encode, no transcode).  Buffer outputs (NDI, HDMI, virtual camera)
    /// ignore them via the default no-op below.  `relayFormat` carries the
    /// length-prefixed SPS/PPS the camera sends once per connection and again with each keyframe
    /// a receiver asks for.
    func relayFormat(_ payload: Data)
    func relaySample(_ payload: Data, timestampMicros: Int64)

    /// Passthrough-CUT gating — implemented by every raw-H.264 output (RTSP / SRT), no-op for
    /// buffer outputs (NDI, HDMI, virtual camera).  `awaitFormat` drops forwarded samples until the new source's SPS/PPS
    /// arrives after a program CUT, so the new camera's H.264 is never decoded against the previous
    /// camera's parameter sets (#20).  `clearLastFormat`
    /// forgets the cached format when the program moves to a source with no raw H.264.
    func awaitFormat()
    func clearLastFormat()

    /// Clear `lastError` — the operator ✕-dismissed the message on the card.  A NEW failure re-sets it,
    /// so dismissing hides the current line without silencing future ones.  No-op by default.
    func clearError()

    /// Transport-specific config string from the output card's second field — e.g.
    /// the SRT destination `srt://host:port`.  Defaults to a no-op (NDI group / RTSP
    /// path are not wired today); only SRT stores it.
    var config: String { get set }
}

extension VideoOutput {
    /// nil for the outputs that do not take decoded frames (SRT / RTSP relay the camera's own
    /// stream; their latency is a different measure, not built yet).
    var addedLatencyMs: Int? { nil }
    /// Only the virtual camera paces on its own clock.
    func programCut() {}
    func relayFormat(_ payload: Data) {}
    func relaySample(_ payload: Data, timestampMicros: Int64) {}
    func awaitFormat() {}
    func clearLastFormat() {}
    func clearError() {}
    var config: String { get { "" } set {} }
    var lastError: String? { nil }
    var notice: OutputNotice? { lastError.map { OutputNotice(text: $0) } }
}

/// The line under an output card's controls, and the one thing it offers to do about it.
struct OutputNotice: Equatable {
    /// ONE rule for every card (operator, 2026-12-13: some needed steps were red, some grey):
    ///   - problem (red): it failed and the cause is not a step the operator simply takes;
    ///   - action (yellow): it works once the operator does the one thing the line says;
    ///   - guidance (grey): nothing to do - something is in progress or for information only.
    enum Tone { case problem, action, guidance }
    /// The single control the notice carries, if any.
    enum Action: Equatable {
        /// Relaunch the Bridge: the only remedy when a camera this process cannot list is running.
        case reopenBridge
        /// System Settings → General → Login Items & Extensions, where camera extensions are
        /// approved and switched on.
        case openSystemSettings
        /// Switch the output on - for a notice whose remedy is exactly that (reinstalling after a
        /// removal): a direct button beats telling the operator where the switch is.
        case turnOn(String)
    }

    let text: String
    var tone: Tone = .problem
    var action: Action? = nil
    /// Whether the ✕ is offered. A notice that reports the state of the machine leaves on its own
    /// when the state changes; a ✕ that hid it for a moment would only invite a second look.
    var dismissable = true
}
