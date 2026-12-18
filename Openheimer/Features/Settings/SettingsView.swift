import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var vehicle: VehicleController
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForget = false
    @State private var acceptInactiveGear = Preferences.acceptInactiveGearWhenStationary
    @State private var haptics = Preferences.hapticsEnabled

    var body: some View {
        NavigationStack {
            List {
                if let profile = vehicle.profile {
                    Section("Vehicle") {
                        LabeledContent("Name", value: profile.nickname)
                        LabeledContent("VIN", value: VIN.masked(profile.vin))
                            .font(.body.monospaced())
                        Picker("Steering", selection: Binding(
                            get: { profile.steeringSide },
                            set: { vehicle.updateSteeringSide($0) })) {
                            ForEach(SteeringSide.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        LabeledContent("Paired", value: profile.pairedAt.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Key storage", value: profile.keyStorage.title)
                    }
                }

                Section {
                    NavigationLink {
                        SiriGuideView()
                    } label: {
                        Label("Siri & Shortcuts", systemImage: "mic.fill")
                    }
                } footer: {
                    Text("Set up “Hey Siri, open the front left door” and the other three doors.")
                }

                Section {
                    Toggle("Accept inactive gear when stationary", isOn: $acceptInactiveGear)
                        .onChange(of: acceptInactiveGear) { _, value in
                            Preferences.acceptInactiveGearWhenStationary = value
                        }
                } header: {
                    Text("Park safety")
                } footer: {
                    Text("Off (default): a door is unlatched only when the car explicitly reports P. Some cars report the gear as “Invalid” while parked and idle; turn this on only if you've confirmed that on your car, and the car also reports zero speed.")
                }

                Section("Feedback") {
                    Toggle("Haptics", isOn: $haptics)
                        .onChange(of: haptics) { _, value in Preferences.hapticsEnabled = value }
                }

                Section("About") {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Diagnostics", systemImage: "waveform.path.ecg")
                    }
                    NavigationLink {
                        SecurityInfoView()
                    } label: {
                        Label("Security & privacy", systemImage: "lock.shield")
                    }
                    LabeledContent("Version", value: Bundle.main.appVersion)
                }

                if vehicle.isPaired {
                    Section {
                        Button(role: .destructive) {
                            confirmForget = true
                        } label: {
                            Label("Forget vehicle & delete key", systemImage: "trash")
                        }
                    } footer: {
                        Text("Deletes the key from this iPhone. Also remove the phone key in the car under Controls › Locks, so the car no longer trusts it.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Forget this vehicle?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget vehicle & delete key", role: .destructive) {
                    Task {
                        await vehicle.forgetVehicle()
                        dismiss()
                    }
                }
            } message: {
                Text("The key is permanently deleted from this iPhone's Secure Enclave. You will need your key card to pair again.")
            }
        }
        .tint(Palette.accentText)
    }
}

struct SiriGuideView: View {
    var body: some View {
        List {
            Section {
                Text("Openheimer's four door actions are available to Siri and the Shortcuts app. Apple requires the app's name in built-in Siri phrases, for example:")
                ForEach(Door.allCases) { door in
                    Text("“Hey Siri, open the \(door.spokenName) with Openheimer”")
                        .font(.callout.italic())
                }
            } header: {
                Text("Works right away")
            }

            Section {
                step(1, "Open the Shortcuts app and tap +.")
                step(2, "Add the action “Open Front Left Door” (search for Openheimer).")
                step(3, "Rename the shortcut to exactly “Open the front left door”.")
                step(4, "Repeat for the other three doors.")
                Text("Now “Hey Siri, open the front left door” runs it. Siri always asks you to confirm, and your iPhone must be unlocked.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Without saying “Openheimer”")
            }

            Section {
                Text("Siri runs the action in the background: it connects to the car, checks the car is in Park, sends the command, then tells you whether the car confirmed the door is open. If anything fails, Siri says so; nothing is retried automatically.")
            } header: {
                Text("What happens")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Siri & Shortcuts")
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.footnote.bold())
                .foregroundStyle(Palette.obsidian)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Palette.accent))
            Text(text)
        }
    }
}

struct DiagnosticsView: View {
    @State private var entries: [DiagnosticsLog.Entry] = []

    var body: some View {
        List {
            Section {
                if entries.isEmpty {
                    Text("No events yet.").foregroundStyle(.secondary)
                }
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(entry.level == .info ? Color.secondary : Palette.caution)
                        Text(entry.message).font(.callout)
                    }
                }
            } footer: {
                Text("Kept in memory only and cleared when the app quits. Never contains keys, the full VIN or message contents.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Diagnostics")
        .toolbar {
            Button("Clear") {
                DiagnosticsLog.shared.clear()
                entries = []
            }
        }
        .onAppear { entries = DiagnosticsLog.shared.snapshot() }
        .refreshable { await MainActor.run { entries = DiagnosticsLog.shared.snapshot() } }
    }
}

struct SecurityInfoView: View {
    var body: some View {
        List {
            Section("Your key") {
                Text("A P-256 private key is generated inside this iPhone's Secure Enclave. It cannot be exported, backed up or copied, even by Openheimer.")
                Text("It can only be used while your iPhone is unlocked.")
            }
            Section("Talking to the car") {
                Text("Commands use Tesla's official vehicle-command protocol over Bluetooth: an ECDH session key, AES-GCM encryption, monotonic counters and 5-second expiry against replay.")
                Text("Openheimer has no network code. It never contacts Tesla, Apple or any other server.")
            }
            Section("Safety") {
                Text("Doors are only unlatched after you press and hold (or confirm with Siri), and only when the car reports it is in Park.")
                Text("Nothing is ever sent automatically: not on launch, reconnect or in the background.")
                Text("If a command's result is uncertain, Openheimer tells you and never retries on its own.")
            }
            Section("Privacy") {
                Text("No analytics, tracking, accounts or data collection. The VIN and key reference are stored only in this iPhone's Keychain.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Security & privacy")
    }
}

extension Bundle {
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
