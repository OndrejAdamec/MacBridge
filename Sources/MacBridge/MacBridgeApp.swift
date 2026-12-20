import MacBridgeCore
import SwiftUI

@main
struct MacBridgeApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var updates = UpdateController()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(model)
                .environmentObject(updates)
        } label: {
            // Tečka v rohu ikony = je dostupná nová verze.
            Image(nsImage: MenuBarIcon.image(symbol: menuIcon, badge: updates.hasUpdateIndicator))
        }
        .menuBarExtraStyle(.window)

        Window("MacBridge – nastavení", id: "settings") {
            SettingsView()
                .environmentObject(model)
                .environmentObject(updates)
                .frame(minWidth: 640, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
    }

    private var menuIcon: String {
        if model.isRemoteActive { return "arrow.left.arrow.right.square.fill" }
        if model.sharingEnabled || model.acceptingInput { return "arrow.left.arrow.right.square" }
        return "keyboard"
    }
}
