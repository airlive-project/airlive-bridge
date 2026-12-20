// VirtualCameraRemedies.swift - everything the operator can DO about the virtual camera from the
// Bridge: remove it, reopen the Bridge so it can see it, open the System Settings page
// that approves and switches it on. The card's notices (VirtualCameraOutput, OutputNotice) say
// which one applies; this file is the doing.

import SwiftUI
import AppKit

// MARK: - Remove

enum VirtualCameraRemoval {
    /// Unstage the camera extension - the ONLY reliable way to take the virtual camera off a Mac.
    /// macOS is documented to remove a system extension when its app is deleted, and does not
    /// always do it (it regressed again in macOS 26); `systemextensionsctl uninstall` is refused
    /// while SIP is on, which is always. Only the app that installed an extension may ask for its
    /// removal - so if this app did not offer it, "Airlive Bridge Virtual Camera" would stay in
    /// every app's camera list for ever, with nothing left to feed it.
    ///
    /// Lives in Settings → Outputs only (it was an app-menu item nobody found, operator 2026-12-13),
    /// for taking the camera off the Mac - never offered as a fix: removing is what failed with
    /// errors 13 and 4 in the field, and it drops the source from every app. Asks first; on success every Virtual Camera output is switched
    /// off - and nothing is blocked: turning it on again reinstalls at once.
    static func confirmAndRemove(model: BridgeModel) {
        let confirm = NSAlert()
        confirm.messageText = "Remove the virtual camera from this Mac?"
        confirm.informativeText = """
        “\(kVCamDeviceName)” disappears from every app that lists cameras. Turn the Virtual \
        Camera output on again to reinstall it - macOS will ask you to approve it once more.
        """
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Remove")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        SystemExtensionInstaller.shared.deactivate { outcome in
            let done = NSAlert()
            switch outcome {
            case .installed, .afterRestart:
                for case let camera as VirtualCameraOutput in model.programOutputs { camera.noteRemoved() }
                model.objectWillChange.send()
                done.messageText = "Virtual camera removed."
                done.informativeText = "Turn the Virtual Camera output on to install it again."
            case .needsApproval:
                done.messageText = "Confirm the removal in System Settings."
                done.informativeText = "macOS is asking you to approve it: System Settings → General → Login Items & Extensions."
            case .notInApplications:
                done.messageText = "Move Airlive Bridge to /Applications first."
                done.informativeText = "macOS only lets an app manage its camera extension from there."
            case .failed(let why):
                done.alertStyle = .warning
                done.messageText = "The virtual camera couldn't be removed."
                done.informativeText = why
            }
            done.runModal()
        }
    }
}

// MARK: - Reopen

enum AppRelaunch {
    /// Quit and open this same copy of the Bridge again. AppKit has no relaunch call, so a tiny
    /// shell waits for this process to exit and then opens the bundle - the pattern app updaters
    /// use. The quit goes through the normal path, live-stream question included; if the operator
    /// cancels it, the waiting shell is stopped too, so nothing reopens later by surprise.
    static func relaunch() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try waiter.run() } catch {
            NSLog("Reopen Bridge: couldn't start the relauncher - %@", error.localizedDescription)
            return
        }
        NSApp.terminate(nil)
        waiter.terminate()   // only reached when the quit was cancelled
    }
}

// MARK: - System Settings

enum SystemSettingsLink {
    /// General → Login Items & Extensions: where camera extensions are approved and switched on.
    static let extensions = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
}
