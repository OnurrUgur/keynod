import SwiftUI

@main
struct KeynodPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(PhoneModel.shared)
        }
    }
}

/// Pairing until there is a Mac, then the list of requests from every paired one.
struct RootView: View {
    @EnvironmentObject private var model: PhoneModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.macs.isEmpty {
                PairView()
            } else {
                RequestsView()
            }
        }
        .animation(.default, value: model.macs.isEmpty)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.didBecomeActive()
            } else {
                model.didResignActive()
            }
        }
    }
}
