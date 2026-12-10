#if os(macOS)
import SwiftUI
import AppKit

/// Last-resort synchronous restoration for Quit events not coming from
/// our menu-bar button (e.g. macOS application termination).
private final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        _ = AutoVoiceOutputRouter().restore()
        _ = AutoVoiceInputRouter().restore()
    }
}

@main
struct SIMAIApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @StateObject private var model = AssistantModel()

    var body: some Scene {
        MenuBarExtra("SIM AI", systemImage: model.menuPhoneSymbol) {
            MenuBarCommands().environmentObject(model)
        }
        Window("SIM AI Assistant", id: "dashboard") {
            DashboardView().environmentObject(model)
        }
        .defaultSize(width: 410, height: 680)
    }
}

private struct MenuBarCommands: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: AssistantModel

    var body: some View {
        Text(model.menuPhoneStatus)
        Button("打开主界面") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "dashboard")
        }
        if model.livePhoneState == "RINGING" || model.livePhoneState == "OFFHOOK" {
            Button("挂断电话") { model.hangupCurrentCall() }
        }
        Divider()
        Button("退出") {
            model.shutdownForAppExit()
            NSApp.terminate(nil)
        }
    }
}
#endif
