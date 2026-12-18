import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var vehicle: VehicleController
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 8)
                statusRow
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 14)
                VehicleStage(
                    visuals: vehicle.doorVisuals,
                    selected: vehicle.selectedDoor,
                    onSelect: { select($0) })
                    .padding(.vertical, 12)
                    .frame(maxHeight: .infinity)
                controlPanel
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, 12)
            }
            if let outcome = vehicle.lastOutcome {
                VStack {
                    OutcomeBanner(outcome: outcome) { vehicle.dismissOutcome() }
                        .padding(.horizontal, Metrics.gutter)
                        .padding(.top, 6)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: vehicle.lastOutcome)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: vehicle.selectedDoor)
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(vehicle)
        }
        .task { await vehicle.refreshStatus() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: Task { await vehicle.refreshStatus() }
            case .background: Task { await vehicle.disconnectIfIdle() }
            default: break
            }
        }
    }

    private func select(_ door: Door) {
        guard vehicle.activeDoor == nil else { return }
        Haptics.select()
        vehicle.selectedDoor = vehicle.selectedDoor == door ? nil : door
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            OrbitalMark(size: 30, spinning: vehicle.connection == .connecting || vehicle.activeDoor != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text("OPENHEIMER")
                    .font(Typeface.wordmark(15))
                    .tracking(3.2)
                    .foregroundStyle(Palette.textPrimary)
                Text(vehicle.profile?.nickname ?? "Model Y")
                    .font(Typeface.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button {
                Haptics.select()
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Palette.surface.opacity(0.8)))
                    .overlay(Circle().strokeBorder(Palette.hairline))
            }
            .accessibilityLabel("Settings")
        }
    }

    // MARK: Status

    private var statusRow: some View {
        HStack(spacing: 8) {
            bluetoothPill
            vehiclePill
            Spacer(minLength: 0)
            Button {
                Haptics.tick()
                Task { await vehicle.refreshStatus() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Palette.surface.opacity(0.8)))
                    .overlay(Circle().strokeBorder(Palette.hairline))
            }
            .disabled(vehicle.activeDoor != nil || vehicle.connection == .connecting)
            .accessibilityLabel("Refresh vehicle status")
        }
    }

    private var bluetoothPill: some View {
        switch vehicle.bluetooth {
        case .poweredOff:
            return StatusPill(text: "Bluetooth off", systemImage: "antenna.radiowaves.left.and.right.slash", tint: Palette.danger)
        case .unauthorized:
            return StatusPill(text: "Bluetooth not allowed", systemImage: "hand.raised.fill", tint: Palette.danger)
        case .unsupported:
            return StatusPill(text: "No Bluetooth LE", systemImage: "xmark", tint: Palette.danger)
        default:
            switch vehicle.connection {
            case .connected:
                return StatusPill(text: "Connected", systemImage: "dot.radiowaves.left.and.right", tint: Palette.success)
            case .connecting:
                return StatusPill(text: "Searching…", systemImage: "dot.radiowaves.left.and.right", tint: Palette.accent, pulsing: true)
            case .unreachable:
                return StatusPill(text: "Out of range", systemImage: "car.side", tint: Palette.caution)
            case .idle:
                return StatusPill(text: "Standby", systemImage: "moon.zzz", tint: Palette.textTertiary)
            }
        }
    }

    private var vehiclePill: some View {
        guard let status = vehicle.status, vehicle.connection == .connected else {
            return StatusPill(text: "Status unknown", systemImage: "questionmark", tint: Palette.textTertiary)
        }
        let locked = status.lockState == .locked || status.lockState == .internalLocked
        let asleep = status.sleepStatus == .asleep
        return StatusPill(text: (locked ? "Locked" : "Unlocked") + (asleep ? " · Asleep" : ""),
                          systemImage: locked ? "lock.fill" : "lock.open.fill",
                          tint: locked ? Palette.textSecondary : Palette.accent)
    }

    // MARK: Control panel

    @ViewBuilder
    private var controlPanel: some View {
        if let active = vehicle.activeDoor {
            ProgressPanel(door: active, stage: vehicle.stage)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        } else if let door = vehicle.selectedDoor {
            ConfirmPanel(door: door, visual: vehicle.visual(for: door)) {
                vehicle.selectedDoor = nil
            } onConfirm: {
                Task {
                    let outcome = await vehicle.open(door)
                    Haptics.outcome(outcome.tone)
                    vehicle.selectedDoor = nil
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            VStack(spacing: 6) {
                Text("Choose a door")
                    .font(Typeface.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text("Tap a door on the car, then press and hold to unlatch it.")
                    .font(Typeface.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .card()
            .transition(.opacity)
        }
    }
}

/// Car plus a labelled chip beside each door, aligned to the door it controls.
struct VehicleStage: View {
    let visuals: [Door: DoorVisual]
    let selected: Door?
    let onSelect: (Door) -> Void

    private let chipWidth: CGFloat = 76
    private let gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let size = VehicleIllustration.designSize
            let maxCarWidth = geo.size.width - 2 * (chipWidth + gap + 8)
            let s = max(0.1, min(geo.size.height / size.height, maxCarWidth / size.width))
            let carW = size.width * s, carH = size.height * s
            let originX = (geo.size.width - carW) / 2
            let originY = (geo.size.height - carH) / 2

            ZStack {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.compact.up")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Front").eyebrowStyle()
                }
                .foregroundStyle(Palette.textTertiary)
                .position(x: geo.size.width / 2, y: max(10, originY - 4))

                VehicleIllustration(doors: visuals, selected: selected, onSelect: onSelect)
                    .frame(width: carW, height: carH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)

                ForEach(Door.allCases) { door in
                    let midY: CGFloat = door.isFront ? 198.5 : 295
                    DoorChip(door: door, visual: visuals[door] ?? .unknown, selected: selected == door) {
                        onSelect(door)
                    }
                    .frame(width: chipWidth)
                    .position(x: door.isLeft ? originX - gap - chipWidth / 2 : originX + carW + gap + chipWidth / 2,
                              y: originY + midY * s)
                }
            }
        }
    }
}

struct DoorChip: View {
    let door: Door
    let visual: DoorVisual
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(door.isFront ? "Front" : "Rear")
                    .font(Typeface.eyebrow).tracking(1.4).textCase(.uppercase)
                Text(door.isLeft ? "Left" : "Right")
                    .font(Typeface.callout)
            }
            .foregroundStyle(selected ? Palette.obsidian : Palette.textPrimary)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Metrics.radiusSmall + 4, style: .continuous)
                    .fill(selected ? Palette.accent : Palette.surface.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radiusSmall + 4, style: .continuous)
                    .strokeBorder(selected ? Palette.accent : Palette.hairline, lineWidth: 1)
            )
            .shadow(color: selected ? Palette.accent.opacity(0.35) : .clear, radius: 12, y: 4)
            .scaleEffect(selected ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Select \(door.title.lowercased()) door")
        .accessibilityValue(visual == .open ? "Open" : visual == .closed ? "Closed" : "Unknown")
    }

    private var dotColor: Color {
        if selected { return Palette.obsidian.opacity(0.7) }
        switch visual {
        case .open: return Palette.accent
        case .closed: return Palette.success.opacity(0.8)
        case .busy: return Palette.accent
        case .unknown: return Palette.textTertiary.opacity(0.6)
        }
    }
}

struct ConfirmPanel: View {
    let door: Door
    let visual: DoorVisual
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Selected").eyebrowStyle()
                    Text("\(door.title) Door")
                        .font(Typeface.title)
                        .foregroundStyle(Palette.textPrimary)
                }
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Palette.surfaceRaised))
                }
                .accessibilityLabel("Cancel")
            }
            Text(visual == .open
                 ? "This door already appears open."
                 : "Unlatches only this door, and only when the car reports it is in Park.")
                .font(Typeface.callout)
                .foregroundStyle(Palette.textSecondary)
            HoldToConfirmButton(title: "Hold to open", holdingTitle: "Keep holding…", action: onConfirm)
        }
        .card(padding: 18)
    }
}

struct ProgressPanel: View {
    let door: Door
    let stage: DoorCommandStage?

    private let order: [DoorCommandStage] = [.connecting, .securing, .checkingPark, .sending, .confirming]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                OrbitalMark(size: 34, spinning: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(door.title) Door").eyebrowStyle()
                    Text((stage ?? .connecting).label + "…")
                        .font(Typeface.title)
                        .foregroundStyle(Palette.textPrimary)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: stage)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                ForEach(Array(order.enumerated()), id: \.offset) { index, item in
                    Capsule()
                        .fill(index <= currentIndex ? Palette.accent : Palette.surfaceRaised)
                        .frame(height: 4)
                        .animation(.easeOut(duration: 0.25), value: currentIndex)
                        .accessibilityHidden(true)
                }
            }
        }
        .card(padding: 18)
        .accessibilityElement(children: .combine)
    }

    private var currentIndex: Int {
        guard let stage else { return 0 }
        if stage == .wakingCar { return 2 }
        return order.firstIndex(of: stage) ?? 0
    }
}

struct OutcomeBanner: View {
    let outcome: DoorOutcome
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: outcome.tone.symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(outcome.tone.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(outcome.title)
                    .font(Typeface.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text(outcome.detail)
                    .font(Typeface.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("Dismiss")
        }
        .card(padding: 14)
        .shadow(color: Palette.obsidian.opacity(0.18), radius: 18, y: 8)
        .task(id: outcome) {
            // Successes fade on their own; problems stay until dismissed.
            guard outcome.tone == .success else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { onDismiss() }
        }
        .accessibilityElement(children: .combine)
    }
}
