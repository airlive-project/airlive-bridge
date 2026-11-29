// CameraClock.swift
//
// Where an Airlive Camera's capture clock sits against this Mac's clock, measured the NTP way
// over the control channel. It exists for one number: Output latency, the time from the camera
// sensor to Bridge output, which an operator types into the audio delay once.
//
// A frame's timestamp is on the camera's `session.synchronizationClock`; the playout schedule is
// on this Mac's `CACurrentMediaTime`. With the offset between the two, a frame's capture moment
// becomes a Mac time, and its scheduled output moment minus that is the latency. Nothing here
// touches the playout path - it only reads what the schedule already decided.
//
// Agreed with the camera chat, 2026-11-22:
//   - `clockPing {id}` -> `clockPong {id, t}`, only to a camera with the `clockSync` cap;
//   - a burst of up to `burstMax` pings `burstSpacing` apart on connect, ending early on the
//     first reply under `goodRTT`, then one every `steadyInterval`;
//   - pings only while video flows (the receiver asks from its frame path, so control-only mode
//     sends none and never wakes the phone's radio);
//   - the best sample is the shortest round trip of the last `window` - never "of all time",
//     because the session's clock may change (a session restart);
//   - nothing carries across a reconnect (the receiver replaces the whole value);
//   - the camera numbers its clock (`epoch`, +1 per change of its synchronizationClock): a reply
//     on a newer clock, or an unasked `clockChanged`, throws every older sample away and starts
//     a fresh burst - one old-clock sample left in the window would put the number seconds off.
//
// The error of a sample is at most half its round trip: offset = t - (sent + received) / 2.
// Queue-confined to the receiver's queue; pure value, no I/O.

import Foundation

struct CameraClock {

    /// One measured round trip.
    struct Sample {
        let at: TimeInterval     // Mac time the reply arrived
        let rtt: Double          // seconds
        let offset: Double       // camera clock minus Mac clock, seconds
        var error: Double { rtt / 2 }
    }

    /// 150-200 ms apart, agreed with the camera chat.
    static let burstSpacing: TimeInterval = 0.175
    /// 5-8 pings on connect, agreed with the camera chat.
    static let burstMax = 8
    /// One ping per 10 s while streaming: the phone-Mac drift measured on this setup is under
    /// ~16 ppm, about 0.2 ms per 10 s.
    static let steadyInterval: TimeInterval = 10
    /// The best sample is taken from the last minute (camera chat: 6 samples at one per 10 s).
    static let window: TimeInterval = 60
    /// A reply this fast ends the connect burst and may set the shown number: its error is at most
    /// half of it, 5 ms. Field logs (2026-11-28): the first fast reply used to be 11-15 ms and the
    /// first number came out 2-8 ms above where it settled; a <=10 ms reply nearly always comes
    /// within the first 1-2 s of the burst.
    static let goodRTT: Double = 0.010
    /// If the burst ends with no reply that fast, the number is shown at once from the best one
    /// there is, as long as it is within `fallbackRTT`: error at most 10 ms, two of the figure's
    /// 5 ms steps. The figure is set once per timeline, so a later, faster reply does not move it
    /// (operator, 2026-11-28: waiting for a faster one meant ~3 more pings at one per 10 s, and a
    /// spinner). With nothing this fast at all, the receiver gives up and shows "-"
    /// (`BridgeChannelReceiver.latencyGiveUpAfter`).
    static let fallbackRTT: Double = 0.020

    private var nextID = 1
    private var outstanding: [Int: TimeInterval] = [:]   // id -> Mac time sent
    private var samples: [Sample] = []
    private var burstSent = 0
    private var burstDone = false
    private var nextPingAt: TimeInterval = 0
    private var epoch: Int?   // nil until a camera that numbers its clock has answered
    /// When a reply last carried `epoch`: the camera's word that its clock is still that one.
    private var epochConfirmedAt: TimeInterval = -.infinity

    /// The id of a ping to send now, or nil when none is due.
    mutating func pingDue(at now: TimeInterval) -> Int? {
        guard now >= nextPingAt else { return nil }
        let id = nextID
        nextID += 1
        outstanding[id] = now
        // A ping the camera never answered (session not running) is forgotten after the window.
        outstanding = outstanding.filter { now - $0.value <= Self.window }
        if !burstDone {
            burstSent += 1
            burstDone = burstSent >= Self.burstMax
        }
        nextPingAt = now + (burstDone ? Self.steadyInterval : Self.burstSpacing)
        return id
    }

    /// The camera's clock changed: everything measured so far is on the old one. Returns true
    /// when this really is a newer clock (an old or repeated number changes nothing).
    /// The FIRST number a camera gives is not a change - only one bigger than a known number is.
    @discardableResult
    mutating func clockChanged(to newEpoch: Int) -> Bool {
        guard let known = epoch else { epoch = newEpoch; return false }   // first sight: adopt it
        if newEpoch <= known { return false }
        epoch = newEpoch
        epochConfirmedAt = -.infinity
        samples.removeAll()
        outstanding.removeAll()   // replies still in flight are on the old clock
        burstSent = 0
        burstDone = false
        nextPingAt = 0            // the next frame asks again
        return true
    }

    /// Record a reply; returns its sample, or nil for an id we did not send (or already forgot),
    /// or a reply on a clock older than the one we know.
    mutating func pong(id: Int, cameraMicros: Int64, epoch replyEpoch: Int?, at now: TimeInterval) -> Sample? {
        if let replyEpoch, let epoch, replyEpoch < epoch { return nil }
        guard let sent = outstanding.removeValue(forKey: id) else { return nil }
        if let replyEpoch, epoch != replyEpoch { epoch = replyEpoch }   // first number we see
        if replyEpoch != nil { epochConfirmedAt = now }
        let sample = Sample(at: now,
                            rtt: now - sent,
                            offset: Double(cameraMicros) / 1_000_000 - (sent + now) / 2)
        samples.append(sample)
        samples.removeAll { now - $0.at > Self.window }
        if !burstDone && sample.rtt <= Self.goodRTT {
            burstDone = true
            nextPingAt = now + Self.steadyInterval
        }
        return sample
    }

    /// Ask again on the next frame, outside the 10 s rhythm. The receiver calls it on every new
    /// timeline: a capture restart is where the camera's clock changes, and the reply's `epoch`
    /// then tells us within one round trip - long before the new delay locks (~2 s), even before
    /// the camera's own `clockChanged` push arrives, and for a camera that predates that push.
    /// It is a short burst, not one ping: the new timeline shows its number only from a fast sample
    /// taken on it, and right after a restart the first replies can be slow.
    mutating func askSoon() {
        burstSent = 0
        burstDone = false
        nextPingAt = 0
    }

    /// The sample a timeline that started at `since` may take its number from. Never one from
    /// before a possible clock change:
    ///   - a camera that numbers its clock: once a reply after `since` carried the same number, the
    ///     clock did not change, and every sample of the window is good - a delay change (Bridge's
    ///     own restart) shows its number as soon as the delay locks, not after a new fast reply;
    ///   - a camera that does not: only samples taken after `since`.
    func best(forTimelineFrom since: TimeInterval, at now: TimeInterval) -> Sample? {
        let sameClock = epoch != nil && epochConfirmedAt >= since
        return samples.filter { (sameClock || $0.at >= since) && now - $0.at <= Self.window }
                      .min { $0.rtt < $1.rtt }
    }

    /// The current burst is over: a fast reply came, or all `burstMax` pings went out.
    var burstFinished: Bool { burstDone }

    /// The shortest round trip of the last `window`, or nil before the first reply.
    func best(at now: TimeInterval) -> Sample? {
        samples.filter { now - $0.at <= Self.window }.min { $0.rtt < $1.rtt }
    }

    /// How many replies the last `window` holds.
    func sampleCount(at now: TimeInterval) -> Int {
        samples.filter { now - $0.at <= Self.window }.count
    }
}
