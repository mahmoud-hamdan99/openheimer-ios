import SwiftUI

@main
struct OpenheimerApp: App {
    @StateObject private var vehicle = VehicleController.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(vehicle)
                .tint(Palette.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var vehicle: VehicleController

    var body: some View {
        Group {
            if isRunningUnitTests {
                Color.clear
            } else if vehicle.isPaired {
                HomeView()
                    .transition(.opacity)
            } else {
                PairingView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: vehicle.isPaired)
    }

    /// Unit tests are hosted in the app; keep the host inert (no Bluetooth prompt).
    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
