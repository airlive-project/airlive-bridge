// ChannelsRail.swift — LEFT zone: the channel list.
//
// Channels are CREATED, not auto-discovered (DESIGN.md): "+ Create channel"
// opens a receiver slot the iPhone connects to.  Each row is a card matching the
// Outputs rail: a faint ORDINAL number (top-left) = the channel's position, the
// live status + connection dot (top-right), and the renameable name field below.
//
// ORDER MATTERS: the row order is the channel order — it drives the multiview tile
// layout AND the number-key shortcuts.  The ▲/▼ chip next to the ordinal moves the
// row; the ordinals renumber top-to-bottom, so swapping 2↔3 makes the old 3 the new 2.

import SwiftUI
import AVFoundation   // capture-device enumeration for the "+ → HDMI / USB Capture" menu

struct ChannelsRail: View {
    @ObservedObject var model: BridgeModel
    /// This Mac's network link, for the Network row at the foot of the rail.
    @ObservedObject var network: NetworkStatus
    /// Focus mode: collapse to a minimal strip (just the ordinal badges) so the
    /// centre gets maximum room for the multiview.
    var collapsed: Bool = false
    /// Toggle this rail's collapsed state — the chevron lives on the rail (header when open,
    /// strip top when collapsed); state itself lives in ContentView (drives the width).
    var onToggleCollapse: () -> Void = {}

    /// Collapsed-strip width — just wide enough for the ordinal badge + margins.
    private let collapsedWidth: CGFloat = 64

    var body: some View {
        Group {
            if collapsed { collapsedStrip } else { fullRail }
        }
        .frame(width: collapsed ? collapsedWidth : 280)   // 280 matches the Outputs rail (window-centered)
        .background(Theme.bgRail)
        // Faint hairline separating this rail from the center zone (consistent
        // with the OutputsRail edge + the mode-bar / footer dividers).
        .overlay(Rectangle().frame(width: 1).foregroundColor(Theme.stroke),
                 alignment: .trailing)
        // Click anywhere that isn't a row or control → leave any in-progress inline edit.
        .contentShape(Rectangle())
        .onTapGesture { resignInlineEditing() }
    }

    private var fullRail: some View {
        VStack(spacing: 0) {
            header
            list
                .frame(maxHeight: .infinity)
            if model.bufferAdviceVisible {
                BufferAdviceCard(model: model, network: network)  // most cameras weak: what to do
            }
            // Two rows (operator, 2026-11-29): the network and how the video is arriving, then the
            // latency it arrives with and the buffer that sets it.
            NetworkFooter(status: network, model: model)
            LatencyBufferFooter(model: model)   // ONE jitter buffer for every channel, behind a lock
        }
    }

    /// Focus mode strip: ONLY the ordinal badges, same tally colours as the full
    /// rail (red on air / green staged / neutral).  Tap one to select it.
    private var collapsedStrip: some View {
        VStack(spacing: 0) {
            collapseChevron("sidebar.left")    // expand this column back
                .frame(maxWidth: .infinity)
                .padding(.top, Spacing.md)
            ScrollView {
                VStack(spacing: Spacing.sm) {
                    ForEach(Array(model.channels.enumerated()), id: \.element.id) { pair in
                        let idx = pair.offset
                        let channel = pair.element
                        Button { model.select(channel.id) } label: {
                            OrdinalBadge(index: idx + 1,
                                         isProgram: channel.id == model.effectiveProgramID,
                                         isPreview: channel.id == model.previewID,
                                         stripTile: true)
                        }
                        .buttonStyle(.plain)
                        .help(channel.name)
                    }
                    AddStripButton(help: "Add channel", width: ControlMetrics.stripTileWidth,
                                   height: ControlMetrics.tileHeight, rows: addSourceRows)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.md)
            }
            // The footers as icons: a rail collapsed for the show must still say how the Mac is
            // on the network and what the buffer is (operator, 2026-10-25: people collapse the
            // rails on air and lost them). The password lives in Settings → Cameras only since
            // 2026-11-28 - hardly anyone sets one.
            NetworkIcon(status: network)   // draws its own cell, none at all when there is nothing to say
            CollapsedLatency(model: model)
                .railFooterCell()
        }
    }

    // MARK: - Header
    //
    // Sidebar toggle at the outer edge, then the title. Adding a channel is the "Add channel"
    // row at the end of the list. No total count — the per-card ordinal carries the numbering.

    private var header: some View {
        HStack(spacing: Spacing.sm) {
            // The sidebar toggle at the rail's OUTER edge, as in Finder and Xcode: the Mac's own
            // sign for "show / hide this panel", where a bare chevron read as back / forward.
            collapseChevron("sidebar.left")    // collapse this column
            Text("Channels")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.textPrimary)
            Spacer()
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.md)
        .padding(.bottom, Spacing.sm)
    }

    /// The sidebar toggle that collapses / expands this rail (no label — pure control).
    private func collapseChevron(_ system: String) -> some View {
        Button(action: onToggleCollapse) {
            Image(systemName: system)
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "+" (semi-transparent box, right edge — matches the Outputs "+") opens the
    /// add-source menu.  `addChannel` builds the model object, brings the receiver
    /// slot + Bonjour advert online, and applies the global auth so the phone connects.
    /// Add-source rows for our own `MenuButton` — icons + a separator + discovered HDMI/USB devices.
    /// A flat list (no nested submenu, which dismissed on hover); primary sources first, capture
    /// devices below.  Built lazily on open so `CaptureDevices.discover()` runs only on click.
    private func addSourceRows() -> [DropdownRow] {
        var rows: [DropdownRow] = [
            DropdownRow(id: "camera", label: "Airlive Camera", icon: "camera",
                        action: { model.addChannel() }),
            DropdownRow(id: "airplay", label: "Screen Mirroring", icon: "rectangle.on.rectangle",
                        action: { model.addChannel(kind: .airplay) }),
            DropdownRow(id: "sm+ctl", label: "Screen Mirroring + Remote Control", icon: "plus.rectangle.on.rectangle",
                        action: { model.addChannel(kind: .screenMirroringPlusControl) }),
        ]
        let devices = CaptureDevices.discover()
        if !devices.isEmpty {
            rows.append(.separator("devices"))
            for device in devices {
                rows.append(DropdownRow(id: device.uniqueID,
                                        label: "HDMI / USB: \(device.localizedName)",
                                        icon: "cable.connector",
                                        action: { model.addChannel(kind: .capture,
                                                                   captureDeviceID: device.uniqueID,
                                                                   name: device.localizedName) }))
            }
        }
        return rows
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if model.channels.isEmpty {
            emptyState
        } else {
            // ScrollView + VStack (not a List) for UNIFORM spacing — gap above the first
            // card == gap between cards == Spacing.sm, side margins == Spacing.lg, same
            // as the header.  Reorder via the ▲/▼ arrows (order drives multiview + shortcuts).
            ScrollView {
                VStack(spacing: Spacing.sm) {
                    ForEach(Array(model.channels.enumerated()), id: \.element.id) { pair in
                        let idx = pair.offset
                        let channel = pair.element
                        ChannelRow(
                            channel: channel,
                            index: idx + 1,                          // 1-based ordinal = list position
                            isProgram: channel.id == model.effectiveProgramID,
                            isPreview: channel.id == model.previewID,
                            isFirst: idx == 0,
                            isLast: idx == model.channels.count - 1,
                            onSelect: { model.select(channel.id); resignInlineEditing() },
                            onRename: { model.renameChannel(channel.id, to: $0) },   // via model → undoable
                            onRemove: {
                                TallyStore.shared.clear(channel.id)
                                model.removeChannel(channel.id)
                            },
                            // Animated, so the eye follows the card to its new place - an instant
                            // jump read as "the names changed" (operator, 2026-11-29).
                            onMoveUp:   { withAnimation(.railReorder) { model.moveChannel(from: IndexSet(integer: idx), to: idx - 1) } },
                            onMoveDown: { withAnimation(.railReorder) { model.moveChannel(from: IndexSet(integer: idx), to: idx + 2) } }
                        )
                    }
                    AddListRow(title: "Add channel", rows: addSourceRows)
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.bottom, Spacing.lg)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.sm) {
            Spacer()
            // "iphone" (not "iphone.gen3") — gen-numbered variants are SF Symbols 5 /
            // macOS 14; this app deploys to macOS 13, where the numbered symbol renders
            // blank.  Plain "iphone" exists since macOS 11.
            Image(systemName: "iphone")
                .font(.system(size: 28))
                .foregroundColor(Theme.textFaint)
            Text("No channels yet")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.textSecondary)
            Text("Create a channel, then connect\nan iPhone running Airlive Camera.")
                .font(.system(size: 11))
                .multilineTextAlignment(.center)
                .foregroundColor(Theme.textFaint)
            AddListRow(title: "Add channel", rows: addSourceRows)
                .padding(.top, Spacing.sm)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(Spacing.lg)
    }
}

// MARK: - One channel row (card: ordinal + status on top, name below)

/// A channel card mirroring the Outputs card.  Observes the channel so the status
/// and connection dot stay live as snapshots arrive.  The name is an always-editable
/// field (commit on Return / focus-loss); ▲/▼ (on hover) reorder by one.
private struct ChannelRow: View {
    @ObservedObject var channel: BridgeChannel
    let index: Int               // 1-based position = the displayed ordinal
    let isProgram: Bool          // on air → red tally number (+ delete-confirm wording)
    let isPreview: Bool          // staged → green tally number
    let isFirst: Bool
    let isLast: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void
    let onRemove: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    @State private var confirmingDelete = false
    @State private var showSettings = false

    var body: some View {
        Card(padding: Spacing.sm) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                topRow        // connection · source kind · gear · delete
                bottomRow     // ordinal · arrows · name
                // Settings expand INLINE here (in the rail) — never a floating popover over
                // the multiview.  Full card width, so the description sits cleanly below.
                if showSettings {
                    Divider().overlay(Theme.stroke)
                    ChannelSettingsView(channel: channel)
                }
            }
        }
        // Click the row (anywhere but the name field) stages the channel in Preview.
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .contextMenu {
            Button("Remove Channel", role: .destructive) { requestRemove() }
        }
        // Active channel (ON AIR / receiving) confirms before removal; idle goes straight.
        .confirmationDialog("Remove “\(channel.name)”?",
                            isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove channel", role: .destructive) { onRemove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isProgram ? "This channel is ON AIR - removing it cuts the program feed."
                           : "This channel is receiving video - removing it drops the connection.")
        }
    }

    // MARK: Top row

    // TOP: connection · source kind ··· gear · delete.  The reorder arrows are NOT
    // here — moving a row renumbers it, so they live next to the ordinal below.
    private var topRow: some View {
        HStack(spacing: Spacing.sm) {
            statusLine                       // connection icon — on the LEFT
            Text(channel.kind.sourceLabel)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            signalNote
            // The tuned extra delay stays VISIBLE with the settings collapsed — a faint
            // "+40 ms" next to the SOURCE (it delays the source, not the channel name),
            // so a delayed channel is never a surprise on air.
            if !showSettings && channel.extraDelayMs > 0 {
                Text("+\(channel.extraDelayMs) ms")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.textFaint.opacity(0.8))
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: Spacing.xs)
            gearButton                       // per-source delay (combined channels have video too)
            trashButton
        }
    }

    // BOTTOM: ordinal · ▲/▼ · editable name.
    private var bottomRow: some View {
        HStack(spacing: Spacing.sm) {
            ordinalBadge
            reorderArrows
            nameField
        }
    }

    /// Position number that doubles as a subtle TALLY hint: the DIGIT tints red on
    /// PROGRAM (on air) / green on PREVIEW (staged); the box stays a quiet dark chip so
    /// it stays auxiliary and doesn't grab attention.  Renumbers on reorder.
    private var ordinalBadge: some View {
        OrdinalBadge(index: index, isProgram: isProgram, isPreview: isPreview)
    }

    /// ▲/▼ reorder-by-one, boxed in a chip RIGHT NEXT TO the ordinal — moving a row
    /// renumbers it, so the arrows visibly belong to the number.  The inapplicable
    /// direction (first row's ▲, last row's ▼) stays in place but semi-transparent
    /// and inert, so the pair never shifts or disappears.
    private var reorderArrows: some View {
        HStack(spacing: Spacing.xxs) {
            arrowButton("chevron.up",   enabled: !isFirst, action: onMoveUp)
            arrowButton("chevron.down", enabled: !isLast,  action: onMoveDown)
        }
        .padding(.horizontal, Spacing.xs)
        .frame(height: ControlMetrics.pillHeight)   // same 28 pt chip as the ordinal
        .background(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(Theme.bgSelected.opacity(0.6))
        )
    }

    private func arrowButton(_ system: String, enabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 10, weight: .bold))
                // Inactive = the SAME arrow at ~1/3 opacity (not the faint-grey token):
                // it should read as "this arrow, ghosted", not as a different element.
                .foregroundColor(Theme.textSecondary.opacity(enabled ? 1 : 0.35))
                .frame(width: 16, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    /// Signal status — is this camera's stream actually arriving?  The director spots a
    /// dropped phone at a glance (green Connected → grey Disconnected).  Whether it's on
    /// air is read from the center preview, not from this list.
    /// Four states (operator, 2026-11-28): green good; yellow weak (frames keep missing their
    /// slot), grey while it is being checked again on a new timeline; red lost (silent 1.5 s);
    /// grey disconnected. The tile's "No signal" uses the same red icon over white words, so its
    /// red never reads as the red "on air" frame (operator, 2026-11-28).
    private var statusLine: some View {
        let connected = channel.anyConnected   // combined channel: control link counts too
        let (symbol, color, help): (String, Color, String) =
            !connected          ? ("wifi.slash", Theme.textFaint, "Disconnected")
            : channel.signalLost ? ("wifi.exclamationmark", Theme.accentRed, "Signal lost")
            : channel.signalWeak && channel.signalChecking ? ("wifi", Theme.textSecondary, "Checking the signal")
            : channel.signalWeak ? ("wifi", Theme.accentYellow, "Weak signal: the picture may stutter")
            : ("wifi", Theme.previewGreen, "Connected")
        return Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(color)
            // Same 28 pt column as the ordinal badge on the row below, so the two
            // left-edge elements line up instead of the icon floating off-grid.
            .frame(width: ControlMetrics.pillHeight, alignment: .center)
            .help(help)
    }

    /// The signal trouble in words, beside the source (operator, 2026-11-28: a yellow icon alone
    /// did not say what it meant, and tags on every tile made the multiview shout). Only when
    /// there is something to say; the tiles stay clean.
    @ViewBuilder private var signalNote: some View {
        if let (text, color) = signalNoteText {
            // A tag, not loose text (operator, 2026-11-28): it reads as a status at a glance.
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(color)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .fill(color.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .stroke(color.opacity(0.45), lineWidth: 1))
                .layoutPriority(1)   // the source name truncates first, never the warning
        }
    }

    private var signalNoteText: (String, Color)? {
        guard channel.anyConnected else { return nil }
        if channel.signalLost { return ("No signal", Theme.accentRed) }
        if channel.signalWeak && channel.signalChecking { return ("Checking", Theme.textSecondary) }
        if channel.signalWeak { return ("Weak signal", Theme.accentYellow) }
        return nil
    }

    // MARK: Name — the shared inline-editable element (single click to rename).
    private var nameField: some View {
        InlineEditable(placeholder: "Channel",
                       value: channel.name,
                       font: .system(size: 12, weight: .medium)) { onRename($0) }
    }

    /// Per-channel settings (the gear, where the connection icon used to sit) — opens a
    /// popover.  For now it holds the precise "Additional delay (ms)"; more lands here later.
    private var gearButton: some View {
        Button { showSettings.toggle() } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Channel settings")
    }

    private var trashButton: some View {
        Button { requestRemove() } label: {
            Image(systemName: "trash")
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Remove channel")
    }

    private func requestRemove() {
        if channel.anyConnected || isProgram { confirmingDelete = true }   // control-only link counts
        else { onRemove() }
    }
}

// MARK: - Ordinal badge (the channel number — shared by the full row + the collapsed strip)

/// The channel's position number, coloured by tally: bright digit on a SOLID DARK
/// tally fill — deep red on air, deep green staged, neutral chip otherwise.  Same
/// element in the full rail and the focus-mode strip, so they always match.
struct OrdinalBadge: View {
    let index: Int
    let isProgram: Bool
    let isPreview: Bool
    /// The collapsed strip shows it at the strip's tile size; the card keeps the 28 pt chip.
    var stripTile = false

    var body: some View {
        let digit: Color = isProgram ? Theme.accentRed
                         : (isPreview ? Theme.previewGreen : Theme.textSecondary)
        let fill: Color = isProgram ? Theme.tallyProgramBg
                        : (isPreview ? Theme.tallyPreviewBg
                        : Theme.bgSelected.opacity(0.6))                      // neutral chip
        return Text("\(index)")
            .font(.system(size: stripTile ? 14 : 12, weight: .bold).monospacedDigit())
            .foregroundColor(digit)
            .frame(minWidth: stripTile ? ControlMetrics.stripTileWidth : ControlMetrics.pillHeight,
                   alignment: .center)                                        // ≥ square, fits "00"
            .frame(height: stripTile ? ControlMetrics.tileHeight : ControlMetrics.pillHeight)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill)
            )
    }
}

// MARK: - Per-channel settings (inline, expands inside the card below the row)

/// Opened by the gear, INLINE in the rail.  A precise additional-delay field (type it) +
/// ±10 stepper + Reset — no vague tiers.  Holds this source on the Mac to line it up with
/// slower cameras (added on top of the preset).
private struct ChannelSettingsView: View {
    @ObservedObject var channel: BridgeChannel
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionLabel(text: "Additional delay (ms)")
            HStack(spacing: Spacing.sm) {
                TextField("0", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundColor(Theme.textPrimary)
                    .frame(maxWidth: .infinity)             // stretch to fill — no empty gutter
                    .frame(height: ControlMetrics.pillHeight)
                    .padding(.horizontal, Spacing.sm)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.bgApp))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .stroke(focused ? Theme.accentBlue : Theme.stroke, lineWidth: 1))
                    .onSubmit { commit() }
                    .onChange(of: focused) { if !$0 { commit() } }
                resetButton                                 // Reset, left of the arrows
                // Our own −/＋ (10 ms), not a native Stepper — AppKit chrome renders
                // differently across macOS versions and breaks the flat look.
                stepButton("minus", enabled: channel.extraDelayMs > 0) {
                    channel.extraDelayMs = max(0, channel.extraDelayMs - 10)
                    draft = String(channel.extraDelayMs)
                }
                // Capped at BridgeChannel.maxExtraDelayMs — this delay is paid in decoded frames
                // held in RAM, so an unbounded field would let a typo eat gigabytes.
                stepButton("plus", enabled: channel.extraDelayMs < BridgeChannel.maxExtraDelayMs) {
                    channel.extraDelayMs = min(BridgeChannel.maxExtraDelayMs, channel.extraDelayMs + 10)
                    draft = String(channel.extraDelayMs)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { draft = String(channel.extraDelayMs) }
    }

    /// Quiet ±10 ms step — bare icon, same language as the reorder chevrons.
    private func stepButton(_ system: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(enabled ? Theme.textSecondary : Theme.textFaint.opacity(0.35))
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    /// Reset the additional delay to 0 (chip, left of the arrows).  Greyed + disabled when
    /// already 0 so it reads as "nothing to clear".
    private var resetButton: some View {
        Button {
            channel.extraDelayMs = 0
            draft = "0"
            focused = false
        } label: {
            Text("Reset")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(channel.extraDelayMs == 0 ? Theme.textFaint.opacity(0.5) : Theme.textSecondary)
                .frame(height: ControlMetrics.pillHeight)
                .padding(.horizontal, Spacing.sm)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Theme.bgSelected.opacity(0.6)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(channel.extraDelayMs == 0)
        .help("Reset additional delay to 0")
    }

    /// Typed value → clamped to 0…max.  Echo the CLAMPED number back into the field so an
    /// over-limit entry visibly snaps to the ceiling instead of silently disagreeing with the model.
    private func commit() {
        let typed = Int(draft.trimmingCharacters(in: .whitespaces)) ?? channel.extraDelayMs
        let v = min(max(0, typed), BridgeChannel.maxExtraDelayMs)
        channel.extraDelayMs = v
        draft = String(v)
    }
}

// MARK: - Raise-the-buffer advice

/// Shown over the footer when most cameras' signal is weak (BufferAdvice.swift). Its arrow points
/// down at the network row's "Weak signal", and the buffer figure below is outlined in the same
/// yellow, so it reads as "this is the problem, that is what to change". Nothing shows while all
/// is well. Closed with the x at its right.
private struct BufferAdviceCard: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var network: NetworkStatus

    /// Where the arrow sits from the bubble's right edge: over the network row's status word, which
    /// ends at the row's 12 pt padding (half of "Weak signal", ~35 pt, plus that padding, minus the
    /// bubble's inset).
    private static let arrowFromRight: CGFloat = 35

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.bufferAdviceTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.accentYellow)
                Text(advice)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { model.dismissBufferAdvice() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(Spacing.sm)
        .background(CalloutShape(arrowFromRight: Self.arrowFromRight).fill(Self.fill))
        .overlay(CalloutShape(arrowFromRight: Self.arrowFromRight)
                    .stroke(Theme.accentYellow.opacity(0.6), style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
        .padding(.horizontal, Spacing.md)
        .padding(.bottom, Spacing.sm + CalloutShape.arrowHeight)
    }

    /// Opaque, so the rail does not show through the arrow: the yellow tint over the rail colour.
    private static let fill = Color(red: 0.15, green: 0.14, blue: 0.07)

    /// Both ways out at once, Ethernet or buffer, never one after the other: some rooms cannot run a
    /// cable (operator, 2026-11-29). Ethernet is named only while the Mac is on Wi-Fi - and named as
    /// Ethernet, not "cable": USB, HDMI and Thunderbolt are cables too, and none of them reach the router.
    private var advice: String {
        let onWiFi = network.link == .wifi
        let canRaise = model.nextLatencyBuffer != nil
        switch (onWiFi, canRaise) {
        case (true, true):   return "Connect this Mac by Ethernet, or raise the latency buffer."
        case (true, false):  return "Connect this Mac by Ethernet, or move the cameras closer to the router."
        case (false, true):  return "Raise the latency buffer."
        case (false, false): return "Move the cameras closer to the router."
        }
    }
}

/// A rounded box with a small arrow under it, `arrowFromRight` from its right edge - ONE outline,
/// the arrow cut into the bottom edge. Drawn as a box plus a separate triangle, the stroke ran the
/// box's bottom line straight across the arrow's base (operator, 2026-11-30: "box over the arrow").
private struct CalloutShape: Shape {
    let arrowFromRight: CGFloat
    static let arrowHeight: CGFloat = 6
    private let radius: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height / 2)
        let tip = rect.maxX - arrowFromRight
        let a = Self.arrowHeight
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r), radius: r)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY), radius: r)
        p.addLine(to: CGPoint(x: tip + a, y: rect.maxY))   // bottom edge, right to left,
        p.addLine(to: CGPoint(x: tip, y: rect.maxY + a))   // down to the arrow's tip
        p.addLine(to: CGPoint(x: tip - a, y: rect.maxY))   // and back up: no line across its base
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r), radius: r)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.minX + r, y: rect.minY), radius: r)
        p.closeSubpath()
        return p
    }
}

// MARK: - Latency buffer footer

/// The Bridge's playout latency buffer - every channel, not the selected one - behind a lock.
///
/// It was a full-width segmented bar in the camera control panel, where every rung sat one click
/// away at all times. Wrong shape for what this is: a transport setting picked once for a room and
/// then left alone. A bar invites the mid-show mis-click, and it spent a whole card on a decision
/// nobody revisits.
///
/// The list is the app's shared `Dropdown`, and that is the whole point of this file's second
/// rewrite. A hand-rolled overlay here renders inside the RAIL's layer, which the centre pane paints
/// over, so anything wider than the rail was simply cut in half - and it knew nothing about the
/// window edges, so it had no idea which way to open. `Dropdown` mounts its list at the window root
/// (`DropdownOverlay`), clamps to the window on both axes and flips above the trigger by itself, so
/// a footer control needs no special handling at all.
private struct LatencyBufferFooter: View {
    @ObservedObject var model: BridgeModel

    /// OPEN by default, and REMEMBERED: a lock that forgets on relaunch is not protection, it is a
    /// gesture. Fastened before a service, it is still fastened when the Mac is switched on for the
    /// next one.
    ///
    /// It never moves on its own either. A previous version cleared it whenever the selected channel
    /// changed, so it appeared to fasten and release itself while the operator merely clicked around
    /// the rail - a control that changes state unasked is one nobody trusts, whatever it guards.
    @AppStorage(SettingsDraft.latencyLockKey) private var locked = false

    var body: some View {
        HStack(spacing: Spacing.sm) {
            // The latency the video arrives with, and to its right the buffer that is part of it
            // (operator, 2026-11-29): the figure is what other sources' delay is matched to.
            Text("Latency")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()              // never wrap to two lines and double the row's height
                .help(Self.latencyHelp)
            latencyFigure
            Spacer(minLength: Spacing.sm)

            // ONLY the picker dims. The lock guards the VALUE, so only the value should look
            // guarded - greying the label and the ⓘ would say the whole row is out of reach, when
            // reading what the setting means is exactly what stays allowed.
            // Sized by its own content now, so "400 ms" cannot be clipped by a number I guessed.
            picker
                .help("Latency buffer. " + LatencyPreset.explainer)
                .opacity(locked ? 0.4 : 1)
                .disabled(locked)

            Button { locked.toggle() } label: {
                Image(systemName: locked ? "lock.fill" : "lock.open")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(locked ? "Unlock to change" : "Lock so it can't be changed by accident")
        }
        .padding(.horizontal, Spacing.md)
        .frame(height: 44)
        .background(Theme.bgPanel)
        .overlay(Rectangle().frame(height: 1).foregroundColor(Theme.stroke), alignment: .top)
    }

    private static let latencyHelp =
        "Camera to Bridge, including the buffer. Add it to other sources' delay to keep them in step."

    /// Camera to Bridge: the measured figure, a spinner while the first camera is measured, "-"
    /// when nothing can be measured (Screen Mirroring, an older camera, no camera).
    @ViewBuilder private var latencyFigure: some View {
        if let ms = model.cameraLatencyMs {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(ms)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(Theme.textPrimary)
                Text("ms")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.textFaint)
            }
            .help(Self.latencyHelp)
        } else if model.cameraLatencyMeasuring {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.6)      // the small spinner is 16 pt; the label is 12
                .frame(width: 12, height: 12)
                .opacity(0.5)
                .help("Measuring")
        } else {
            Text("-")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Theme.textFaint)
                .help(Self.latencyHelp)
        }
    }

    /// The row shows the NUMBER; the names and their consequences live in the list.
    private var picker: some View {
        MenuButton(rows: {
            LatencyPreset.allCases.map { preset in
                DropdownRow(id: preset.name,
                            label: preset.name,
                            isSelected: preset == model.latencyBuffer,
                            value: preset.ms,
                            unit: "ms",
                            action: { model.latencyBuffer = preset })
            }
        }) {
            HStack(spacing: 5) {
                Text(model.latencyBuffer.ms)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.textPrimary)
                Text("ms")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.textFaint)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
            }
            .padding(.horizontal, Spacing.sm)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
                            .fill(Theme.bgSelected))
            // Yellow while the advice above points at it; the lock beside it is left alone.
            .overlay(RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
                        .stroke(model.bufferAdviceVisible ? Theme.accentYellow.opacity(0.8)
                                                          : Theme.strokeDivider, lineWidth: 1))
            .contentShape(Rectangle())
        }
    }
}

/// The latency buffer in the collapsed strip: the figure alone. Changing it means opening the rail
/// - it is a setting picked once for a room, behind a lock in the full row.
private struct CollapsedLatency: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        VStack(spacing: 1) {
            Text(model.latencyBuffer.ms)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundColor(Theme.textSecondary)
            Text("ms")
                .font(.system(size: 9))
                .foregroundColor(Theme.textFaint)
        }
        .help("Latency buffer: \(model.latencyBuffer.ms) ms")
    }
}

extension Animation {
    /// The ▲/▼ swap in both rails (Channels and Outputs): short enough that a run of clicks never
    /// queues up behind it (operator, 2026-11-29).
    static let railReorder = Animation.easeInOut(duration: 0.2)
}
