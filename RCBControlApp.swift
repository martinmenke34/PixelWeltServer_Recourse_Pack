import SwiftUI

@main
struct RCBControlApp: App {
    @StateObject private var bluetooth = ScooterBluetooth()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(bluetooth)
                .preferredColorScheme(.dark)
        }
    }
}
