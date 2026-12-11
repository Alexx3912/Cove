import AppKit
import PocketVMCore
import SwiftUI

@main
struct PocketVMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Cove", id: "library") {
            LibraryView()
                .environment(model)
        }
        .defaultSize(width: 780, height: 500)

        WindowGroup("Desktop", for: UUID.self) { $id in
            if let id {
                VMWindowView(id: id)
                    .environment(model)
            }
        }
        .defaultSize(width: 1280, height: 840)
    }
}

/// Asks before quitting while VMs are running, then stops them.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Double-clicking a .pocketvm file (or dropping it on the app) imports it.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in await AppModel.shared.importFiles(urls) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        let busy = model.isBusy
        let running = model.anyRunning
        if busy {
            let alert = NSAlert()
            alert.messageText = "Cove is still working on a desktop. Quit anyway?"
            alert.informativeText = "An import or export will be stopped and cleaned up, and a desktop that is being created will be deleted. A finished macOS download is kept, so the next try skips it."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        if running {
            let alert = NSAlert()
            alert.messageText = "Stop running desktops and quit?"
            alert.informativeText = "Running desktops will be turned off right away. Anything unsaved inside them will be lost."
            alert.addButton(withTitle: "Stop Desktops and Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        guard busy || running else { return .terminateNow }
        Task { @MainActor in
            // Stop an import/export and let it remove its unfinished VM or file before the app goes away.
            await model.cancelTransferAndWait()
            await model.stopAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
