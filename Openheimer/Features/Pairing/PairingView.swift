import SwiftUI

/// First-run experience and pairing wizard.
struct PairingView: View {
    @StateObject private var model = PairingModel()
    @FocusState private var vinFocused: Bool

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    switch model.step {
                    case .details: detailsForm
                    case .preparingKey: progress("Creating a key in the Secure Enclave", detail: "Your private key is generated inside this iPhone's security chip and can never leave it.")
                    case .searching: progress("Looking for your Tesla", detail: "Stand next to the car with Bluetooth on.")
                    case .requesting: progress("Asking the car to add this iPhone", detail: "Sending a key request over Bluetooth.")
                    case .waitingForTap(let seconds): tapInstructions(seconds)
                    case .success: success
                    case .failed(let message): failure(message)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.step)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            OrbitalMark(size: 64, spinning: isWorking)
            Text("Openheimer")
                .font(Typeface.display)
                .foregroundStyle(Palette.textPrimary)
            Text("Now I am become Door, opener of worlds.")
                .font(Typeface.callout.italic())
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.top, 12)
    }

    private var isWorking: Bool {
        switch model.step {
        case .preparingKey, .searching, .requesting, .waitingForTap: return true
        default: return false
        }
    }

    // MARK: Details

    private var detailsForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Vehicle VIN").eyebrowStyle()
                TextField("17 characters", text: $model.vinInput)
                    .font(.system(size: 20, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($vinFocused)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall, style: .continuous).fill(Palette.surfaceRaised))
                Text(model.vinHint ?? "Find it on the touchscreen under Controls › Software, or at the base of the windshield.")
                    .font(Typeface.caption)
                    .foregroundStyle(model.vinHint == nil ? Palette.textTertiary : Palette.caution)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Steering wheel").eyebrowStyle()
                ForEach(SteeringSide.allCases, id: \.self) { side in
                    Button {
                        Haptics.select()
                        model.steeringSide = side
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: model.steeringSide == side ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(model.steeringSide == side ? Palette.accent : Palette.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(side.title).font(Typeface.headline).foregroundStyle(Palette.textPrimary)
                                Text(side.detail).font(Typeface.caption).foregroundStyle(Palette.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall, style: .continuous)
                            .fill(model.steeringSide == side ? Palette.accentSoft : Palette.surfaceRaised))
                    }
                    .buttonStyle(.plain)
                }
                Text("Tesla names doors by driver and passenger side, so this makes sure “front left” always means the door on your left.")
                    .font(Typeface.caption)
                    .foregroundStyle(Palette.textTertiary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Name").eyebrowStyle()
                TextField("Model Y", text: $model.nickname)
                    .font(Typeface.headline)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall, style: .continuous).fill(Palette.surfaceRaised))
            }

            Toggle(isOn: Binding(get: { model.role == .owner }, set: { model.role = $0 ? .owner : .driver })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Owner key").font(Typeface.headline).foregroundStyle(Palette.textPrimary)
                    Text("Off: Driver key (least privilege, recommended). Turn on only if the car refuses door commands for a Driver key.")
                        .font(Typeface.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            .tint(Palette.accent)

            Button {
                vinFocused = false
                Haptics.commit()
                model.start()
            } label: {
                Label("Pair with my Tesla", systemImage: "key.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.normalizedVIN == nil)
            .opacity(model.normalizedVIN == nil ? 0.5 : 1)

            Text("Openheimer talks to your car directly over Bluetooth. No Tesla account, password, server or internet connection is involved.")
                .font(Typeface.caption)
                .foregroundStyle(Palette.textTertiary)
        }
        .card()
    }

    // MARK: Progress / results

    private func progress(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProgressView().tint(Palette.accent)
                Text(title).font(Typeface.headline).foregroundStyle(Palette.textPrimary)
            }
            Text(detail).font(Typeface.callout).foregroundStyle(Palette.textSecondary)
            Button("Cancel") { model.cancel() }
                .buttonStyle(PrimaryButtonStyle(prominent: false))
        }
        .card()
    }

    private func tapInstructions(_ seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Approve in the car").font(Typeface.title).foregroundStyle(Palette.textPrimary)
            instruction(1, "Sit inside the car.", "car.side")
            instruction(2, "Tap your Tesla key card on the card reader behind the cupholders on the centre console.", "creditcard")
            instruction(3, "Confirm the new phone key on the touchscreen.", "checkmark.rectangle")
            HStack {
                ProgressView().tint(Palette.accent)
                Text("Waiting for approval… \(max(0, seconds)) s")
                    .font(Typeface.callout.monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
            }
            Button("Cancel") { model.cancel() }
                .buttonStyle(PrimaryButtonStyle(prominent: false))
        }
        .card()
    }

    private func instruction(_ n: Int, _ text: String, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(Typeface.headline)
                .foregroundStyle(Palette.obsidian)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Palette.accent))
            Text(text).font(Typeface.body).foregroundStyle(Palette.textPrimary)
            Spacer(minLength: 0)
            Image(systemName: symbol).foregroundStyle(Palette.textTertiary)
        }
    }

    private var success: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(Palette.accent)
            Text("Paired").font(Typeface.title).foregroundStyle(Palette.textPrimary)
            Text("Your iPhone is now a key for this car.")
                .font(Typeface.callout).foregroundStyle(Palette.textSecondary)
        }
        .card()
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Pairing didn't finish", systemImage: "exclamationmark.triangle.fill")
                .font(Typeface.headline)
                .foregroundStyle(Palette.danger)
            Text(message).font(Typeface.callout).foregroundStyle(Palette.textSecondary)
            Button("Try again") { model.cancel() }
                .buttonStyle(PrimaryButtonStyle())
        }
        .card()
    }
}
