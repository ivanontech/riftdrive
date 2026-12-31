import Cocoa
import AVFoundation
import Speech
import ApplicationServices

/// Apple's speech files are shared by all apps, but `status` answers for this app only: a file that is on the Mac counts as "supported",
/// not installed, until this app has reserved its language. A new app ID starts without a reservation. (Measured on macOS 27.3.)
enum SpeechFiles {
    struct Missing: LocalizedError { var errorDescription: String? { "macOS gave no reason, but the speech files are still not there. Quit riftdrive, open it again and try once more" } }
    static func best(_ s: [SpeechState]) -> SpeechState { s.contains(.ready) ? .ready : s.contains(.downloading) ? .downloading : s.contains(.needsDownload) ? .needsDownload : .unsupported }
    static func judge(_ s: AssetInventory.Status, onMac: Bool) -> SpeechState {
        switch s { case .installed: return .ready; case .downloading: return .downloading; case .supported: return onMac ? .ready : .needsDownload; case .unsupported: return .unsupported; @unknown default: return .unsupported }
    }
    static func state(_ m: any SpeechModule) async -> SpeechState { let s = await AssetInventory.status(forModules: [m]); return judge(s, onMac: s == .supported ? await onMac(m) : false) }
    /// The files for US English are on this Mac, whoever downloaded them.
    static func onMac(_ m: any SpeechModule) async -> Bool {
        let l: [Locale] = m is SpeechTranscriber ? await SpeechTranscriber.installedLocales : m is DictationTranscriber ? await DictationTranscriber.installedLocales : []
        return l.contains { $0.identifier(.bcp47) == "en-US" }
    }
    /// Asked for before use, so macOS keeps the files. Downloads nothing here, because it is only called when they are on the Mac. A refusal does not matter.
    static func reserve(_ m: any SpeechModule) async {
        guard let l = (m as? any LocaleDependentSpeechModule)?.selectedLocales.first else { return }
        let mine = await AssetInventory.reservedLocales
        guard mine.count < AssetInventory.maximumReservedLocales, !mine.contains(where: { $0.identifier(.bcp47) == l.identifier(.bcp47) }) else { return }
        do { _ = try await AssetInventory.reserve(locale: l) } catch { let e = error as NSError; Diary.note("voice", "speech language not reserved, \(e.domain) \(e.code)", bad: true) }
    }
    /// macOS's speech service did not answer (NSCocoaErrorDomain 4097, 4099). That is a dropped connection, not a failed download.
    static func dropped(_ e: Error) -> Bool { let n = e as NSError; return n.domain == NSCocoaErrorDomain && [4097, 4099].contains(n.code) || (n.userInfo[NSUnderlyingErrorKey] as? Error).map(dropped) == true }
    /// A dropped connection is tried three times more, each time a little later. Nothing else is repeated.
    static func patient(_ waits: [Double] = [0.4, 1, 2], _ go: () async throws -> Void) async throws {
        for w in waits { do { return try await go() } catch where dropped(error) { Diary.note("voice", "speech service did not answer, trying again: \((error as NSError).domain) \((error as NSError).code)", bad: true); try await Task.sleep(nanoseconds: UInt64(w * 1e9)) } }
        try await go()
    }
    static func reason(_ e: Error) -> String { if dropped(e) { return "its speech service did not answer. Quit riftdrive, open it again and try once more. If that does not help, restart the Mac (\((e as NSError).domain) \((e as NSError).code))" }; let n = e as NSError; return e is Missing ? n.localizedDescription : "\(n.localizedDescription) (\(n.domain) \(n.code))" }
    /// Ends well only when the files are really there. Otherwise it says what macOS said.
    static func install<M>(_ all: [M], state: (M) async -> SpeechState, get: (M) async throws -> Void, note: (String) -> Void) async throws {
        var last: Error?, tried = false
        for (n, m) in all.enumerated() where await state(m) == .needsDownload {
            tried = true
            do { try await patient { try await get(m) } } catch { last = error; note("speech download \(n + 1) refused: \(reason(error))"); continue }
            if [.ready, .downloading].contains(await state(m)) { return }
            last = Missing(); note("speech download \(n + 1): \(reason(Missing()))")
        }
        if let last { throw last }
        // Nothing to try. Fine when the files are there, otherwise macOS named no speech engine at all, as when its service does not answer.
        if !tried { for m in all { if [.ready, .downloading].contains(await state(m)) { return } }; note("no speech engine to download, macOS named \(all.count)"); throw Missing() }
    }
}

// Real system calls. Kept out of PermissionChecks so the test cannot link any prompt.
extension PermissionSystem {
    static let live = PermissionSystem(
        screen: { CGPreflightScreenCaptureAccess() },
        accessibility: { AXIsProcessTrusted() },
        posting: { CGPreflightPostEventAccess() },
        microphone: {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .allowed
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notAsked
            @unknown default: return .denied
            }
        },
        speech: {
            var states: [SpeechState] = []
            for module in await speechModules() { states.append(await SpeechFiles.state(module)) }
            return SpeechFiles.best(states)
        },
        requestScreen: { _ = CGRequestScreenCaptureAccess() },
        requestAccessibility: {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        },
        requestPosting: { _ = CGRequestPostEventAccess() },
        requestMicrophone: { _ = await AVCaptureDevice.requestAccess(for: .audio) },
        installSpeech: {
            // In Converse order. When macOS refuses one, the next is tried: Dictation uses other files than Live.
            try await SpeechFiles.install(await speechModules(), state: { await SpeechFiles.state($0) }, get: { m in
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [m]) { try await request.downloadAndInstall() }
            }, note: { Diary.note("voice", $0, bad: true) })
        },
        openPane: { pane in
            let name: String
            switch pane {
            case .screen: name = "Privacy_ScreenCapture"
            case .accessibility: name = "Privacy_Accessibility"
            case .microphone: name = "Privacy_Microphone"
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + name) { NSWorkspace.shared.open(url) }
        })

    // Same modules and order as Converse.prepare(): Live, Dictation, Standard, Long.
    static func speechModules() async -> [any SpeechModule] {
        let us = Locale(identifier: "en-US")
        func american(_ l: Locale) -> Bool { l.language.languageCode?.identifier == "en" && l.region?.identifier == "US" }
        var choices: [any SpeechModule] = []
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: us), american(l) {
            choices.append(SpeechTranscriber(locale: l, preset: .progressiveTranscription))
            choices.append(SpeechTranscriber(locale: l, preset: .transcription))
        }
        if let l = await DictationTranscriber.supportedLocale(equivalentTo: us), american(l) {
            choices.insert(DictationTranscriber(locale: l, preset: .progressiveLongDictation), at: min(1, choices.count))
            choices.append(DictationTranscriber(locale: l, preset: .longDictation))
        }
        return choices
    }
}
