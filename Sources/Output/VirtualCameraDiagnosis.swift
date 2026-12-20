// VirtualCameraDiagnosis.swift - WHY the virtual camera is missing from this app's camera list,
// read from macOS instead of guessed.
//
// The card used to answer every "camera not visible" with one sentence, "Quit and reopen Airlive
// Bridge", and it was right only for one cause. A client on 2026-12-13 relaunched, removed the
// camera and restarted the Mac, and the card kept saying it. So the card now asks two questions,
// both read-only, and words its notice from the answers:
//
//   1. Is the camera's process running?  If it is, the camera exists and only THIS process cannot
//      list it: macOS shows a camera published after an app started only to apps opened after it
//      (Apple Developer Forums thread 734259, since 2023, Photo Booth included; no API refreshes
//      it). Relaunching is the remedy, and the only case where it is.
//   2. If not, what does macOS hold for the extension?  `propertiesRequest` (SystemExtensions,
//      macOS 12+) lists every staged copy with whether it is enabled, awaiting approval or
//      being uninstalled - each with its own remedy. Approved and enabled with no process is the
//      one cause we cannot name: that gets "Restart the Mac", the reference virtual camera's
//      own remedy for a camera missing from the device list.

import Foundation
import Darwin
import SystemExtensions
import os

private let diagnosisLog = Logger(subsystem: "studio.airlive.vcam", category: "diagnosis")

enum VirtualCameraDiagnosis: Equatable {
    /// Staged, waiting for the operator to approve it in System Settings.
    case awaitingApproval
    /// Approved, then switched off in System Settings.
    case disabledInSettings
    /// Removed; every copy macOS still lists goes at the next restart.
    case removedUntilRestart
    /// The camera runs, and this process cannot list it - relaunching fixes it.
    case runningButHiddenHere
    /// Approved and enabled, and macOS never launched it. The cause is not ours to read.
    case notLaunched

    /// Answer on the main queue; nil = macOS did not answer, which is NOT a verdict (logged where it
    /// happens) - the caller keeps what it shows and asks again.
    static func run(_ completion: @escaping (VirtualCameraDiagnosis?) -> Void) {
        if cameraProcessIsRunning() {
            diagnosisLog.notice("camera process is running; this app can't list it - relaunch fixes it")
            DispatchQueue.main.async { completion(.runningButHiddenHere) }
            return
        }
        PropertiesQuery.ask { copies in
            guard let copies else { completion(nil); return }
            let verdict = classify(copies)
            diagnosisLog.notice("camera process not running; macOS lists \(copies.count) cop(ies) → \(String(describing: verdict), privacy: .public)")
            completion(verdict)
        }
    }

    private static func classify(_ copies: [OSSystemExtensionProperties]) -> VirtualCameraDiagnosis {
        let kept = copies.filter { !$0.isUninstalling }
        if kept.isEmpty { return copies.isEmpty ? .notLaunched : .removedUntilRestart }
        if kept.contains(where: { $0.isAwaitingUserApproval }) { return .awaitingApproval }
        if !kept.contains(where: { $0.isEnabled }) { return .disabledInSettings }
        return .notLaunched
    }

    /// The extension runs as its own process, named after its bundle id, under a system user
    /// (`_cmiodalassistants`). Listing processes and their paths needs no privilege for an app
    /// outside the sandbox, which the Bridge is.
    private static func cameraProcessIsRunning() -> Bool {
        let suffix = "/" + SystemExtensionInstaller.extensionID
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return false }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)   // PROC_PIDPATHINFO_MAXSIZE
        for pid in pids.prefix(Int(filled)) where pid > 0 {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            if String(cString: path).hasSuffix(suffix) { return true }
        }
        return false
    }
}

/// One `propertiesRequest`, alive until macOS answers. Read-only: it installs and changes nothing.
private final class PropertiesQuery: NSObject, OSSystemExtensionRequestDelegate {
    private var completion: (([OSSystemExtensionProperties]?) -> Void)?
    /// Holds the query until its answer: the request keeps its delegate only weakly.
    private var selfRetain: PropertiesQuery?

    /// If macOS finishes the request without listing anything, this is how long to wait for a
    /// late list before answering "no answer". A local XPC round trip; a second is generous.
    private static let answerGrace: TimeInterval = 1
    /// If macOS never calls back at all (its service wedged or restarting - exactly when this card
    /// matters), answer "no answer" anyway, or the caller's check would wait for ever.
    private static let answerDeadline: TimeInterval = 5

    static func ask(_ completion: @escaping ([OSSystemExtensionProperties]?) -> Void) {
        let query = PropertiesQuery()
        query.completion = completion
        query.selfRetain = query
        let request = OSSystemExtensionRequest.propertiesRequest(
            forExtensionWithIdentifier: SystemExtensionInstaller.extensionID, queue: .main)
        request.delegate = query
        OSSystemExtensionManager.shared.submitRequest(request)
        DispatchQueue.main.asyncAfter(deadline: .now() + answerDeadline) {
            guard query.completion != nil else { return }
            diagnosisLog.error("properties request got no answer in \(answerDeadline) s")
            query.finish(nil)
        }
    }

    /// First answer wins; main queue only.
    private func finish(_ copies: [OSSystemExtensionProperties]?) {
        guard let completion else { return }
        self.completion = nil
        selfRetain = nil
        completion(copies)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        finish(properties)
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerGrace) { [weak self] in
            guard self?.completion != nil else { return }
            diagnosisLog.error("properties request finished without listing the extension")
            self?.finish(nil)
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let ns = error as NSError
        diagnosisLog.error("properties request failed: \(ns.domain, privacy: .public) \(ns.code) - \(ns.localizedDescription, privacy: .public)")
        finish(nil)
    }

    // Never reached for a properties request; required by the protocol.
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .cancel
    }
}
