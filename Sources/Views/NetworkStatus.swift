// NetworkStatus.swift - how THIS Mac is on the network, as the network row at the foot of the
// Channels rail: Ethernet or Wi-Fi (quiet; Wi-Fi with the reason for a cable behind an ⓘ), Offline
// (red), or Local Network access blocked (red, with the button that opens the setting) - and, on the
// same row, how the cameras' video is arriving (Normal / Checking / Weak signal / No cameras).
//
// It lived in the title bar first, which a full-screen window hides - the one moment an operator
// is most likely to be on air - so it moved into the window itself (operator, 2026-10-25).
//
// Only the Mac's own link, never the cameras' (operator, 2026-10-16). On Wi-Fi every camera frame
// crosses the air twice (phone to router, router to Mac), which is where the bursts and stutters
// in the field logs come from; on a cable it crosses once.
//
// The link comes from Apple's NWPathMonitor, which names the interface macOS actually routes
// through: with both a cable and Wi-Fi up, macOS prefers the cable, and so does this row. It is
// decided by interface TYPE, never by name - en0 is Wi-Fi on a MacBook and Ethernet on a Mac mini.

import SwiftUI
import AppKit
import Network

/// The Mac's current link, published on main and only when it changes.
final class NetworkStatus: ObservableObject {
    enum Link: Equatable {
        case ethernet, wifi, none
        /// Up, but over something that is neither (Thunderbolt bridge, USB tether): nothing to say.
        case other
    }

    @Published private(set) var link: Link = .other

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let link = Self.link(of: path)
            DispatchQueue.main.async {
                guard let self, self.link != link else { return }
                self.link = link
                print("[Network] this Mac is on \(link)")
            }
        }
        monitor.start(queue: DispatchQueue(label: "studio.airlive.bridge.network-status", qos: .utility))
    }

    deinit { monitor.cancel() }

    private static func link(of path: NWPath) -> Link {
        guard path.status == .satisfied else { return .none }
        if path.usesInterfaceType(.wiredEthernet) { return .ethernet }
        if path.usesInterfaceType(.wifi) { return .wifi }
        return .other
    }
}

/// What the row (and the collapsed rail's icon) says about the Mac's link right now. Blocked
/// outranks the link: on a cable or Wi-Fi alike, no phone can find the Bridge. Wi-Fi is not a
/// fault in itself, so it is drawn quiet; the row's status turns yellow when the signal really is
/// weak (operator, 2026-11-29).
private struct NetworkLook {
    let icon: String
    let text: String
    let color: Color

    static let wifiReason = "Wi-Fi: two radio hops, phone to router to Mac.\n\nEthernet: just one. Recommended."

    static func of(link: NetworkStatus.Link, blocked: Bool) -> NetworkLook? {
        if blocked { return NetworkLook(icon: "nosign", text: "Access off", color: Theme.accentRed) }
        switch link {
        case .ethernet: return NetworkLook(icon: "cable.connector", text: "Ethernet", color: Theme.textSecondary)
        case .wifi:     return NetworkLook(icon: "wifi", text: "Wi-Fi", color: Theme.textSecondary)
        case .none:     return NetworkLook(icon: "wifi.slash", text: "Offline", color: Theme.accentRed)
        case .other:    return nil
        }
    }
}

/// The network row at the foot of the Channels rail: how this Mac is on the network on the left,
/// how the cameras' video is arriving on the right. Two facts, one line - the separate
/// "Mac connection" label was dropped when the footer shrank to two rows (operator, 2026-11-29).
/// A link that is neither cable nor Wi-Fi shows no link, only the status.
struct NetworkFooter: View {
    @ObservedObject var status: NetworkStatus
    @ObservedObject var model: BridgeModel
    @ObservedObject private var localNetwork = LocalNetworkAccess.shared

    var body: some View {
        HStack(spacing: Spacing.sm) {
            if let look = NetworkLook.of(link: status.link, blocked: localNetwork.blocked) {
                HStack(spacing: 5) {
                    Image(systemName: look.icon)
                        .font(.system(size: 11, weight: .medium))
                    Text(look.text)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(look.color)
                if localNetwork.blocked {
                    Button { NSWorkspace.shared.open(LocalNetworkAccess.settingsURL) } label: {
                        Text("Allow")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, Spacing.sm)
                            .frame(height: 24)
                    }
                    .bridgeButton()
                } else if status.link == .wifi {
                    InfoDot(text: NetworkLook.wifiReason)
                }
            }
            Spacer(minLength: Spacing.sm)
            let signal = model.signalSummary
            if signal == .weak {
                WeakSignalButton(model: model)
            } else {
                Text(signal.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(signal.color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Spacing.md)
        .frame(height: 44)
        .background(Theme.bgPanel)
        .overlay(Rectangle().frame(height: 1).foregroundColor(Theme.stroke), alignment: .top)
    }
}

/// "Weak signal" in the network row is a button: it brings back the advice card above it - closed
/// by mistake, or wanted before its 20 s wait (operator, 2026-11-30). Hover lights it a little and
/// puts the app's usual hover pill behind it, so it reads as clickable without a new control.
private struct WeakSignalButton: View {
    @ObservedObject var model: BridgeModel
    @State private var hovering = false

    var body: some View {
        Button { model.toggleBufferAdvice() } label: {
            Text(SignalSummary.weak.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(SignalSummary.weak.color)
                .brightness(hovering ? 0.15 : 0)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
                                .fill(hovering ? Theme.bgHover.opacity(0.5) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, -6)   // the pill's inset hangs past the row padding: the word stays put
        .onHover { hovering = $0 }
        .help(model.bufferAdviceVisible ? "Hide the advice" : "What to do")
    }
}

/// How the cameras' video is arriving, as one word for the network row. Judged over the connected
/// cameras that send video; which camera is weak, the channel cards say.
enum SignalSummary {
    /// `notJudged`: only Screen Mirroring / capture sources / cameras older than 1.1.5 are
    /// connected - their signal is not measured, so the row says nothing rather than a "Normal" it cannot back.
    case noCameras, notJudged, checking, normal, weak

    var text: String {
        switch self {
        case .noCameras: return "No cameras"
        case .notJudged: return ""
        case .checking:  return "Checking"
        case .normal:    return "Normal"
        case .weak:      return "Weak signal"
        }
    }

    var color: Color {
        switch self {
        case .weak:   return Theme.accentYellow
        case .normal: return Theme.textSecondary
        case .noCameras, .notJudged, .checking: return Theme.textFaint
        }
    }
}

extension BridgeModel {
    /// Derived from the channels; `refreshBufferAdvice` stores it in `signalSummary` (published)
    /// on every weak-signal or check flip, connect, video on/off, channel removal, profile load
    /// and buffer change.
    var currentSignalSummary: SignalSummary {
        let sending = sendingCameras
        if sending.isEmpty { return channels.contains(where: \.isConnected) ? .notJudged : .noCameras }
        if sending.contains(where: { $0.signalWeak && !$0.signalChecking }) { return .weak }
        if sending.contains(where: \.signalChecking) { return .checking }
        return .normal
    }
}

/// The same state as one icon, for the collapsed Channels strip. Blocked is a button there too,
/// since allowing access is the one thing here the operator must do.
struct NetworkIcon: View {
    @ObservedObject var status: NetworkStatus
    @ObservedObject private var localNetwork = LocalNetworkAccess.shared

    var body: some View {
        if let look = NetworkLook.of(link: status.link, blocked: localNetwork.blocked) {
            Button {
                if localNetwork.blocked { NSWorkspace.shared.open(LocalNetworkAccess.settingsURL) }
            } label: {
                Image(systemName: look.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(look.color)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help(look))
            // The cell lives INSIDE the `if`: an other-link Mac (Thunderbolt bridge, tether) has
            // nothing to show, and an empty cell left a stray hairline on the strip.
            .railFooterCell()
        }
    }

    private func help(_ look: NetworkLook) -> String {
        if localNetwork.blocked { return "Local Network access is off - click to allow" }
        if status.link == .wifi { return NetworkLook.wifiReason }
        return "Mac connection: " + look.text
    }
}
