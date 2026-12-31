import Foundation

// What each setup page says for each real state. Pure: no window, permission, network or sign-in call.

enum SetupStep: String, Codable, CaseIterable { case list, claude, chatgpt, speech, microphone, see, act }
enum Ability: Int, CaseIterable {
    case ask, gpt, talk, see, act
    var first: SetupStep { [.claude, .chatgpt, .speech, .see, .act][rawValue] }
}

/// Remembered between launches: place only. Never a permission or connection state.
struct SetupSaved: Codable, Equatable { var step = SetupStep.list, walking = false, finished = false }

struct ClaudeFacts: Equatable {
    enum State { case notChecked, checking, signingIn, missing, signedOut, blocked, ready }
    var state = State.notChecked, message = ""
}

struct GPTFacts: Equatable {
    enum State { case off, signingIn, ready, noPlan }
    var state = State.off, email = "", message = "", inUse = false
}

/// One reading of the screen session, supplied by the app.
struct ScreenSample { var busy = false, capturing = false, picture = false, status = "" }

/// Did a picture really arrive? "On" in macOS does not prove it, so the page tries once.
enum ScreenTry: Equatable {
    case none, picking, capturing(since: Double), picture, failed(String)
    static let patience = 10.0
    var running: Bool { switch self { case .picking, .capturing: return true; default: return false } }
    func next(_ s: ScreenSample, at now: Double) -> ScreenTry {
        switch self {
        case .picking:
            if s.picture { return .picture }
            if s.capturing { return .capturing(since: now) }
            return s.busy ? self : .none          // picker closed without a choice
        case .capturing(let since):
            if s.picture { return .picture }
            if !s.busy { return s.status.hasPrefix("Stopped") ? .none : .failed(s.status) }   // the person pressed Stop
            return now - since > Self.patience ? .failed("macOS sent no picture in 10 seconds.") : self
        case .none, .picture, .failed: return self
        }
    }
}

struct SetupPage: Equatable {
    enum Action: Equatable { case next, permission(PermissionModel.Kind), tryScreen(ScreenScope), connect, signIn, findClaude, stopClaude, disconnect, quit, control, controlSettings, gptIn, gptStop, gptOut, gptUse, claudeKey, gptKey }
    enum Tone { case plain, good, wait }
    var title: String, gives = "", limits = "", state = "", tone = Tone.plain, help = ""
    var button = "Continue", action = Action.next, enabled = true
    var other = "", otherAction = Action.next     // empty: no second button
    var skip = ""                                  // empty: nothing left to skip
    /// One thing to do in System Settings. `press` and `avoid` are macOS's own button names.
    struct Step: Equatable { var text: String, press = "", avoid = "" }
    var whole: Bool?                               // nil: no choice to show. true: whole Mac is selected
    var list = "", steps: [Step] = []              // list: the System Settings page the steps happen on
}

enum SetupModel {
    static let settings = "Open System Settings"
    static let updates = "This page updates by itself."

    /// The first run, voice first: Claude, speech, microphone, then mouse and keyboard. No microphone question when Talk could not use it.
    static func after(_ s: SetupStep, _ now: PermissionModel.Snapshot) -> SetupStep {
        switch s {
        case .list: return .claude
        case .claude: return .speech
        case .speech: return now.speech == .unsupported ? .act : .microphone
        case .microphone: return .act
        case .chatgpt: return .speech
        case .see, .act: return .list   // seeing a window is offered on the list, not in the first run
        }
    }

    // MARK: pages

    static func claude(_ f: ClaudeFacts) -> SetupPage {
        var p = SetupPage(title: "Ask Claude", gives: "Answers you and plans each step, using your own Claude Code sign-in.",
                          limits: "Sent to Claude: your words, this task's notes, what riftdrive remembers about you and, with control on, the text of each app you allow. Never pictures. \(Sharing.words) riftdrive never sees your password or how much usage you have left.", skip: "Skip")
        p.help = f.message
        // Instead of the sign-in, for whoever has a key. The window behind it says what it costs.
        if [.notChecked, .signedOut, .blocked].contains(f.state) { p.other = "Use an API Key…"; p.otherAction = .claudeKey }
        switch f.state {
        case .notChecked:
            p.state = "Not connected"; p.button = "Connect"; p.action = .connect
            if f.message.isEmpty { p.help = "Connect finds Claude Code and asks it whether you are signed in. It sends no question." }
        case .checking: p.state = "Checking Claude Code…"; p.tone = .wait; p.button = "Stop"; p.action = .stopClaude; p.skip = ""
        case .signingIn: p.state = "Finish signing in, in your browser"; p.tone = .wait; p.button = "Stop"; p.action = .stopClaude; p.skip = ""
        case .missing: p.state = "Claude Code not found"; p.button = "Check Again"; p.action = .connect; p.other = "Choose File…"; p.otherAction = .findClaude
        case .signedOut: p.state = "Installed, not signed in"; p.button = "Sign In…"; p.action = .signIn
        case .blocked: p.state = "Not usable yet"; p.button = "Check Again"; p.action = .connect
        case .ready: p.state = "Connected"; p.tone = .good; p.other = "Disconnect"; p.otherAction = .disconnect; p.skip = ""
            p.help = "Rechecked every few minutes while in use. Look at /usage in Claude Code before a long task."
        }
        return p
    }

    static func chatgpt(_ f: GPTFacts) -> SetupPage {
        var p = SetupPage(title: "Use ChatGPT", gives: "Answers you with your own ChatGPT plan. Optional, beside Claude.",
                          limits: "You sign in on OpenAI's page, never here. riftdrive receives your name, email and an access key, kept encrypted on this Mac. While ChatGPT is the chosen assistant, your words, this task's notes, what riftdrive remembers about you and the text of apps you allow go to OpenAI. \(Sharing.words)", skip: "Skip")
        switch f.state {
        case .off:
            p.state = "Not connected"; p.button = "Continue with ChatGPT"; p.action = .gptIn; p.other = "Use an API Key…"; p.otherAction = .gptKey
            p.help = (f.message.isEmpty ? "" : f.message + "\n") + "Your browser opens. You choose there whether riftdrive may use your plan.\nOpenAI offers this to open-source apps and selected private ones, so it may refuse riftdrive. Its Sign in with ChatGPT terms apply to you as the developer."
        case .signingIn: p.state = "Finish in your browser"; p.tone = .wait; p.button = "Stop"; p.action = .gptStop; p.skip = ""; p.help = "Nothing is connected until you allow it there."
        case .noPlan: p.state = "Signed in, plan use is off"; p.button = "Allow Plan Use…"; p.action = .gptIn; p.other = "Disconnect"; p.otherAction = .gptOut; p.help = f.message.isEmpty ? "ChatGPT cannot answer here until you allow plan use on OpenAI's page." : f.message
        case .ready:
            p.state = f.inUse ? "Connected and in use" : "Connected"; p.tone = .good; p.skip = ""; p.other = "Disconnect"; p.otherAction = .gptOut
            if !f.inUse { p.button = "Use ChatGPT"; p.action = .gptUse }
            p.help = (f.email.isEmpty ? "" : "Signed in as \(f.email).\n") + "Usage counts toward your ChatGPT plan. Switch assistants in the round button’s menu at any time."
        }
        return p
    }

    static func speech(_ s: SpeechState?, _ asked: Set<PermissionModel.Ask>) -> SetupPage {
        var p = SetupPage(title: "Speech to text", gives: "Turns your voice into text on this Mac. That is all it does: Claude does the thinking.",
                          limits: "A one-time download from Apple. Sound is not sent to Apple or Claude. The text goes to Claude only when you send it, or act by voice. Typing needs no download.", skip: "Skip Talk")
        switch s {
        case nil: p.state = "Checking…"; p.tone = .wait; p.enabled = false
        case .ready: p.state = "Installed"; p.tone = .good; p.skip = ""
        case .downloading: p.state = "macOS is downloading it"; p.tone = .wait; p.help = "You can carry on. Talk works once it finishes."; p.skip = ""
        case .needsDownload:
            p.state = "Not installed"; p.button = "Download…"; p.action = .permission(.speech)
            if asked.contains(.speech) { p.help = "The last download did not finish. Try again, or skip." }
        case .unsupported:
            p.state = "Not available on this Mac"; p.help = "Talk needs Apple's US English speech-to-text download. You can type instead, so there is no need to allow the microphone."; p.skip = ""
        }
        return p
    }

    static func microphone(_ m: MicState?, _ asked: Set<PermissionModel.Ask>) -> SetupPage {
        var p = SetupPage(title: "Microphone", gives: "Lets riftdrive hear you after you press Talk, until you press Stop.",
                          limits: "Sound stays on this Mac. In hands-free, your words go to Claude as text without pressing Send. It can pick up other people nearby.", skip: "Skip")
        switch m {
        case nil: p.state = "Checking…"; p.tone = .wait; p.enabled = false
        case .allowed: p.state = "Allowed"; p.tone = .good; p.help = "The microphone is still off. It starts only when you press Talk."; p.skip = ""
        case .restricted: p.state = "Blocked by this Mac's management"; p.help = "Only whoever manages this Mac can change it. You can type instead."; p.skip = ""
        case .notAsked where !asked.contains(.microphone):
            p.state = "Not asked yet"; p.help = "Continue opens the macOS question. Either answer is fine."; p.action = .permission(.microphone)
        case .notAsked, .denied:
            p.state = m == .denied ? "Off in System Settings" : "No answer yet"
            p.help = "macOS asks only once. To allow it, turn on riftdrive under Microphone. " + updates
            p.button = settings; p.action = .permission(.microphone)
        }
        return p
    }

    static func see(_ on: Bool?, _ asked: Set<PermissionModel.Ask>, _ t: ScreenTry) -> SetupPage {
        var p = SetupPage(title: "See your screen", gives: "Lets riftdrive watch your whole display, or one window, and read its text on this Mac.",
                          limits: "Pictures stay on this Mac. During a task, the text read from them goes to your assistant for each app you allow. A whole display includes notifications and anything else on it.", skip: "Skip")
        switch t {
        case .none:
            p.state = "Not tried yet"; p.button = "Entire Display"; p.action = .tryScreen(.display); p.other = "Choose Window…"; p.otherAction = .tryScreen(.window)
            p.help = on == true ? "Entire Display starts at once. Watching stops by itself after one picture." : "macOS shows its own picker. Choosing there is normally enough, with no permission to turn on."
        case .picking, .capturing:
            p.state = "Waiting for a picture"; p.tone = .wait; p.enabled = false; p.skip = ""
            p.help = "If the macOS picker is open, choose there. Press Escape to cancel. Watching stops by itself after one picture."
        case .picture:
            p.state = "Works: one picture arrived"; p.tone = .good; p.help = "Watching has already stopped. The picture was not saved or sent."; p.skip = ""
        case .failed(let why):
            p.state = "No picture arrived"; p.button = "Try Entire Display"; p.action = .tryScreen(.display)
            if on == true {
                p.help = why + "\nScreen Recording is on, but macOS may need riftdrive to quit and reopen. Setup comes back to this page."
                p.other = "Quit riftdrive"; p.otherAction = .quit
            } else {
                p.help = why + "\nThis Mac may also want Screen & System Audio Recording. That is broader: macOS would let riftdrive record anything on screen, and sound, at any time. It still uses only what you pick, without sound."
                p.other = asked.contains(.screen) ? "Open Settings" : "Broader Access…"; p.otherAction = .permission(.screen)
            }
        }
        return p
    }

    /// macOS 27.3 renamed the list and can limit it to chosen apps. The names match System Settings word for word.
    static var narrow: Bool { if #available(macOS 27.3, *) { return true }; return false }
    static var controlList: String { if narrow { return "System & App Protection Override" }; if #available(macOS 27.0, *) { return "Device Control and Data Access" }; return "Accessibility" }
    /// macOS answers "allowed" at once, but a running app keeps the click-and-key answer it had when it opened.
    /// So "allowed, yet no clicks" right after a change means one thing only: open the app again.
    private static func reopen(_ page: SetupPage, _ copy: String, _ folder: String) -> SetupPage {
        var p = page
        p.state = "Allowed. Reopen to finish"; p.list = ""; p.steps = []
        p.help = "Nothing more to turn on in System Settings.\n1. Click Quit riftdrive.\n2. Open “\(copy)” again" + (folder.isEmpty ? "." : " from your \(folder) folder.") + "\nmacOS lets a running app click and type only after it is reopened."
        p.button = "Quit riftdrive"; p.action = .quit; p.other = "Later"; p.otherAction = .next; p.skip = ""
        return p
    }
    /// It was already allowed when this copy opened, so reopening again would not help.
    private static func question(_ page: SetupPage, _ asked: Set<PermissionModel.Ask>, _ copy: String) -> SetupPage {
        var p = page
        p.state = "Clicks and keys are blocked"
        guard asked.contains(.posting) else { p.action = .permission(.control); p.help = "Reading apps is allowed. Continue lets macOS ask about clicks and keys."; return p }
        p.list = controlList; p.button = settings; p.action = .controlSettings
        p.steps = [SetupPage.Step(text: "Select this entry and click −", press: copy), SetupPage.Step(text: "Click + and choose this copy again", press: copy), SetupPage.Step(text: "Come back here, quit riftdrive and open it again")]
        p.help = "The entry in the list does not match this copy."
        return p
    }
    /// `whole`: what macOS reports now. `pick`: the owner's choice on this page, nil until made.
    static func act(_ ax: Bool?, _ post: Bool?, _ asked: Set<PermissionModel.Ask>, whole: Bool = false, pick: Bool? = nil, axAtOpen: Bool = false, copy: String = "riftdrive", folder: String = "", narrow: Bool = SetupModel.narrow) -> SetupPage {
        var p = SetupPage(title: "Use the mouse and keyboard", gives: "Lets riftdrive work in your apps, for tasks you give it.", skip: "Skip")
        let ours = "riftdrive uses it only for tasks you give it, and in Go it does not ask before a step, not even before it sends, pays or deletes. You can choose to be asked before each step instead. It does not open System Settings, Passwords, Keychain Access, 1Password, Bitwarden, Dashlane or LastPass. It does not record your typing."
        p.limits = "This lets an app see and control every app, and reach all data on this Mac, including what you type. " + ours
        guard let ax, let post else { p.state = "Checking…"; p.tone = .wait; p.enabled = false; return p }
        guard narrow else {
            if ax && post { p.state = "On for your whole Mac"; p.tone = .good; p.skip = ""; return p }
            if ax { return axAtOpen ? question(p, asked, copy) : reopen(p, copy, folder) }
            p.state = "Off"; p.action = .permission(.control)
            if asked.contains(.accessibility) {
                p.button = settings; p.list = controlList; p.steps = [SetupPage.Step(text: "In the list, turn on", press: copy)]
                p.help = updates + " Already on there? It may belong to an older copy. Select it, click −, then add this one with +."
            } else { p.help = "macOS asks next. You turn it on in System Settings." }
            return p
        }
        let selected = pick ?? (ax ? whole : true)
        p.whole = selected
        if !selected { p.limits = "riftdrive can see and control only the apps you add, including what is in their windows. " + ours }
        if ax && whole && selected {
            if !post { return axAtOpen ? question(p, asked, copy) : reopen(p, copy, folder) }
            p.skip = ""; p.state = "On for your whole Mac"; p.tone = .good
            return p
        }
        if ax && !whole && !selected {
            p.state = "On for the apps you added"; p.tone = .good; p.skip = ""
            p.help = "macOS asks when riftdrive first uses an app set to Ask First. Answer there, then press Continue in riftdrive.\nAdd or remove apps with ⓘ next to riftdrive in System Settings."
            p.other = settings; p.otherAction = .controlSettings
            return p
        }
        p.list = controlList; p.button = settings; p.action = .controlSettings
        if ax {   // on already, with the other choice
            p.state = whole ? "On for your whole Mac" : "On for the apps you added"
            p.steps = [SetupPage.Step(text: "To change it, select riftdrive and click", press: "−")]
            p.help = "Then come back here to add it again with your new choice. " + updates
            return p
        }
        p.state = "Off"
        guard asked.contains(.accessibility) else { p.list = ""; p.button = "Continue"; p.action = .control; p.help = "Continue opens System Settings. Nothing is on until you confirm it there."; return p }
        p.steps = [SetupPage.Step(text: "Below the list, click", press: "+"), SetupPage.Step(text: "Under Recently Requested, choose", press: copy)]
        p.steps += selected ? [SetupPage.Step(text: "Choose", press: "Override System Protections"), SetupPage.Step(text: "Read what macOS lists, then confirm there")]
                            : [SetupPage.Step(text: "Choose", press: "Choose Apps"), SetupPage.Step(text: "Add each app, such as Safari", press: "+")]
        p.help = updates + " Not listed? Click Choose App… and pick this copy of riftdrive."
        return p
    }

    // MARK: list

    static func name(_ a: Ability) -> (title: String, detail: String) {
        switch a {
        case .ask: return ("Ask Claude", "Your own Claude Code sign-in")
        case .gpt: return ("Use ChatGPT", "Your own ChatGPT plan, beside Claude")
        case .talk: return ("Talk", "Speech to text and microphone")
        case .see: return ("See your screen", "Your whole display or one window")
        case .act: return ("Use the mouse and keyboard", "Your whole Mac, or only some apps")
        }
    }
    /// Facts only. "Allowed" means macOS allows it, not that it has been seen working.
    static func fact(_ a: Ability, _ s: PermissionModel.Snapshot, _ c: ClaudeFacts, _ t: ScreenTry, whole: Bool = false, axAtOpen: Bool = false, gpt: GPTFacts = GPTFacts()) -> (text: String, tone: SetupPage.Tone) {
        switch a {
        case .ask:
            let p = claude(c)
            return (c.state == .signingIn ? "Signing in" : p.state, p.tone)
        case .gpt: let p = chatgpt(gpt); return (p.state, p.tone)
        case .talk:
            if s.speech == .unsupported { return ("Not available", .plain) }
            guard let speech = s.speech, let mic = s.microphone else { return ("Checking…", .wait) }
            if speech == .downloading { return ("Downloading", .wait) }
            if speech != .ready { return ("Needs a download", .plain) }
            switch mic {
            case .allowed: return ("Allowed", .good)
            case .notAsked: return ("Microphone not asked", .plain)
            case .denied: return ("Microphone off", .plain)
            case .restricted: return ("Microphone blocked", .plain)
            }
        case .see:
            switch t {
            case .picture: return ("Works", .good)
            case .failed: return ("No picture arrived", .plain)
            case .picking, .capturing: return ("Waiting", .wait)
            case .none: return ("Not tried yet", .plain)
            }
        case .act:
            guard let ax = s.accessibility, let post = s.posting else { return ("Checking…", .wait) }
if ax && !post && (whole || !narrow) { return axAtOpen ? ("Clicks blocked", .plain) : ("Reopen to finish", .wait) }
            return ax && narrow ? (whole ? "Whole Mac" : "Some apps", .good) : ax ? ("Allowed", .good) : ("Off", .plain)
        }
    }
}
