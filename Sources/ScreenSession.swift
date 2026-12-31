import Cocoa
import ScreenCaptureKit
import VideoToolbox

// One user-chosen window or display. Observe keeps only the newest picture in memory.
// Record writes a silent movie to riftdrive's own folder. No audio, upload, OCR or input here.
// Nothing runs without a click on choose, a pick in the macOS picker and a click on Start.

/// Receives pictures off the main thread. After close() returns, nothing more is kept.
final class ScreenFrames: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock(), keeps: Bool
    private var open = true, count = 0, newest: CVPixelBuffer?
    private let movie: Movie?
    init(keeps: Bool, movie: Movie? = nil) { self.keeps = keeps; self.movie = movie }
    var pictures: Int { lock.lock(); defer { lock.unlock() }; return count }
    var picture: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return newest }
    func close() { lock.lock(); defer { lock.unlock() }; open = false; newest = nil }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status == .complete || status == .started else { return }
        lock.lock(); let go = open
        if go { count += 1; if keeps { newest = image } }
        lock.unlock()
        // Outside the lock: if writing ever blocks, Stop still returns at once.
        if go { movie?.add(image, at: sample.presentationTimeStamp) }
    }
}

enum ScreenEvent {
    case picked(SCContentFilter), cancelled, pickerFailed(Int), scopeChanged
    case ended(Int), closedWindow
}

/// One per session, so a late callback from an old session is recognised and dropped.
final class ScreenRelay: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, @unchecked Sendable {
    let token: Int
    private let deliver: @MainActor (ScreenRelay, ScreenEvent) -> Void
    init(token: Int, deliver: @escaping @MainActor (ScreenRelay, ScreenEvent) -> Void) { self.token = token; self.deliver = deliver }
    private func send(_ event: ScreenEvent) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(self, event) } }
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) { if stream == nil { send(.cancelled) } }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        send(stream == nil ? .picked(filter) : .scopeChanged)
    }
    func contentSharingPickerStartDidFailWithError(_ error: any Error) { send(.pickerFailed((error as NSError).code)) }
    func stream(_ stream: SCStream, didStopWithError error: any Error) { send(.ended((error as NSError).code)) }
    func streamDidBecomeInactive(_ stream: SCStream) { send(.closedWindow) }
}

@MainActor final class ScreenSession: NSObject {
    /// Called after every visible change. Show `status` in the main window too.
    var onChange: (() -> Void)?
    private(set) var model = ScreenModel()
    var busy: Bool { model.busy }
    var capturing: Bool { model.capturing }

    private enum Saving: Equatable { case none, on, finishing, saved(Double), failed(String) }
    private var saving = Saving.none, movie: Movie?
    /// The last finished recording, in riftdrive's own folder.
    private(set) var file: URL?
    private var writing: Bool { saving == .on || saving == .finishing }
    private var relay: ScreenRelay?, frames: ScreenFrames?, filter: SCContentFilter?
    private var stream: SCStream?, area: CGRect?, owner: pid_t = 0
    private var starting: Task<Void, Never>?, closing: Task<Void, Never>?
    private var timer: Timer?, watching = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var status: String {
        switch model.phase {
        case .off: return model.reason + fileNote
        case .choosing: return "Choose in the macOS picker"
        case .review: return "Nothing captured yet · " + model.scope
        case .starting: return "Starting · " + model.scope
        case .live:
            if model.use == .observe { return "● WATCHING · \(model.scope) · \(model.elapsed(at: now))" }
            return "● RECORDING · \(model.scope) · \(model.elapsed(at: now))"
        case .stopping: return "Stopping · no more pictures are kept"
        case .stuck: return "Pictures stopped here, but macOS has not confirmed. Press STOP again, or quit riftdrive."
        }
    }
    /// The two lines on the notice. Red and a dot mean capture may be running.
    private var notice: (String, String) {
        switch model.phase {
        case .off: return ("", "")
        case .choosing: return ("Choose what to share", "Use the macOS picker")
        case .review: return ("Nothing captured yet", model.scope)
        case .starting: return ("● Starting", model.scope)
        case .live: return ((model.use == .record ? "● Recording · " : "● Watching · ") + String(model.elapsed(at: now).prefix { $0 != " " }), model.scope)
        case .stopping: return ("● Stopping", "No more pictures are kept")
        case .stuck: return ("● Stop not confirmed", "Press Stop again, or quit riftdrive")
        }
    }
    /// How the last recording ended: nil until its file is finished.
    var recordingNote: (text: String, saved: Bool)? {
        switch saving {
        case .none, .on, .finishing: return nil
        case .saved(let n): return ("Recording saved · \(Int(n.rounded())) s", true)
        case .failed(let why): return ("Recording problem: " + why, false)
        }
    }
    private var fileNote: String {
        switch saving {
        case .none: return ""
        case .on, .finishing: return " · finishing the file"
        case .saved(let n): return " · recording saved, \(Int(n.rounded())) s"
        case .failed(let why): return " · " + why
        }
    }

    // MARK: Choose and review

    /// Call only from a user's click. Never from a model reply, screen text, voice or a timer.
    /// Returns a problem to show, or nil when the macOS picker is opening.
    @discardableResult func choose(_ use: ScreenUse, _ want: ScreenScope) -> String? {
        let picker = SCContentSharingPicker.shared
        guard !writing else { return "Finishing the last recording. Try again in a few seconds." }
        // The picker is shared by the whole app. Another reader would receive this pick too.
        guard !picker.isActive else { return "Another window pick is open" }
        guard let token = model.choose(use, at: now) else { return "Stop the current screen session first" }
        saving = .none; movie = nil; area = nil
        let link = ScreenRelay(token: token) { [weak self] relay, event in self?.handle(relay, event) }
        relay = link
        // With Screen Recording already allowed, the click names the display, so there is nothing left to pick.
        if want == .display, CGPreflightScreenCaptureAccess() {
            Diary.note("screen", "whole display asked for, permission is on, no picker")
            watch(); changed(); Task { await direct(link) }
            return nil
        }
        openPicker(link, want)
        return nil
    }
    /// The display riftdrive's panel is on, without riftdrive's own windows.
    private func direct(_ link: ScreenRelay) async {
        let wanted = ((Front.panel?.screen ?? NSScreen.main)?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        var found: SCShareableContent?, code = 0
        do { found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch { code = (error as NSError).code }
        guard link === relay, link.token == model.id, model.phase == .choosing else { return }
        guard let found, let d = found.displays.first(where: { $0.displayID == wanted }) ?? found.displays.first else {
            Diary.note("screen", "display list failed (\(code)), opening the picker", bad: true); openPicker(link, .display); return
        }
        // A remote helper draws its own pointer in a window over everything. It is no part of what the owner is showing.
        let own = found.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier || Self.helper($0.bundleIdentifier) }
        if own.count > 1 { Diary.note("screen", "\(own.count - 1) remote helper(s) left out of the picture") }
        handle(link, .picked(SCContentFilter(display: d, excludingApplications: own, exceptingWindows: [])))
    }
    /// Skydive's bundle ID is com.openai.sky.dive.agent.
    static func helper(_ bundle: String) -> Bool { bundle == "com.openai.sky" || bundle.hasPrefix("com.openai.sky.") }
    private func openPicker(_ link: ScreenRelay, _ want: ScreenScope) {
        let picker = SCContentSharingPicker.shared
        var setup = SCContentSharingPickerConfiguration()
        // One kind at a time, asked for by name. With both, the display button is a small extra that macOS can leave out.
        setup.allowedPickerModes = want == .display ? [.singleDisplay] : [.singleWindow]
        setup.allowsChangingSelectedContent = false
        if let own = Bundle.main.bundleIdentifier { setup.excludedBundleIDs = [own] }
        picker.defaultConfiguration = setup
        picker.maximumStreamCount = 1
        picker.add(link); picker.isActive = true
        if !watching { watch() }
        changed()
        Diary.note("screen", "opening the macOS picker for \(want == .display ? "a display" : "a window"), \(NSScreen.screens.count) display(s)")
        picker.present(using: want == .display ? .display : .window)
    }

    private func handle(_ link: ScreenRelay, _ event: ScreenEvent) {
        guard link === relay else { return }
        guard link.token == model.id else { return }
        switch event {
        case .picked(let c): Diary.note("screen", "picked, kind \(c.style.rawValue)")
        case .cancelled: Diary.note("screen", "picker cancelled")
        case .pickerFailed(let code): Diary.note("screen", "picker failed (\(code))", bad: true)
        case .ended(let code): Diary.note("screen", "capture ended by macOS (\(code))", bad: true)
        case .scopeChanged: Diary.note("screen", "shared content changed")
        case .closedWindow: Diary.note("screen", "content closed")
        }
        switch event {
        case .picked(let choice):
            guard model.phase == .choosing else { return }
            guard let text = describe(choice), model.picked(link.token, scope: text, at: now) else { stop("Choose exactly one window or display"); return }
            filter = choice; begin(link.token)   // the menu click plus the macOS pick are the consent; no second click
        case .cancelled: if model.phase == .choosing { stop("Nothing chosen · screen off") }
        case .pickerFailed(let code): stop("macOS picker unavailable (\(code))")
        case .scopeChanged: stop("Shared content changed · choose again")
        case .ended(let code): stop(Self.explain(code))
        case .closedWindow: stop("The chosen content closed · stopped")
        }
    }

    private func describe(_ f: SCContentFilter) -> String? {
        guard f.contentRect.width >= 1, f.contentRect.height >= 1 else { return nil }
        switch f.style {
        case .window:
            guard f.includedWindows.count == 1, let w = f.includedWindows.first, let app = w.owningApplication,
                  app.processID != ProcessInfo.processInfo.processIdentifier else { return nil }
            let title = String((w.title ?? "").prefix(40))
            return "one \(app.applicationName) window" + (title.isEmpty ? "" : " “\(title)”")
        case .display:
            guard f.includedDisplays.count == 1, let d = f.includedDisplays.first else { return nil }
            return "WHOLE DISPLAY “\(Self.screen(d.displayID)?.localizedName ?? "Display \(d.displayID)")”, including notifications"
        default: return nil
        }
    }
    private static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    // MARK: Capture

    private func begin(_ token: Int) {
        guard let choice = filter, let link = relay, link.token == token else { return }
        showIndicator()
        guard indicator.isVisible, model.confirm(token, at: now) else { stop("Capture notice unavailable · nothing captured"); return }
        filter = nil
        let record = model.use == .record
        let setup = SCStreamConfiguration()
        let points = choice.contentRect.size
        let scale = min(Double(choice.pointPixelScale), 3840 / max(points.width, points.height))
        setup.width = max(2, Int(points.width * scale) / 2 * 2); setup.height = max(2, Int(points.height * scale) / 2 * 2)
        setup.minimumFrameInterval = CMTime(value: 1, timescale: record ? 30 : 1)
        setup.pixelFormat = kCVPixelFormatType_32BGRA
        setup.queueDepth = record ? 6 : 4; setup.showsCursor = record
        setup.capturesAudio = false; setup.captureMicrophone = false
        if record {
            let (url, why) = Movie.newFile()
            guard let url else { stop(why); return }
            do { movie = try Movie(url: url, width: setup.width, height: setup.height) } catch { stop("The movie file could not be started (\((error as NSError).code))"); return }
            saving = .on
        }
        area = choice.style == .display ? choice.includedDisplays.first?.frame : nil
        owner = choice.style == .window ? choice.includedWindows.first?.owningApplication?.processID ?? 0 : 0
        let sink = ScreenFrames(keeps: !record, movie: movie), s = SCStream(filter: choice, configuration: setup, delegate: link)
        do { try s.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "local.opendive.screen")) }
        catch { stop("Capture setup failed (\((error as NSError).code))"); return }
        frames = sink; stream = s; changed()
        starting = Task { [weak self] in
            var problem: Int?
            do { try await s.startCapture() } catch { problem = (error as NSError).code }
            guard let self, self.model.id == token else { return }   // Stopped meanwhile: close() finishes the job.
            if let problem { self.stop(Self.explain(problem)); return }
            guard self.model.started(token, at: self.now) else { return }
            Diary.note("screen", "capture started")
            self.changed()
        }
    }
    /// Newest picture while watching. It is untrusted screen content: check isCurrent(id) before using any result.
    /// `area` is the picture's place on screen, known only for a whole display. `owner` is the app of a watched window.
    func snapshot() -> (image: CGImage, id: Int, area: CGRect?, owner: pid_t)? {
        guard model.phase == .live, model.use == .observe, let buffer = frames?.picture else { return nil }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else { return nil }
        return (image, model.id, area, owner)
    }
    func isCurrent(_ id: Int) -> Bool { model.phase == .live && model.id == id }

    // MARK: Stop

    @objc private func stopClicked() { stop("Stopped · screen off") }

    /// Safe to call at any time, any number of times. Pictures are dropped before this returns.
    func stop(_ why: String = "Stopped · screen off") {
        guard model.busy else { return }   // Idle: touches no picker, window or observer.
        if model.phase == .stuck { close(); return }
        Diary.note("screen", "stop: \(why) · pictures \(frames?.pictures ?? 0)", bad: !why.hasPrefix("Stopped") && !why.hasPrefix("Nothing chosen") && why != "Quitting")
        let teardown = model.stop(why, at: now)
        frames?.close(); filter = nil
        // The file is finished on its own, with its own limit, whether or not macOS confirms that capture ended.
        if saving == .on, let m = movie {
            saving = .finishing
            Task { [weak self] in
                let r = await m.finish()
                guard let self, self.movie === m else { return }
                self.movie = nil
                switch r {
                case .saved(let url, let n): self.file = url; self.saving = .saved(n)
                case .nothing: self.saving = .failed("no picture arrived, so nothing was saved")
                case .failed(let why): self.saving = .failed(why)
                }
                self.changed()
            }
        }
        if teardown && stream != nil { close() }
        else if teardown { model.closed(confirmed: true, at: now) }   // Never reached macOS.
        if !model.busy { rest() }
        changed()
    }
    private func close() {
        guard let s = stream else { return }
        let start = starting
        closing = Task { [weak self] in
            // Try at once, then again when start-up settles: a stream that is still starting may refuse.
            var ended = await Self.end(s)
            if let start { await start.value; ended = await Self.end(s) }
            guard let self, self.stream === s else { return }
            self.closing = nil
            self.model.closed(confirmed: ended, at: self.now)
            if ended { self.stream = nil; self.starting = nil; self.frames = nil; self.rest() }
            self.changed()
        }
    }
    private static func end(_ s: SCStream) async -> Bool {
        var code: Int?
        do { try await s.stopCapture() } catch { code = (error as NSError).code }
        if #available(macOS 27.0, *) { return !s.isCapturing }
        guard let code else { return true }
        return [SCStreamError.attemptToStopStreamState, .userStopped, .systemStoppedStream].contains { $0.rawValue == code }
    }
    /// Await before quitting so a recording can be finished. Gives up after seven seconds.
    func finish() async {
        stop("Quitting")
        let limit = now + 7
        while now < limit {
            if !model.busy && !writing { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    private func rest() {
        let picker = SCContentSharingPicker.shared
        if let link = relay, watching { picker.remove(link); picker.isActive = false }
        watching = false
        timer?.invalidate(); timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        indicator.orderOut(nil)
    }
    private static func explain(_ code: Int) -> String {
        switch code {
        case SCStreamError.userDeclined.rawValue: return "macOS did not allow capture (\(code))"
        case SCStreamError.userStopped.rawValue: return "Stopped from the macOS menu bar"
        case SCStreamError.systemStoppedStream.rawValue: return "macOS stopped capture (\(code))"
        default: return "Capture ended (\(code))"
        }
    }

    // MARK: Things that end a session

    private func watch() {
        watching = true
        let work = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            work.addObserver(self, selector: #selector(away), name: name, object: nil)
        }
        // Undocumented but long-standing name. Display sleep above is the documented backstop.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(away), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displays), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    @objc private func away() { stop("Mac locked or asleep · stopped") }
    @objc private func displays() { stop("Displays changed · choose again") }
    private func tick() {
        let seen = indicator.isVisible && indicator.isOnActiveSpace && indicator.occlusionState.contains(.visible)
        if let why = model.tick(at: now, indicatorVisible: seen, pictures: frames?.pictures ?? 0) { stop(why) } else { changed() }
    }

    // MARK: Indicator

    // A small strip, always on top while anything is captured. Capture ends if it cannot be seen.
    // It never takes keyboard focus, can be dragged, and will appear inside a whole-display recording.
    private let heading = NSTextField(labelWithString: ""), stopButton = NSButton()
    private var placed: NSPoint?
    private lazy var indicator: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 236, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.becomesKeyOnlyIfNeeded = true
        p.appearance = NSAppearance(named: .darkAqua); p.backgroundColor = NSColor(srgbRed: 0.045, green: 0.08, blue: 0.125, alpha: 1)
        heading.frame = NSRect(x: 12, y: 8, width: 152, height: 16); heading.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); heading.lineBreakMode = .byTruncatingTail
        stopButton.frame = NSRect(x: 168, y: 4, width: 62, height: 24); stopButton.target = self; stopButton.action = #selector(stopClicked)
        stopButton.title = "■ Stop"; stopButton.bezelStyle = .smallSquare; stopButton.controlSize = .small; stopButton.font = .systemFont(ofSize: 11)
        for v in [heading, stopButton] as [NSView] { p.contentView?.addSubview(v) }
        return p
    }()
    /// Bottom right of the captured screen, away from menus, toolbars and window buttons. Stays where the owner drags it.
    private func showIndicator() {
        var home = NSScreen.main
        if let f = filter, f.style == .display, let d = f.includedDisplays.first { home = Self.screen(d.displayID) ?? home }
        let moved = placed != nil && placed != indicator.frame.origin && home?.frame.contains(indicator.frame) == true
        if !moved, let area = home?.visibleFrame { indicator.setFrameOrigin(NSPoint(x: area.maxX - indicator.frame.width - 16, y: area.minY + 16)); placed = indicator.frame.origin }
        indicator.orderFrontRegardless()
    }
    private func changed() {
        if model.busy {
            let words = notice
            heading.stringValue = words.0; heading.toolTip = words.1; heading.textColor = model.capturing ? .systemRed : .white
        }
        onChange?()
    }
}
