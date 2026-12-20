import MacBridgeCore
import SwiftUI

@main
struct MacBridgeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(model)
        } label: {
            Image(systemName: menuIcon)
        }
        .menuBarExtraStyle(.window)

        Window("MacBridge – nastavení", id: "settings") {
            SettingsView()
                .environmentObject(model)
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
