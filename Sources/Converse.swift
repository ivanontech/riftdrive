import Cocoa
import AVFoundation
import Speech

// Single producer. Never pass the engine's borrowed buffers to Speech.
final class Feed: @unchecked Sendable {
    let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(32))
    private let lock = NSLock()
    private var clock = SoundClock()
    private var ended = false, count = 0, db = -90.0, fault = false, fed = 0.0, fresh: [Voices.Level] = []
    private let converter: AVAudioConverter
    init?(_ hardware: AVAudioFormat, _ target: AVAudioFormat) {
        guard hardware.sampleRate > 0, hardware.channelCount > 0, hardware.commonFormat == .pcmFormatFloat32,
              let c = AVAudioConverter(from: hardware, to: target) else { return nil }
        converter = c
        converter.primeMethod = .none
    }
    func sample() -> (Int,Double,Bool) {
        lock.lock(); defer { lock.unlock() }; return (count,db,fault)
    }
    /// Loudness every 20 ms since the last call, by the clock of the sound itself. No sound is kept.
    func levels() -> [Voices.Level] { lock.lock(); defer { lock.unlock() }; let f = fresh; fresh = []; return f }
    /// When the sound at this place was heard, and when the first sound came in.
    func heardAt(_ at: Double) -> Double? { lock.lock(); defer { lock.unlock() }; return clock.time(at) }
    var since: Double? { lock.lock(); defer { lock.unlock() }; return clock.since }
    func close() {
        lock.lock(); defer { lock.unlock() }; ended = true; sink.finish()
    }
    func tap(_ b: AVAudioPCMBuffer, _ when: AVAudioTime) {
        lock.lock(); defer { lock.unlock() }
        guard !ended, !fault, b.frameLength > 0 else { return }
        guard b.format == converter.inputFormat, let p = b.floatChannelData?[0] else { fault = true; return }
        count += 1
        // The earlier of the two, so that a wrong clock can only make an answer look older, never newer.
        let latest = ProcessInfo.processInfo.systemUptime - Double(b.frameLength)/b.format.sampleRate
        clock.heard(fed, when.isHostTimeValid ? min(latest,AVAudioTime.seconds(forHostTime:when.hostTime)) : latest)
        var power = 0.0
        for i in 0..<Int(b.frameLength) { let v = Double(p[i*b.stride]); power += v*v }
        db = max(-90,min(0,10*log10(max(1e-9,power/Double(b.frameLength)))))
        let slice = max(1,Int(b.format.sampleRate/50)), n = Int(b.frameLength); var k = 0
        while k < n {
            let e = min(n,k+slice); var s = 0.0; for i in k..<e { let v = Double(p[i*b.stride]); s += v*v }
            fresh.append(Voices.Level(at:fed+Double(k)/b.format.sampleRate,db:max(-90,min(0,10*log10(max(1e-9,s/Double(e-k))))))); k = e
        }
        if fresh.count > 3000 { fresh.removeFirst(1000) }
        fed += Double(n)/b.format.sampleRate
        let out = converter.outputFormat
        let frames = ceil(Double(b.frameLength)*out.sampleRate/b.format.sampleRate)+64
        guard let pcm = AVAudioPCMBuffer(pcmFormat:out, frameCapacity:AVAudioFrameCount(frames)) else { fault=true; return }
        var used = false
        let result = converter.convert(to:pcm,error:nil) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true; status.pointee = .haveData; return b
        }
        if result == .error { fault=true; return }
        if pcm.frameLength > 0, case .dropped = sink.yield(AnalyzerInput(buffer:pcm)) { fault=true }
    }
}

/// Knows when the press behind its action began. The action itself comes when the button is let go, perhaps on another question.
final class CardButton: NSButton {
    private var down:Double?
    /// A press by VoiceOver or another aid has no beginning, so it counts from now. A key that is held down is not a new press.
    var began:Double? {
        if let down { return down }
        if let e=NSApp.currentEvent, e.type == .keyDown, e.isARepeat { return nil }
        return ProcessInfo.processInfo.systemUptime
    }
    override func mouseDown(with e:NSEvent) { down=e.timestamp; defer { down=nil }; super.mouseDown(with:e) }
    override func keyDown(with e:NSEvent) { down=e.isARepeat ? -1 : e.timestamp; defer { down=nil }; super.keyDown(with:e) }
}

// One shared button: Stop whenever anything can be stopped, otherwise Talk.
// STOP ends work. It does not erase text, sign out or change macOS permissions.
final class Canvas: NSView { override var isFlipped:Bool { true } }

@main @MainActor final class Converse: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared, owner = Converse()
        app.delegate = owner; app.setActivationPolicy(.regular)
        withExtendedLifetime(owner) { app.run() }
    }
    enum Phase { case idle, checking, starting, listening, stopping }
    var phase = Phase.idle, id=0, quitting=false, tapped=false, flushing=false
    var lastBuffer=0.0, deadline=0.0, seen=0, lastChange=0.0, settleUntil=0.0, wasLive=false
    var now:Double { ProcessInfo.processInfo.systemUptime }
    var engine:AVAudioEngine?, feed:Feed?, analyzer:SpeechAnalyzer?, watch:NSObjectProtocol?, presses:Any?
    var job:Task<Void,Never>?, reader:Task<Void,Error>?, flush:Task<Void,Never>?
    var finalWords="", draft="", route="", turns=Turns(), live=("",""), began=0.0, level=0.0
    var outcome="" { didSet { if outcome != oldValue, !outcome.isEmpty { Diary.note("state",outcome,bad:["Not sure","Microphone not","Voice needs"].contains { outcome.hasPrefix($0) }) } } }
    var tickAt=0.0, facts="", stalls=0, stallMost=0.0
    /// When the sound of the last word ended, and how far behind it the written word came. For the log only.
    var soundAt:Double?, wordLag:Double?
    /// Where on the sound's own clock the last written word ended, and whether this phrase was ended by the silence of the room. For the pace and the log.
    var wordEnd:Double?, bySound=false
    var voice="", entryVoice=false, filledAt=0.0, latency=Latency(), handsFree=true, model="", lastSay="", connecting=false, modeChosen=false, hint="", hintAt = -100.0, heldHintAt = -100.0, barOK=true, shownAt=0.0, shownText="", replying=false, stoppedAt = -100.0
    var finals=[Voices.Word](), drafts=[Voices.Word](), mineLevel:Double?, spokeAt:Double?, heardFrom:Double?, typedAt:Double?, nearby=Crowd(), crowd=0, blurred=false, ear=StopEar(), stopBy="Stop button, shortcut or menu", renewing=false, renewed=false, renewals=[Double](), cardNote=""
    var ownerLevel:Double? { learned.level }
    var micCode="", levelBefore:Double?      // which microphone the level belongs to and what was kept for it, see VoiceMemory
    var loudness=[Voices.Level](), cut=0, learned=OwnLevel()   // no sound is kept
    let gpt=OpenAIClient()
    var askPlan=false, gptNext=false, brain=Brain.claude, asideAt=0.0
    var claude=ClaudeFacts(), claudePath="", planOK=false, retry:UInt64?
    // A question that goes away and comes back is a new question.
    var planCard=false { didSet { if planCard != oldValue { shownAsk=nil } } }
    var backCard=false { didSet { if backCard != oldValue { shownAsk=nil } } }
    var others:Any?, intruder:(pid_t,Double)?
    var lastReply="", overheard=false, likely=false, likelies=Set<UInt64>(), doubts=Set<UInt64>(), doubtful=false, toneAt = -9.0, finishedAt:Double?
    var needsResume=false, screenWasBusy=false, screenDone=false, quitBy=0.0, reading=false
    let client=SubscriptionClient(), queue=LocalQueue(), link=Link(), history=ActionHistory(), guide=PermissionGuide(), book=TaskBook(), mind=Mind(), screen=ScreenSession()
    lazy var agent=Agent(book:book)
    lazy var keys=HotKeys(system:.live) { [weak self] job in self?.hotKey(job) }
    lazy var menu=AppMenu(keys:keys,port:.live,stop:{ [weak self] in self?.cancel() },typed:{ [weak self] in self?.entry.stringValue ?? "" },controlOpen:{ [weak self] in self.map { $0.agent.busy || $0.screen.busy } ?? true })
    lazy var mindWindow=MindWindow(mind:mind,book:book)
    /// Working on open tasks while the owner is away, see Away. `ownerAt`: last time the owner said or asked something.
    /// Tasks given to another assistant since Talk was pressed, see FollowUp. Empty after Stop, so nothing is looked at again by itself then.
    var followIDs=Set<Int>(), followLook = -100.0, followWhy=""
    var ownerAt=ProcessInfo.processInfo.systemUptime, awayHold=false, awayBack:(id:Int,at:Double)?, awayIDs=[Int](), awayHands:(presses:UInt32,moves:UInt32)?, awayLook = -100.0, awayWhy="", awayStay:NSObjectProtocol?, guesses=Set<UInt64>(), guessLevels=[UInt64:(db:Double,words:Int)](), guessed:(db:Double,words:Int)?, briefs=Set<UInt64>(), ideas=Ideas()
    var waitingSince=[UInt64:Double](), wasOnline=false, wentOff=0.0, lostTold=false
    lazy var historyWindow=HistoryWindow(history)
    lazy var dive:DiveMenu={ var h=menuHost(); h.standing={ [weak self] in guard let self else { return }; show(book.overview(),long:true) }; h.forgetLevel={ [weak self] in guard let self else { return }; VoiceMemory.forget(); levelBefore=nil; learned=OwnLevel(); show("Forgotten. riftdrive learns again how loud you are from your next requests.") }; h.updates={ [weak self] in self?.menu.openUpdates() }; return DiveMenu(h) }()
    lazy var setup=SetupWindow(guide:guide,host:setupHost())
    let send=NSButton(), unsure=NSButton(), yes=CardButton(), no=CardButton(), entry=NSTextField(), mode=NSPopUpButton()
    let transcript=NSTextField(wrappingLabelWithString:""), cardText=NSTextField(wrappingLabelWithString:""), cardWarn=NSTextField(wrappingLabelWithString:"")
    lazy var face=DiveSurface(entry:entry,mode:mode,send:send,transcript:transcript,unsure:unsure,cardText:cardText,cardWarn:cardWarn,yes:yes,no:no)

    func applicationDidFinishLaunching(_ n:Notification) {
        for (b,t,a) in [(send,"Send",#selector(typed)),(unsure,"Add unsure",#selector(useUnsure)),(yes,"Do it",#selector(yesPressed)),(no,"Skip",#selector(noPressed))] { b.title=t; b.target=self; b.action=a }
        mode.addItems(withTitles:["Chat only","Use this Mac · ask before each step","Use this Mac · go, no questions before steps"])
        // v2: Go became the default in build 26, so a choice saved by build 25 is not carried over.
        if let on=UserDefaults.standard.object(forKey:"handsFree") as? Bool { handsFree=on }   // the owner's last choice. Without one it is on, as before
        if let m=UserDefaults.standard.object(forKey:"mode.v2") as? Int, let kept=Agent.Mode(rawValue:m) { modeChosen=true; mode.selectItem(at:m); agent.mode=kept }   // the owner's last choice
        followAccess(); mode.target=self; mode.action=#selector(modePicked)
        entry.placeholderString="Ask, or say what to do"; entry.target=self; entry.action=#selector(typed); (entry.cell as? NSTextFieldCell)?.sendsActionOnEndEditing=false
        face.stop={ [weak self] in self?.cancel() }
        face.press={ [weak self] in self?.act() }; face.menu={ [weak self] in self?.dive.make() ?? NSMenu() }; face.connect={ [weak self] in self?.connectPressed() }
        face.reveal={ [weak self] in if let f=self?.screen.file { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
        guide.confirmDownload={ [weak self] in
            guard let self, !self.isLive else { return false }   // a modal alert must never cover Stop
            return PermissionGuide.askDownload()
        }
        // Counts only presses delivered to riftdrive itself, so using its own buttons is not mistaken for a takeover.
        // A click made by another program is not in the hardware counter, so it must not be taken off it either.
        presses=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] e in
            let real=(e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0)==0
            let at=e.timestamp
            MainActor.assumeIsolated {
                guard let self else { return }
                if real { self.agent.ownPresses = self.agent.ownPresses &+ 1; if e.type == .keyDown { self.agent.ownKeyAt=self.now } }
                if self.entry.stringValue.isEmpty { self.typedAt=at }   // the first key of whatever is typed next
            }
            return e
        }
        // Which other program is moving the mouse or typing. Only its number and the time are kept, never what was typed.
        others=NSEvent.addGlobalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.mouseMoved,.leftMouseDragged]) { [weak self] e in
            guard let g=e.cgEvent, g.getIntegerValueField(.eventSourceUserData) != Hands.mark else { return }
            let from=pid_t(truncatingIfNeeded:g.getIntegerValueField(.eventSourceUnixProcessID)); guard from>0, from != getpid() else { return }
            MainActor.assumeIsolated { if let self { self.intruder=(from,self.now) } }
        }
        agent.intruder={ [weak self] in
            guard let self, let (pid,at)=self.intruder, self.now-at<2, let app=NSRunningApplication(processIdentifier:pid) else { return nil }
            return app.localizedName
        }
        Grip.onCut={ Diary.note("action",$0) }
        _ = SetupWindow.axAtOpen   // read before anything can change it
        let b=Bundle.main.infoDictionary, o=ProcessInfo.processInfo.operatingSystemVersion
        Diary.note("app","opened \(b?["CFBundleShortVersionString"] ?? "?") (\(b?["CFBundleVersion"] ?? "?")), macOS \(o.majorVersion).\(o.minorVersion).\(o.patchVersion)")
        agent.licensed={ true }   // no product license is needed
        wireAgent()
        face.around={ [weak self] in self?.around() ?? ([],[],[]) }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(slept),name:NSWorkspace.willSleepNotification,object:nil)
        screen.onChange={ [weak self] in self?.screenChanged() }
        menu.setup={ [weak self] in self?.setup.show(.list) }; menu.install(); if let bar=NSApp.mainMenu { dive.attach(to:bar,at:1) }
        LocalQueue.seal({ Vault.shared.seal($0,"queue.bin") },openWith:{ Vault.shared.open($0,"queue.bin") })
        keys.start(); queue.load(); history.load(); book.load(); mind.load(); learner.start(); restoreBrain(); link.start(); paint("")
        if UserDefaults.standard.object(forKey:"queue.keep")==nil, queue.fault==nil { if queue.keep(true)==nil { UserDefaults.standard.set(true,forKey:"queue.keep") } }   // unsent questions survive a quit, with the conversations
        shelve()   // from an earlier run: moved to Conversations, never sent
        for fault in [queue.fault,book.fault,mind.fault] { if let fault { show(fault) } }
        tick(); face.open(at:NSScreen.main?.visibleFrame); face.write(focus:false)
        RunLoop.main.add(Timer(timeInterval:0.1,target:self,selector:#selector(tick),userInfo:nil,repeats:true),forMode:.common)
        if !setup.saved.finished { setup.show() }
        else if let j=book.recoverable(), !(Away.on && j.state != .stopped) { recover=j.id }   // one question on screen; nothing runs before the click
        menu.notice.showIfNew()   // last, so it is on top. Comes back at each start until “I Understand” is pressed; it blocks nothing
    }
    func applicationShouldHandleReopen(_ s:NSApplication,hasVisibleWindows f:Bool) -> Bool { face.open(at:nil); face.write(focus:true); return true }
    /// `reply`: an ordinary answer, which goes away by itself after it could be read. Everything else keeps its place as before.
    func show(_ text:String,by:String="",long:Bool=true,reply:Bool=false) { shownAt=now; shownText=text; replying=reply; face.say(text,by:by,long:long); toneAt = -9; followTone() }   // in the right color at once, not a second later

    // MARK: one button
    var isLive:Bool { renewing || [.checking,.starting,.listening].contains(phase) || agent.busy || remoteBusy || screen.busy }
    /// A quiet look back is not work the owner waits for. It gives way to anything else.
    var remoteBusy:Bool { !learner.busy && (client.busy || gpt.busy || own.busy || grok.busy || keyBox.values.contains { $0.busy }) }
    lazy var learner=Learner(mind:mind,book:book)
    var assistantNow:String { keyed?.name ?? planName }
    var planName:String { useGrok ? "Grok" : useOwn ? "Your model" : useGPT ? "ChatGPT" : "Claude" }
    func wireLearner() {
        learner.on={ [weak self] in guard let self else { return false }; return !UserDefaults.standard.bool(forKey:"learn.off") && self.connected && self.planOK && self.link.online && !self.quitting }
        learner.sharing={ [weak self] in self?.agent.shareMemories }
        learner.cancel={ [weak self] in self?.client.cancel(); self?.gpt.cancel(); self?.own.cancel(); self?.grok.cancel(); self?.keyBox.values.forEach { $0.cancel() } }
        learner.told={ [weak self] l in
            guard let self else { return }
            let line=l.joined(separator:"\n")+"\nSay “forget that” to undo, or see Memory in the menu."
            self.show(self.shownText.isEmpty ? line : self.shownText+"\n\n"+line,by:self.shownText.isEmpty ? "" : self.modelUsed ?? "",reply:self.shownText.isEmpty || self.replying)
        }
        // The same assistant that heard the requests. Counted for the task they belong to.
        learner.ask={ [weak self] prompt,system,job,done in
            guard let self else { return done(nil) }; let by=self.assistantNow
            @MainActor func end(_ t:String?,_ u:Used?) { if t != nil { book.meter(by,u,job:job) }; done(t) }
            if let k=self.keyed { k.ask(prompt,system:system) { [weak k] t,_,_ in end(t,k?.lastUsed) }; return }
            switch by {
            case "Grok": self.grok.ask(prompt,system:system) { [weak self] t,_,_ in end(t,self?.grok.lastUsed) }
            case "Your model": self.own.ask(prompt,system:system) { [weak self] t,_,_ in end(t,self?.own.lastUsed) }
            case "ChatGPT": self.gpt.ask(prompt,system:system) { [weak self] t,_,_ in end(t,self?.gpt.lastUsed) }
            default: self.client.ask(prompt,system:system,model:self.model.isEmpty ? nil : self.model) { [weak self] t,_,_ in MainActor.assumeIsolated { end(t,self?.client.lastUsage.map { Used.cli($0,model:$0["model"] as? String ?? "") }) } }
            }
        }
    }
    enum Brain:String { case claude, chatgpt, own, grok, claudeKey, openaiKey }
    /// The owner's own API keys, beside the sign-ins. Each goes only to its own company.
    let keyBox:[KeyMaker:KeyClient]=[.anthropic:KeyClient(.anthropic),.openai:KeyClient(.openai)]
    var keyed:KeyClient? { brain == .claudeKey ? keyBox[.anthropic] : brain == .openaiKey ? keyBox[.openai] : nil }
    static func brain(_ m:KeyMaker) -> Brain { m == .anthropic ? .claudeKey : .openaiKey }
    var keyWindows:[KeyMaker:KeyWindow]=[:]
    func keyWindow(_ m:KeyMaker) -> KeyWindow {
        if let w=keyWindows[m] { return w }
        let w=KeyWindow(keyBox[m]!,use:{ [unowned self] in useKey(m) },removed:{ [unowned self] in UserDefaults.standard.removeObject(forKey:"plan.api."+m.rawValue); if brain == Self.brain(m) { cancel(); use(.claude) } })
        keyWindows[m]=w; return w
    }
    /// Pressing Use This Key in the window that names the price is the owner's yes. It is not asked a second time.
    func useKey(_ m:KeyMaker) {
        guard keyBox[m]?.connected == true else { keyWindow(m).show(); return }
        UserDefaults.standard.set(true,forKey:"plan.api."+m.rawValue); use(Self.brain(m)); if brain == Self.brain(m) { planOK=true }
    }
    /// The assistant chosen last comes back after a restart, if it is still connected. Nothing is sent.
    func restoreBrain() {
        guard let b=UserDefaults.standard.string(forKey:"brain").flatMap(Brain.init), b != .claude else { return }
        let was=brain; brain=b; guard connected, planKept else { brain=was; return }
        planOK=true; agent.assistant=label(b)
    }
    func label(_ b:Brain) -> String { b == .grok ? "Grok" : b == .own ? own.name : b == .chatgpt ? "ChatGPT" : b == .claudeKey ? KeyMaker.anthropic.name : b == .openaiKey ? KeyMaker.openai.name : "Claude" }
    var useGPT:Bool { brain == .chatgpt }
    var useOwn:Bool { brain == .own }
    var useGrok:Bool { brain == .grok }
    let grok=GrokClient(), readView=ReadView()
    var recover:Int? { didSet { if recover != oldValue { shownAsk=nil } } }
    var lastReplyAt = -1000.0, handCheck:(until:Double,start:UInt32,from:NSPoint)?
    let own=OwnClient()
    /// Each step on the bar, and what the assistant says along with its steps. Off: the screen holds only answers, questions and results.
    var showSteps:Bool { UserDefaults.standard.bool(forKey:"steps.show") }
    var stricter:Bool { UserDefaults.standard.object(forKey:"stricter") as? Bool ?? false }   // off: it stops most TV mistakes, but misses about twice as many real requests
    lazy var ownWindow=OwnWindow(own,use:{ [unowned self] in if brain == .own { book.leave(); agent.forget(); planOK=planKept; agent.assistant=own.name } else { use(.own) } },removed:{ [unowned self] in if brain == .own { cancel(); use(.claude) }; show("Your own model was removed.") })
    var connected:Bool { if let k=keyed { return k.connected }; return useGrok ? grok.connected : useOwn ? own.connected : useGPT ? gpt.connected : client.connected }
    /// The model named by the provider in its newest reply. Never a guess.
    var modelUsed:String? { if let k=keyed { return k.lastModel }; return useGrok ? grok.lastModel : useOwn ? own.lastModel : useGPT ? gpt.lastModel : client.lastModel }
    func act() {
        if isLive { cancel(); return }
        guard phase == .idle, !quitting, now>=settleUntil else { return }   // Stop must not turn into Talk under a click
        talk()
    }
    /// Claude Code takes a moment to start, so it is started before the next request. It gets nothing until then.
    func warmUp() {
        guard brain == .claude, planOK, !quitting, client.connected else { return }
        client.prepare(agent.usual,model:model.isEmpty ? nil : model)
    }
    @objc func cancel() {
        renewing=false
        let by=stopBy; stopBy="Stop button, shortcut or menu"
        holdAway()
        if isLive { Diary.note("stop",by); history.add(.stop,.stopped,"Stop pressed, spoken, or Mac going to sleep"); outcome="Stopped" }
        ideas.end()   // Stop ends thinking aloud too. Notes from before Stop came back as a brief after the next Talk.
        reset(); halt("")
    }
    /// The Mac goes to sleep or riftdrive is quit: the task in hand stays open instead of counting as stopped by the owner.
    func leaveOpen(_ why:String) { guard agent.busy, !agent.local else { return }; let away=agent.away; agent.standBack(why); if away { awayEnded() } }
    @objc func slept() { leaveOpen("The Mac went to sleep."); stopBy="Mac going to sleep"; cancel() }
    /// Said, not pressed. Ends the work exactly like the button, but the microphone stays on unless the words were about the microphone.
    func spokenStop(_ text:String) {
        clearHeard()
        guard !Turns.mutes(text) else { stopBy="spoken: work and microphone"; cancel(); return }
        let on=agent.busy || remoteBusy || screen.busy || agent.card != nil || planCard || backCard
        holdAway()
        if on { Diary.note("stop","spoken: work ended, microphone stays on"); history.add(.stop,.stopped,"Stop spoken. The microphone stayed on"); outcome="Stopped"; stoppedAt=now }
        reset()
        if on { paint("stopped. Still listening") } else if now-stoppedAt>4 { paint("nothing is running. Say “stop listening” to turn the microphone off") }
    }
    func hotKey(_ job:HotKeyJob) {
        switch job {
        case .stop: cancel()
        case .show: face.open(at:nil); face.write(focus:true)
        case .talk: if !isLive, phase == .idle, !quitting { talk() }   // never approves, accepts a prompt or sends
        }
    }
    // Everything except the microphone. Typed text, tasks and the connection survive; waiting questions need review again.
    // Order matters: input first, then pictures, then the queue records a possible send, then the child process ends.
    func reset() {
        learner.wake(); agent.stop(); if awayStay != nil { awayEnded() }; screen.stop(); queue.hold("Stopped"); client.cancel(); gpt.cancel(); own.cancel(); grok.cancel(); keyBox.values.forEach { $0.cancel() }; turns.interrupt(); menu.cancel(); setup.stopped()
        if [.checking,.signingIn].contains(claude.state) { claude=ClaudeFacts(message:"Stopped."); if connecting { show("Stopped. Claude is not connected.") } }
        connecting=false; needsResume=false; backCard=false; planCard=false; shownAsk=nil; askPlan=false; retry=nil
    }

    // MARK: assistant
    /// Connect in the panel does the check itself and answers in the panel. It sends no question.
    func connectPressed() {
        guard !quitting else { return }
        if let k=keyed { keyWindow(k.maker).show(); return }
        if useGrok { setUpGrok(); return }
        if useOwn { ownWindow.show(); return }
        if useGPT { connectGPT(); return }
        guard !agent.busy, !remoteBusy else { show("Press Stop first, then Connect."); return }
        switch claude.state {
        case .checking,.signingIn,.ready: return
        case .missing: setup.show(.claude)   // that page can also choose the file
        case .signedOut: connecting=true; show("Claude Code is opening your browser. Finish signing in there. If nothing opens within a minute, press Stop, open Terminal, run claude and use /login."); connect(claudePath,true)
        case .notChecked,.blocked: connecting=true; show("Looking for Claude Code and asking whether you are signed in. No question is sent."); connect(claudePath,false)
        }
    }
    func connect(_ path:String,_ signIn:Bool) {
        guard !quitting, !remoteBusy, !agent.busy else { claude.message="Press Stop first."; return }
        claudePath=path; planOK=false; claude=ClaudeFacts(state:signIn ? .signingIn : .checking,message:signIn ? "If no browser opens within a minute, press Stop, open Terminal, run claude and use /login. Then press Check Again." : "")
        client.connect(path,signIn:signIn) { [weak self] state,message in
            MainActor.assumeIsolated {
                guard let self else { return }
                let s:ClaudeFacts.State
                switch state { case .ready: s = .ready; case .signedOut: s = .signedOut; case .missing: s = .missing; case .blocked: s = .blocked; @unknown default: s = .blocked }
                self.claude=ClaudeFacts(state:s,message:message)
                if s == .ready, self.brain == .claude { self.planOK=self.planKept }   // answered once, until Disconnect
                Diary.note("connect","Claude \(s)",bad:s != .ready); self.history.add(.connection,s == .ready ? .done : .refused,s == .ready ? "Claude connected" : "Claude not connected"); self.setup.changed()
                // Success needs no notice: the Connect button goes away and the menu says Connected.
                if s == .ready { if self.connecting { self.show("") } } else if self.connecting || !self.setup.visible { self.show(message) }
                if s == .ready && self.entry.stringValue.isEmpty { self.face.doneWriting() }   // typing is in the menu
                self.connecting=false
            }
        }
    }
    /// ChatGPT sits beside Claude. Choosing one never signs the other out.
    func use(_ b:Brain) {
        guard !agent.busy, !remoteBusy else { show("Press Stop first."); return }
        guard brain != b else { return }
        // Notes made for one company are not passed to the other.
        brain=b; planOK=connected && planKept; planCard=false; askPlan=false; agent.assistant=label(b); UserDefaults.standard.set(b.rawValue,forKey:"brain"); book.leave(); agent.forget(); outcome=""
        queue.hold("You changed assistants")
    }
    /// Three steps, each only after a click: find the program, approve who signed it, sign in on xAI's page.
    func setUpGrok() {
        guard !quitting, !agent.busy, !remoteBusy else { show("Press Stop first."); return }
        guard grok.path != nil else {
            let a=NSAlert(); a.messageText="Grok needs Grok Build"; a.informativeText="That is xAI's own program. Install it yourself from xAI's page, then come back here. riftdrive does not download it.\n\nYou sign in on xAI's page, also with an X account. xAI lists Grok Build as limited on the free plan and included from Plus. An older X Premium plan is a different plan, so xAI decides at the first request."; a.addButton(withTitle:"Open xAI's Page"); a.addButton(withTitle:"Cancel")
            if a.runModal() == .alertFirstButtonReturn, let u=URL(string:GrokRules.page) { NSWorkspace.shared.open(u) }
            return
        }
        guard let who=grok.who() else { show("The Grok program on this Mac is not signed with an Apple Developer ID, or was changed. riftdrive will not run it."); return }
        if grok.trusted != who.team {
            let a=NSAlert(); a.messageText="Use the Grok program signed by “\(who.name)”?"; a.informativeText="Team \(who.team). Go on only if that is xAI or its parent company.\n\nYour words, this task's notes, what riftdrive remembers about you and the text of apps you allow go through it to xAI. \(Sharing.words)\n\nGrok Build keeps its own copy of each request on this Mac, in the folder .grok, and its settings decide what xAI may keep."; a.addButton(withTitle:"Cancel"); a.addButton(withTitle:"Use It")
            guard a.runModal() == .alertSecondButtonReturn else { return }
            grok.trusted=who.team
        }
        if grok.state == .ready { use(.grok); show("Grok is chosen. Whether xAI accepts this account shows with the first answer."); return }
        show("Grok Build is opening your browser. Sign in there, also with X if your account is linked. Press Stop to give up.")
        grok.signIn { [weak self] why in guard let self else { return }; Diary.note("connect","Grok sign-in \(why == nil ? "finished" : "not finished")",bad:why != nil); if let why { self.show(why) } else { self.use(.grok); self.show("Signed in. Grok is chosen.") } }
    }
    private var planKey:String { if let k=keyed { return "plan.api."+k.maker.rawValue }; return useGrok ? "plan.grok" : useOwn ? "plan.own."+own.record.address : useGPT ? "plan.chatgpt" : "plan.claude" }
    var planKept:Bool { get { UserDefaults.standard.bool(forKey:planKey) } set { UserDefaults.standard.set(newValue,forKey:planKey) } }
    var gptFacts:GPTFacts {
        let s:GPTFacts.State; switch gpt.state { case .off: s = .off; case .signingIn: s = .signingIn; case .ready: s = .ready; case .noPlan: s = .noPlan }
        return GPTFacts(state:s,email:gpt.email,message:gpt.message,inUse:useGPT)
    }
    func gptAct(_ a:SetupPage.Action) {
        switch a {
        case .gptIn: connectGPT()
        case .gptStop: gpt.cancel()
        case .gptOut: signOutGPT()
        case .gptUse: use(.chatgpt)
        case .claudeKey: keyWindow(.anthropic).show()
        case .gptKey: keyWindow(.openai).show()
        default: break
        }
    }
    func signOutGPT() {
        if agent.busy { cancel() }
        if brain == .chatgpt { use(.claude) }; UserDefaults.standard.removeObject(forKey:"plan.chatgpt"); gpt.signOut { [weak self] in self?.show($0); self?.setup.changed() }
    }
    /// Pressed on the Setup page that explains it, so no second question here. The microphone is turned off first.
    func connectGPT() {
        guard !quitting else { return }
        if agent.busy || remoteBusy { show("Press Stop first, then connect ChatGPT."); return }
        if phase != .idle { gptNext=true; cancel(); return }
        show("Finish in your browser. Stop cancels.")
        gpt.signIn { [weak self] ok,text in
            guard let self else { return }
            Diary.note("connect","ChatGPT "+(ok ? "signed in" : "not connected: "+text),bad:!ok); self.history.add(.connection,ok ? .done : .refused,ok ? "ChatGPT signed in" : "ChatGPT not connected"); self.setup.changed()
            self.show(text); if ok { self.use(.chatgpt) }
        }
    }
    func setupHost() -> SetupHost {
        SetupHost(claude:{ [unowned self] in claude }, connect:{ [unowned self] in connect($0,$1) }, stopClaude:{ [unowned self] in client.cancel(); claude=ClaudeFacts(message:"Stopped.") },
            disconnect:{ [unowned self] in if agent.busy { agent.stop(); queue.hold("Disconnected") }; client.disconnect(); UserDefaults.standard.removeObject(forKey:"plan.claude"); if brain == .claude { planOK=false }; claude=ClaudeFacts(message:"Disconnected here. To sign out of Claude itself, use /logout in Claude Code."); history.add(.connection,.done,"Disconnected here") },
            tryScreen:{ [unowned self] in screen.choose(.observe,$0) }, sample:{ [unowned self] in ScreenSample(busy:screen.busy,capturing:screen.capturing,picture:screen.snapshot() != nil,status:screen.status) },
            endTry:{ [unowned self] in screen.stop() }, stopKeys:{ [unowned self] in keys.faults[.stop]==nil ? keys.chords[.stop]?.text : nil }, shortcuts:{ [unowned self] in menu.openShortcuts() }, gpt:{ [unowned self] in gptFacts }, gptAct:{ [unowned self] in gptAct($0) },  closed:{})
    }

    // MARK: requests
    @objc func typed() {
        guard !quitting, !(entryVoice && now-filledAt<0.7) else { return }   // a spoken draft just appeared; let it be read
        let q=entry.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if submit(q,voice:entryVoice) { entry.stringValue=""; entryVoice=false }
    }
    /// "Pause for a minute", "go on". riftdrive does it itself, at once. True when the words were that.
    func pause(_ q:String) -> Bool {
        guard agent.card == nil, let r=Rest.parse(q,resting:agent.resting,working:agent.busy || !followIDs.isEmpty) else { return false }
        switch r { case .on(let s): agent.rest(s); show(Rest.words(s)); case .off: agent.unrest(); show(agent.busy ? "Going on." : "Ready.") }
        return true
    }
    /// False when the words were not taken, so they stay where they were.
    func submit(_ q:String,voice spoken:Bool) -> Bool {
        if let said=Mind.command(q,routine:{ mind.routine($0) != nil },task:{ book.named($0) != nil }) {
            // Remembering and forgetting work during a task too. They used to become a correction and were lost.
            switch said { case .remember,.forget,.unlearn,.list,.tasks: return memory(said); default: if !agent.busy { return memory(said,from:spoken ? heardFrom : typedAt,by:spoken ? .voice : .typed) } }
        }
        // Typed into riftdrive's own box, so it is the owner's hand, like the button.
        if !spoken, let w=agent.waitingStep {
            let said=Turns.answer(Turns.words(q)), ok=Turns.echoes(q,step:w.words) || said == .yes
            if ok || said == .no { if !decide(ok,from:typedAt,by:.typed) { show(Self.tooEarly) }; return true }
        }
        if pause(q) { return true }
        if agent.correct(q,first:quick(q)) { show("Noted. riftdrive will use that before the next step."); return true }
        // New words replace a paused task instead of waiting behind it. Its unsent request goes back for review.
        if !agent.busy, case .paused = agent.card { if retry != nil { queue.hold("Set aside for a newer request"); shelve(); retry=nil }; agent.dismiss() }
        let busy=agent.busy   // still busy means the owner's own command, which reads no corrections
        if agent.mode != .chat, let steps=Reply.local(q,installed:{ Agent.app($0) != nil }) {
            if busy { show("Still doing your last command. Press Send again when it finishes."); return false }
            retry=nil; agent.run(steps,said:q); return true
        }
        if Secrets.found(q) { show("That looks like it contains a password, key or card number, so it was not sent or saved."); return false }
        // A refused question used to stay in front and block every later one until a restart. Now the newest goes, the old one waits for review.
        if queue.paused, link.online, !agent.busy, !remoteBusy {
            let n=queue.setAside(); retry=nil
            if n>0 { Diary.note("task","\(n) earlier question(s) set aside for a newer one"); shelve() }
        }
        if let issue=queue.add(q,voice:spoken,approve:true) { show(issue); return false }
        if let k=queue.items.last?.key { waitingSince[k]=now; if spoken && overheard { doubts.insert(k); if likely { likelies.insert(k) } } }
        if let id=recover { recover=nil; book.offered(id) }   // a new request answers the question
        outcome=""; agent.dismiss()
        if queue.items.filter({ $0.state == .ready || $0.state == .sending }).count==1 { queue.resume(); if link.online { needsResume=false } }
        pump()
        // After a start Claude Code is only asked whether it is still signed in, as the owner already chose. No sign-in starts by itself.
        if !connected, brain == .claude, claude.state == .notChecked, planKept, link.online { connect(claudePath,false); return true }
        if busy { show("Noted. I will ask that after this command.") }
        else if !agent.busy && !planCard {
            show(connected ? "Waiting: "+queueStatus() : "Press Connect first. Your question waits until then.\nWith “Use this Mac” selected, these work without an assistant: open Notes, close Notes, click Save, type hello, press cmd+s, scroll down, menu File > New.") }
        return true
    }
    /// Handled on this Mac. Nothing here goes to an assistant, except a routine or a task the owner starts.
    /// `from`: when typing or saying these words began. “Keep going” answers a paused task, so it has to be meant for that question too.
    func memory(_ said:Mind.Said,from:Double?=nil,by:Approval.By = .typed) -> Bool {
        switch said {
        case .remember(let t): show(mind.remember(t,from:"You said") ?? "I will remember: \(t)\nSee it under Memory in the menu."+(agent.shareMemories ? "\nIt goes along with your requests to \(agent.assistant), unless you turn that off there." : "\nIt stays on this Mac: “Send Along With Requests” is off, so \(agent.assistant) will not know it."))
        case .forget(let t):
            let hits=mind.matching(t)
            if hits.count==1 { show(mind.forget(hits[0].id) ?? "Forgotten: \(hits[0].text)") } else { show(hits.isEmpty ? "Nothing I remember matches that." : "Several things match. Choose in the list."); mindWindow.show(.memories) }
        case .unlearn: if let s=mind.unlearn() { show(s) } else { show("Nothing was learned just now. Choose in the list what to forget."); mindWindow.show(.memories) }
        case .list: mindWindow.show(.memories)
        case .tasks: mindWindow.show(.tasks)
        case .learn(let name):
            let steps=book.requests
            show(mind.learn(name,steps) ?? "Learned “\(name)”, \(steps.count) step\(steps.count==1 ? "" : "s"). Say “run \(name)” to use it, or change it under Memory.")
        case .run(let name):
            guard let r=mind.routine(name) else { return false }
            let local=r.steps.map { Reply.local($0,installed:{ Agent.app($0) != nil }) }
            book.turn(); agent.forget()
            let flat=local.compactMap { $0 }.flatMap { $0 }
            // Opening things needs no assistant. Anything that presses or types is checked against the screen, one part at a time.
            if agent.mode != .chat, !local.contains(where:{ $0==nil }), !flat.contains(where:Agent.needsApp) { agent.run(flat,said:"Routine “\(r.name)”"); return true }
            return submit("Do the routine “\(r.name)”, in this order. Check the screen after each part, and stop if something does not match.\n"+r.steps.enumerated().map { "\($0.offset+1). \($0.element)" }.joined(separator:"\n"),voice:false)
        case .resume(let name):
            if name==nil, let card=agent.card, case .paused=card { if !decide(true,from:from,by:by) { show(Self.tooEarly) }; return true }
            // "Go on" with nothing left open means the last answer: what it offered, or the next part.
            if name==nil, let j=book.job, j.state == .done, book.openErrand==nil, j.notes.contains(where:{ $0.who == .claude }) { return submit("Go on from your last answer: do what you offered there, or the next part of what I asked for.",voice:false) }
            guard let j=name.map({ book.named($0) }) ?? (book.job.map { $0.state != .done } == true ? book.job : book.unfinished) else { show(name==nil ? "No unfinished task was found." : "No task matches that. Choose one in the list."); mindWindow.show(.tasks); return true }
            if book.current != j.id { agent.forget(); book.open(j.id) }
            let shaky=j.notes.suffix(3).contains { $0.trust == .unsure } || j.state == .unsure
            show("Back to: \(j.title)")
            // The last thing may have half happened. It is checked, never repeated.
            return submit("Continue "+(book.openErrand.map { "task \($0.id)" } ?? "the task “\(j.title)”")+". First look at what is already done."+(shaky ? " The last action or request was not confirmed: do not repeat it. If you cannot tell whether it happened, ask me." : ""),voice:false)
        }
        return true
    }
    /// Every second. A picture the owner is already sharing says what is behind. Without one it is not known, and then the words are white on dark:
    /// macOS's own light or dark setting says nothing about the app behind, and black words on a dark page could not be read.
    func followTone() {
        guard now-toneAt > 1 else { return }; toneAt=now
        let want=UserDefaults.standard.integer(forKey:Tone.key)   // 0 automatic, 1 white words, 2 black words
        let back=UserDefaults.standard.integer(forKey:"replyBack"), look=NSWorkspace.shared, solid=look.accessibilityDisplayShouldReduceTransparency || look.accessibilityDisplayShouldIncreaseContrast
        let top=NSScreen.screens.first?.frame.maxY ?? 0, shot=screen.snapshot(), box=face.bubble.panel.frame
        func flat(_ r:NSRect) -> CGRect { CGRect(x:r.minX,y:top-r.maxY,width:r.width,height:r.height) }
        func seen(_ r:NSRect) -> Double? { guard let shot, let area=shot.area else { return nil }; return Tone.share(shot.image,area:area,around:flat(r)) }
        let bright=want>0 ? nil : seen(face.shown), was=face.tone; face.tone=Tone.decide(want,seen:bright,now:was)
        if face.tone != was { Diary.note("look","\(face.tone), "+(want>0 ? "chosen in the menu" : bright.map { "Watch shows \(Int($0*100))% bright behind the bar" } ?? "what is behind is not known")) }
        // The other windows and the menus look like the bar. Before, they followed macOS and stayed white beside a dark bar.
        if NSApp.appearance?.name != face.tone.look?.name { NSApp.appearance=face.tone.look }
        if ReplyPanel.papers(tone:want,back:back) { face.bubble.paper(); return }
        guard face.bubble.shown else { face.bubble.paint(face.tone,bare:false); return }
        // Measured in a band around the reply, because riftdrive's own words must not count.
        let ring=[NSRect(x:box.minX,y:box.maxY,width:box.width,height:22),NSRect(x:box.minX,y:box.minY-22,width:box.width,height:22)]
        var plain:Tone?; if let shot, let area=shot.area { let all=ring.map { Tone.plain(shot.image,area:area,behind:flat($0)) }; if let a=all[0], a==all[1], !around().busy.contains(where:{ $0.intersects(box) }) { plain=a } }
        if want>0, let p=plain, p != face.tone { plain=nil }       // the owner chose the other color: it needs a panel here
        let there=want>0 ? nil : seen(box), r=ReplyPanel.choose(back,plain:plain,usual:Tone.decide(want,seen:there,now:face.bubble.tone),solid:solid)
        face.bubble.paint(r.tone,bare:r.bare,edge:plain==nil)
    }
    /// "Open WhatsApp" said as a correction: that part needs no assistant.
    func quick(_ q:String) -> Step? {
        guard agent.mode != .chat, let s=Reply.local(q,installed:{ Agent.app($0) != nil }), s.count==1, case .openApp=s[0] else { return nil }
        return s[0]
    }
    func queueStatus() -> String { !link.online ? "waiting for the internet" : !connected ? "waiting for Connect" : !planOK ? "waiting for your answer about plan use" : "waiting for the request before it" }
    func shelve() {
        let gone=Shelf.move(queue,book); if let r=retry, gone.contains(r) { retry=nil }
        if !gone.isEmpty { Diary.note("task","\(gone.count) unsent or unanswered question(s) moved to Conversations") }
    }
    // The only path from the queue to Claude. One approved request at a time.
    func pump() {
        if learner.busy, queue.items.contains(where:{ $0.state == .ready }) { learner.wake() }
        guard !quitting, !needsResume, !backCard, !agent.busy, !remoteBusy, agent.card==nil else { planCard=false; return }
        guard planOK else { planCard = connected && link.online && (askPlan || (!queue.paused && queue.items.contains { $0.state == .ready })); return }
        guard let item=queue.claim(online:link.online,connected:connected,billing:true) else { return }
        if book.job==nil { book.begin(item.text) }
        guessed=guessLevels.removeValue(forKey:item.key); guessLevels=guessLevels.filter { k,_ in queue.items.contains { $0.key==k } }
        let guess=guesses.remove(item.key) != nil, brief=briefs.remove(item.key) != nil
        if !guess && !brief { show(""); ownerAt=now; awayHold=false }; retry=nil   // what the owner may be reading stays, until it is known that the words were for riftdrive
        let shaky=doubts.remove(item.key) != nil, taken=likelies.remove(item.key) != nil; if shaky { learner.doubt(item.text) }
        agent.start(item.text,doubt:shaky,likely:taken,light:guess || brief,idea:brief) { [weak self] result,reason in
            guard let self else { return }
            self.queue.resolve(item,outcome:result,reason:reason)
            guard result == .notSent else { return }
            self.retry=item.key
            if let n=self.book.job?.notes.last(where:{ $0.who == .you && $0.text==item.text }) { self.book.deleteNote(n.id) }   // it goes out again as a new request
        }
    }
    /// What a reply should stay clear of: riftdrive's own controls first, then where the work is.
    func around() -> (hard:[NSRect],soft:[Place.Avoid],busy:[NSRect]) {
        let top=NSScreen.screens.first?.frame.maxY ?? 0, m=NSEvent.mouseLocation
        func flip(_ r:CGRect) -> NSRect { NSRect(x:r.minX,y:top-r.maxY,width:r.width,height:r.height) }
        let hard=NSApp.windows.filter { $0.isVisible && $0 !== face.bubble.panel && $0 !== face.panel && $0.frame.width>30 && $0.level != .screenSaver }.map(\.frame)
        var soft=agent.spots.map { Place.Avoid(rect:$0.insetBy(dx:-40,dy:-40),weight:4) }+[Place.Avoid(rect:NSRect(x:m.x-70,y:m.y-70,width:140,height:140),weight:1.5)]
        if let app=agent.target {
            if let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]],
               let w=list.first(where:{ ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init)==app.processIdentifier && ($0[kCGWindowLayer as String] as? Int)==0 }),
               let d=w[kCGWindowBounds as String] as? NSDictionary, let r=CGRect(dictionaryRepresentation:d) { soft.append(Place.Avoid(rect:flip(r),weight:0.5)) }
            // The field being typed in. Asked only where macOS already allows it, so this never causes a question.
            if Hands.trusted(app.bundleIdentifier ?? "") {
                let e=AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(e,0.1)
                if let f=AX.part(AX.get(e,kAXFocusedUIElementAttribute)), let r=AX.frame(f), r.height<600 { soft.append(Place.Avoid(rect:flip(r).insetBy(dx:-10,dy:-10),weight:3)) }
            }
        }
        // The words and controls of the screen read last, while that app is still the one in use.
        var busy=[NSRect](); if let s=agent.newest, s.bundle==agent.target?.bundleIdentifier, now-s.at<30 { busy=Busy.areas(s).map(flip) }
        return (hard,soft,busy)
    }
    func wireAgent() {
        book.asker={ [weak self] in self?.assistantNow ?? "" }
        agent.memories={ [weak self] in guard let self else { return "" }; return self.mind.shared(for:$0,around:self.book.lately) }
        wireLearner()
        book.onFault={ [weak self] why in Diary.note("memory",why == nil ? "saving works again" : "a save failed, trying again",bad:why != nil); self?.show(why.map { "Not saved: \($0) Trying again by itself." } ?? "Saving works again. Nothing was lost.") }
        // The assistant was only asked whether a sentence was meant for it, and it was: the owner's loudness is learned from it, and his words no longer count
        // as others talking. Until 0.23.14 test 1 nothing was learned from it.
        agent.tookUp={ [weak self] in self?.turns.forMe() }
        agent.wasForMe={ [weak self] in
            guard let self, let g=self.guessed else { return }; self.guessed=nil
            self.nearby.took(g.words); self.learned.accepted(g.db,at:self.now); if let l=self.learned.worth { VoiceMemory.save(l,self.micCode) }
            Diary.note("voice","that sentence was for riftdrive, \(self.learned.levels(g.db))")
        }
        agent.notForMe={ [weak self] r in
            self?.guessed=nil
            guard let self else { return }
            self.turns.notMine(at:self.now)
            // Only asked about: nothing was learned from it, so nothing is taken back.
            if self.agent.light { self.nearby.heard(Turns.words(r).count,at:self.now); self.turns.talk(at:self.now,for:-1); self.turns.remember(r,at:self.now); if self.now-self.heldHintAt>=30 { self.paint(Turns.againHint); self.hintAt=self.now+4; self.heldHintAt=self.now }; return }
            // Somebody else was talking: their words count as that, their loudness is forgotten, and listening without the name does not start again.
            self.nearby.heard(Turns.words(r).count,at:self.now); self.learned.wrong(words:Turns.words(r).count,at:self.now); if self.learned.worth==nil { VoiceMemory.undo(to:self.levelBefore,self.micCode) }; self.turns.talk(at:self.now,for:-1)
            self.turns.remember(r,at:self.now); if self.now-self.heldHintAt>=30 { self.paint(Turns.againHint); self.hintAt=self.now+4; self.heldHintAt=self.now }
        }
        agent.onChange={ [weak self] in self?.paintFace() }
        agent.narrate=showSteps
        agent.handed={ [weak self] id in guard let self, id>0, self.phase == .listening else { return }; self.followIDs.insert(id) }
        // A plain answer is shown while it is still being written. The finished one replaces it.
        gpt.onText={ [weak self] t in guard let self, self.agent.streams, self.agent.busy, let s=Ask.partial(t) else { return }; self.show(s,by:self.modelUsed ?? "",long:Brief.wantsLong(self.agent.asked),reply:true) }
        agent.say={ [weak self] in
            if let a=self?.agent, a.light, $0.isEmpty { return }
            // Nobody is there to answer: no window for talking without the name, and no newer reply.
            if let self, self.agent.following, !$0.isEmpty { self.lastReply=$0; self.lastReplyAt=self.now }
            if let self, self.agent.away { self.show($0,by:self.modelUsed ?? "",long:false,reply:true); return }
            self?.lastSay=$0; if !$0.isEmpty { self?.lastReply=$0; self?.lastReplyAt=self?.now ?? 0 }; self?.show($0,by:self?.modelUsed ?? "",long:Brief.wantsLong(self?.agent.asked ?? ""),reply:true) }
        agent.needsSetup={ [weak self] in self?.setup.show(.act) }
        agent.menuUp={ [weak self] in self?.face.menuOpen ?? false }
        agent.ownMenu={ [weak self] in self?.dive.listed() ?? [] }; agent.useOwn={ [weak self] in self?.dive.use($0) ?? .stopped }
        agent.releaseKeyboard={ [weak self] in self?.face.letGo() }
        agent.picture={ [weak self] in self?.screen.snapshot().map { ($0.image,$0.area,$0.owner) } }
        agent.log={ [weak self] in
            self?.history.add($0,$1,$2,app:$3,seconds:$4)
            Diary.note("task","\($0.rawValue) \($1.rawValue): \($2)"+($4.map { String(format:" · %.1f s",$0) } ?? ""),bad:[.failed,.uncertain].contains($1))
        }
        agent.ask={ [weak self] prompt,system,done in
            guard let self else { return done(nil,"riftdrive is closing.",false) }
            self.latency.begin(at:self.now)
            // Counted for the task that asked, whatever happens to be open when the answer comes.
            let job=self.book.current, by=self.assistantNow, key=self.keyed, answer=done; if self.agent.away { Away.count() }
            let done:(String?,String?,Bool)->Void={ [weak self] text,issue,sent in
                if let self, let text { Diary.note("task","answer: \(text.count) letters"+(by=="ChatGPT" ? (self.gpt.lastFirst.map { String(format:", first words after %.1f s",$0) } ?? "") : by=="Claude" ? (self.client.lastWarm ? ", Claude Code was ready" : ", Claude Code had to start")+(self.client.lastModel.map { ", model "+$0.prefix(40) } ?? "") : "")) }
                if let self, sent || text != nil {
                    let u:Used? = key != nil ? key?.lastUsed : by=="Grok" ? self.grok.lastUsed : by=="Your model" ? self.own.lastUsed : by=="ChatGPT" ? self.gpt.lastUsed : (self.client.lastUsage).map { Used.cli($0,model:$0["model"] as? String ?? "") }
                    self.book.meter(by,u,job:job)
                }
                answer(text,issue,sent)
            }
            if let key {
                key.ask(prompt,system:system) { [weak self] text,issue,sent in
                    if let self { self.latency.end(at:self.now,ok:text != nil); if let t=key.lastTrace { Diary.note("connect","\(key.name) failed: \(t)",bad:true) } }
                    done(text,issue,sent)
                }
                return
            }
            if self.useGrok {
                self.grok.ask(prompt,system:system) { [weak self] text,issue,sent in
                    if let self { self.latency.end(at:self.now,ok:text != nil); if let t=self.grok.lastTrace { Diary.note("connect","Grok failed: \(t)",bad:true) }; if !self.grok.connected { self.planOK=false } }
                    done(text,issue,sent)
                }
                return
            }
            if self.useOwn {
                self.own.ask(prompt,system:system) { [weak self] text,issue,sent in
                    if let self { self.latency.end(at:self.now,ok:text != nil); if let t=self.own.lastTrace { Diary.note("connect","own model failed: \(t)",bad:true) } }
                    done(text,issue,sent)
                }
                return
            }
            if self.useGPT {
                self.gpt.ask(prompt,system:system) { [weak self] text,issue,sent in
                    let issue=issue.map { $0+(sent || self?.claude.state != .ready ? "" : "\nClaude is connected too. To go on with it, choose Use Claude in the round button’s menu, then ask again.") }
                    if let self { self.latency.end(at:self.now,ok:text != nil); if let t=self.gpt.lastTrace { Diary.note("connect","ChatGPT failed: \(t)",bad:true) }; if !self.gpt.connected { self.planOK=false } }
                    done(text,issue,sent)
                }
                return
            }
            self.client.ask(prompt,system:system,model:self.model.isEmpty ? nil : self.model) { [weak self] text,issue,sent in
                MainActor.assumeIsolated {
                    if let self {
                        self.latency.end(at:self.now,ok:text != nil)
                        if let t=self.client.lastTrace { Diary.note("connect","Claude Code failed: \(t)",bad:true) }
                        if !self.client.connected { self.planOK=false; self.claude=ClaudeFacts(state:self.client.needsSignIn ? .signedOut : .blocked,message:issue ?? "Connect again."); self.setup.changed() }
                    }
                    done(text,issue,sent); self?.warmUp()
                }
            }
        }
        agent.ended={ [weak self] how,text in
            guard let self else { return }
            if self.stalls>0 { Diary.note("app",String(format:"%d short stall(s) of the bar since the last task, longest %.2f s",self.stalls,self.stallMost),bad:self.stallMost>0.5); self.stalls=0; self.stallMost=0 }
            if self.agent.following { self.followEnded(); return }
            if self.agent.away { self.awayEnded(); return }; self.ownerAt=self.now
            if how == .done { self.learner.finished(at:self.now) }
            self.outcome = how == .done ? (self.book.errand?.state == .unsure ? "Done, but not confirmed on the screen" : self.book.errand?.state == .waiting && self.book.errand?.hand != nil ? "Handed over, I check back" : "Done") : how == .unsure ? "Not sure · check the app" : how == .stopped ? "Stopped" : "Waiting for you"
            // Refused, for example at a usage limit, and no Continue on screen: nothing will send it by itself. Left in the queue it looked
            // like a request stuck behind another. The words are kept in Conversations, and the next request goes out at once.
            if how == .waiting, self.agent.card == nil, self.retry != nil, self.link.online { self.queue.hold("Not answered"); self.shelve(); self.retry=nil; self.outcome="Not answered" }
            // The card says why it paused, right above Continue. Saying it in the reply as well only made that larger.
            if case .paused = self.agent.card { self.lastSay=""; if self.phase == .listening { self.turns.talk(at:self.now,for:Turns.after(self.lastReply)) }; return }
            if !text.isEmpty { self.show(self.lastSay.isEmpty ? text : self.lastSay+"\n\n"+text,by:self.lastSay.isEmpty ? "" : self.modelUsed ?? "",reply:how == .done) }
            self.lastSay=""
            if self.phase == .listening { self.turns.talk(at:self.now,for:Turns.after(self.lastReply)) }   // the next phrase needs no name, for as long as it takes to read the reply
        }
    }
    /// Until the owner picks a mode, it follows what macOS allows: chat only while Accessibility is off.
    func followAccess() { let i=AXIsProcessTrusted() ? 2 : 0; if !modeChosen, mode.indexOfSelectedItem != i || agent.mode.rawValue != i { mode.selectItem(at:i); agent.mode=Agent.Mode(rawValue:i) ?? .chat } }
    @objc func modePicked() { modeChosen=true; agent.mode=Agent.Mode(rawValue:mode.indexOfSelectedItem) ?? .ask; Diary.note("mode","chosen: \(agent.mode)"); UserDefaults.standard.set(agent.mode.rawValue,forKey:"mode.v2") }

    // MARK: cards. Only an answer here allows an app, the use of a plan or, with Ask Before Each Step on, a step.
    func paintCard() {
        var text="", warn="", ok="Do it", nope="Skip"
        if backCard {
            let n=queue.items.filter { $0.state == .ready }.count
            text="Back online. Send the \(n==1 ? "question" : "\(n) questions") you asked while offline?"; warn="They were never sent. Some may be out of date by now."; ok="Send"; nope="Not now"
        } else if planCard {
            text=keyed != nil ? "Use your \(agent.assistant) key for riftdrive?" : useGrok ? "Use your Grok account for riftdrive?" : useOwn ? "Use \(own.name) on \(own.place) for riftdrive?" : "Use your \(agent.assistant) plan for riftdrive?"; ok=useOwn || useGrok || keyed != nil ? "Use it" : "Use my plan"; nope="Not now"
            warn=(keyed != nil ? "Every request is billed to your API key. " : useGrok ? "It counts toward your plan's weekly Grok use. API keys are refused, so none can be billed. " : useOwn ? (own.record.here ? "It runs behind a server on this Mac, which may pass words on if you set it up so. " : "Everything below goes to \(own.place), and it may cost money there. ") : useGPT ? "It counts toward your ChatGPT limits, and credits if you allowed them. See chatgpt.com/settings/usage. " : "riftdrive cannot see whether paid extra usage is on. Check /usage in Claude Code first. ")+(agent.mode == .chat ? "Your words, this task's notes\(agent.shareMemories ? " and what riftdrive remembers about you" : "") are sent." : "Your words, this task's notes, \(agent.shareMemories ? "what riftdrive remembers about you " : "")and the text of apps you allow are sent. A task can use many requests.")+" Remembered until you disconnect."
        } else if let id=recover, let j=book.jobs.first(where:{ $0.id==id }) {
            let open=(j.todo ?? []).filter { !$0.done }.count
            text="Go on with “\(j.title)”?"; ok="Continue"; nope="Not now"
            warn="It was not finished. riftdrive first looks at what is already done and repeats nothing that is uncertain."+(open>0 ? " \(open) part\(open==1 ? "" : "s") left on its list." : "")+" It stays under Tasks either way."
        } else if let card=agent.card {
            switch card {
            case .app(let a): text="Let riftdrive use \(a) for this task?"; warn="The text visible in its front window is sent to \(agent.assistant)."; ok="Allow"; nope="Not this app"
            case .reading: text="Let \(agent.assistant) read the apps you use, during your tasks?"; warn="Only while a task runs: the text in the front window goes to \(agent.assistant). Never from password managers or System Settings. You can change this under Use This Mac."; ok="Any app"; nope="Ask for each"
            case .step(let s,let risk): text=s; warn=risk ?? "Asking because Ask Before Each Step is on."
            case .paused(let why): text=why; ok="Continue"; nope="End task"
            }
        }
        let on = !text.isEmpty
        // A new question, or other words on the same one. Answers that were begun before this moment are not for it.
        let ask=on ? asking : nil
        if ask != shownAsk || cardText.stringValue != text || shownWarn != warn { shownAsk=ask; shownWarn=warn; cardNote=""; cardAt=now }
        if !cardNote.isEmpty { warn=cardNote }
        if cardText.stringValue != text || cardWarn.stringValue != warn || shownCard != on {
            cardText.stringValue=text; cardWarn.stringValue=warn; yes.title=ok; no.title=nope; shownCard=on; face.ask(on)
        }
    }
    var recordingShown:String?   // so closing the message does not bring it back
    var shownCard=false, cardAt=0.0
    /// What the question on screen is about. Not its words: two different questions can read the same.
    enum Asking: Equatable { case back([UInt64]), plan(String,[UInt64]), recover(Int), task(UUID) }
    var asking:Asking? {
        let ready=queue.items.filter { $0.state == .ready }.map(\.key)
        if backCard { return .back(ready) }
        if planCard { return .plan(useOwn ? own.name+"@"+own.place : agent.assistant,ready) }
        if let id=recover, book.jobs.contains(where:{ $0.id==id }) { return .recover(id) }
        return agent.ticket.map { .task($0.id) }
    }
    var shownAsk:Asking?, shownWarn=""
    static let tooEarly="That was started before this question appeared. Read it, then answer again."
    /// Whether an answer begun at `from` was meant for the question on screen. The owner cannot have answered what was not there yet.
    func belongs(_ from:Double?) -> Bool { shownCard && shownAsk != nil && shownAsk == asking && Approval.fresh(from,shown:cardAt) }
    @objc func yesPressed() { pressed(true,yes.began) }
    @objc func noPressed() { pressed(false,no.began) }
    func pressed(_ ok:Bool,_ from:Double?) { if !decide(ok,from:from,by:.click), shownCard { cardNote=Self.tooEarly } }
    /// False when the answer does not count. Then nothing changes and the question stays.
    func decide(_ ok:Bool,from:Double?,by:Approval.By) -> Bool {
        guard belongs(from), let ask=shownAsk else { return false }
        if ok, by == .voice {
            switch ask {
            case .plan,.recover: return false
            case .task: if agent.ticket?.hand != false { return false }
            case .back: break
            }
        }
        shownAsk=nil   // used up, also for a second answer in the same moment
        if backCard { backCard=false; if ok { queue.resume(); pump() } else { queue.hold("You chose not to send yet"); shelve(); show("Not sent. You can read them under Tasks > Review Conversations.") }; return true }
        if planCard { planCard=false; askPlan=false; if ok { planOK=true; planKept=true; pump() } else { queue.hold("You chose not to use your plan"); shelve(); show("Nothing was sent. Your words are under Tasks > Review Conversations.") }; return true }
        if case .recover(let id)=ask {
            recover=nil; book.offered(id); Diary.note("task","after a restart: \(ok ? "continued" : "left for later")")
            if ok, let j=book.jobs.first(where:{ $0.id==id }) { agent.forget(); book.open(j.id); _ = memory(.resume(nil)) }
            return true
        }
        guard let card=agent.card, let ticket=agent.ticket, ticket.job==book.current else { return false }
        if case .paused=card {
            agent.dismiss(); Diary.note("task","the pause was answered by \(by == .voice ? "voice" : by == .click ? "click" : "typing"): \(ok ? "go on" : "end")")
            let key=retry; retry=nil
            if !ok {
                if key != nil { queue.hold("Task ended"); shelve() }
                book.close(.stopped); book.mark(.stopped); show(key==nil ? "Task ended." : "Task ended. The request was not sent. It is under Tasks > Review Conversations."); return true
            }
            if let key {
                // The saved item is the request. If it was edited or removed, the old wording must not go out.
                guard queue.items.contains(where:{ $0.key==key && $0.state == .ready }) else { show("That request is no longer waiting. Ask again if you still want it."); return true }
                queue.resume(); pump()
                if !agent.busy && !planCard { show("Waiting: "+queueStatus()) }
            }
            else if agent.finished { show("That command already ran or was interrupted. It was not repeated. Check the app, then ask again if you still want it.") }
            else if agent.local || (planOK && connected) { show("Going on. First I look at what is already done."); agent.resume() }   // at once, because the first answer can take a while
            else { _ = submit("Continue this task from where it paused.",voice:false) }   // goes through the plan question again
            return true
        }
        return agent.answer(ok,for:ticket,began:from,by:by)
    }

    // MARK: screen
    func chooseScreen(_ use:ScreenUse,_ want:ScreenScope) {
        guard !quitting else { return }
        if let issue=screen.choose(use,want) { show(issue) } else { face.doneWriting() }
    }
    func readPressed() {
        guard !reading, let shot=screen.snapshot() else { show("Watch a window or display first."); return }
        let began=now; reading=true; show("Reading text on this Mac… The first time can take a minute.")
        let top=NSScreen.screens.first?.frame.maxY ?? 0, own=NSApp.windows.filter(\.isVisible).map { $0 === face.panel ? face.shown : $0.frame }.map { CGRect(x:$0.minX,y:top-$0.maxY,width:$0.width,height:$0.height) }
        Task {
            let words=await withCheckedContinuation { (c:CheckedContinuation<[SeenText]?,Never>) in DispatchQueue.global(qos:.userInitiated).async { c.resume(returning:Eyes.read(shot.image,area:shot.area,avoid:own)) } }
            self.reading=false
            guard self.screen.isCurrent(shot.id) else { return }
            self.history.add(.screenRead,words==nil ? .failed : .done,words==nil ? "Text could not be read" : "Read text from a watched picture",seconds:self.now-began)
            self.show(words.map { $0.isEmpty ? "No text found." : "On this Mac only:\n"+$0.map(\.text).joined(separator:"\n") } ?? "The picture could not be read.")
        }
    }
    func screenChanged() {
        if screenWasBusy && !screen.busy { history.add(.screenRead,.stopped,screen.model.use == .record ? "Screen recording session ended" : "Screen watching session ended")
            if !screen.status.hasPrefix("Stopped · screen off") && !quitting { show(screen.status) }   // say why, if the owner did not stop it
        }
        if !screen.busy && (screenWasBusy || outcome.contains("finishing the file")) { outcome=screen.status }
        screenWasBusy=screen.busy
        let note=screen.recordingNote; if note?.text != recordingShown { recordingShown=note?.text; face.recording(note) }
    }

    // MARK: menu
    func menuHost() -> DiveMenuHost {
        return DiveMenuHost(facts:{ [unowned self] in
            DiveMenuFacts(useGrok:useGrok,grok:grok.path==nil ? 0 : grok.state != .ready ? 1 : 2,spend:Bill.short(book.job?.spend ?? []),reads:UserDefaults.standard.bool(forKey:"reads"),keyed:keyed?.maker,keyReady:Set(keyBox.filter { $0.value.connected }.keys),keyModel:keyBox.mapValues { $0.record.name },claude:client.connected ? "Claude: connected\(agent.requests>0 ? " · \(agent.requests) requests" : "")\(latency.summary.isEmpty ? "" : " · "+latency.summary)" : "Claude: not connected",draft:!turns.request.isEmpty,
                watching:screen.model.phase == .live && screen.model.use == .observe,screenBusy:screen.busy,live:isLive,working:agent.busy || remoteBusy,voiceDetail:phase == .listening ? "Voice model: "+route : "",movie:screen.file != nil,
                handsFree:handsFree,mode:agent.mode.rawValue,readAny:agent.readAny == true,tone:UserDefaults.standard.integer(forKey:Tone.key),model:model,used:modelUsed ?? "",useGPT:useGPT,stricter:stricter,isolate:UserDefaults.standard.bool(forKey:"isolate"),useOwn:useOwn,ownModel:own.record.model,ownPlace:own.connected ? own.place : "",ownControl:own.record.control,replySize:Double(ReplyPanel.size),replyBack:UserDefaults.standard.integer(forKey:"replyBack"),gpt:gpt.state,gptEmail:gpt.email,gptModels:gpt.models,gptModel:gpt.model,tasks:book.jobs.map { ($0.id,$0.title,$0.id==book.current) },keeping:book.kept,showSteps:showSteps,away:Away.on,awayWords:!Away.on ? "Off. In Go, after 3 minutes without you" : agent.away && agent.busy ? "Working on one now" : Away.waits(awayFacts()) ?? (Away.pick(book.jobs,by:assistantNow)==nil ? "No open task it can go on with" : "Starts when you have been away for 3 minutes"),routines:mind.routines.map(\.name),sharing:agent.shareMemories,remembered:mind.memories.count)
        },watch:{ [unowned self] in chooseScreen(.observe,$0) },record:{ [unowned self] in chooseScreen(.record,$0) },showLog:{ [unowned self] in
            if let u=Diary.url, FileManager.default.fileExists(atPath:u.path) { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { show("There is no log yet.") }
        },deleteLog:{ [unowned self] in Diary.delete(); show("The diagnostics log was deleted. New entries start a new one.") },write:{ [unowned self] in face.write(focus:true) },useDraft:{ [unowned self] in fill(); face.write(focus:true) },handsFree:{ [unowned self] in
            handsFree.toggle(); UserDefaults.standard.set(handsFree,forKey:"handsFree"); show(handsFree ? "Hands-free is on. After you press Talk, just say what you want. Quieter speech and talk that does not sound like a request is ignored, but a loud TV or another person can still be mistaken for you."+" A headset or closer microphone helps most." : "Hands-free is off. Spoken words wait for you to press Send.")
        },read:{ [unowned self] in readPressed() },showMovie:{ [unowned self] in
            if let f=screen.file { NSWorkspace.shared.activateFileViewerSelecting([f]) }
        },history:{ [unowned self] in historyWindow.show() },memory:{ [unowned self] in mindWindow.show(.tasks) },mind:{ [unowned self] in mindWindow.show(.memories) },newTask:{ [unowned self] in book.leave(); agent.forget(); outcome=""; show("New task. Nothing from earlier tasks is used, unless you ask about one, such as “last time”."); face.write(focus:true) },keepTasks:{ [unowned self] in
            let on = !book.kept; if queue.keep(on)==nil { UserDefaults.standard.set(on,forKey:"queue.keep") }   // unsent questions follow the same choice
            show(book.keep(on) ?? (on ? "Tasks are now kept after quitting, encrypted on this Mac." : "Tasks are forgotten when riftdrive quits."))
        },away:{ [unowned self] in
            Away.on.toggle(); awayHold=false; Diary.note("approval","goes on with open tasks while away: \(Away.on ? "on" : "off")")
            guard Away.on else { if agent.away { ownerBack() }; show("Off. Nothing goes on by itself."); return }
            let next=Away.pick(book.jobs,by:assistantNow).map { "\nNext: “\(Sight.line($0.errand.goal,80))”" } ?? "\nThere is no open task it can go on with now."
            show("On. When you have not used the Mac or spoken for 3 minutes, riftdrive goes on with open tasks, in Go and with the screen on and unlocked. It uses your \(agent.assistant) plan or key: up to \(Away.daily) requests a day. It leaves sending, buying, deleting and quitting to you, as far as it recognizes them. It can make mistakes. Move the mouse, press a key or speak, and it stops."+next)
        },showSteps:{ [unowned self] in UserDefaults.standard.set(!showSteps,forKey:"steps.show"); agent.narrate=showSteps; paintFace()
        },forgetTask:{ [unowned self] in if let id=book.current { book.delete(id); agent.forget(); show("This task was forgotten.") } },forgetAll:{ [unowned self] in
            let a=NSAlert(); a.messageText="Forget all tasks?"; a.informativeText="Their notes are deleted from memory and from this Mac. Unsent questions are deleted too. History has its own Delete all."; a.addButton(withTitle:"Cancel"); a.addButton(withTitle:"Forget All")
            if a.runModal() == .alertSecondButtonReturn { let why=book.clear(), kept=queue.kept || queue.fault != nil, more=queue.clear(); if kept, more==nil { _ = queue.keep(true) }; retry=nil; backCard=false; needsResume=false; agent.forget(); learner.forget(); show(why ?? more ?? "All tasks were forgotten.") }
        },erase:{ [unowned self] in turns.stop(); entry.stringValue=""; entryVoice=false; paint("") },connection:{ [unowned self] in setup.show(.claude) },setup:{ [unowned self] in setup.show(.list) },
        runRoutine:{ [unowned self] in _ = memory(.run($0)) },openTask:{ [unowned self] in agent.forget(); book.open($0); show(book.job.map { "Back to: "+$0.title } ?? "") },model:{ [unowned self] in model=$0 },use:{ [unowned self] in use($0 ? .chatgpt : .claude) },useOwn:{ [unowned self] in own.connected ? use(.own) : ownWindow.show() },ownSetup:{ [unowned self] in ownWindow.show() },grok:{ [unowned self] in setUpGrok() },grokOut:{ [unowned self] in if brain == .grok { cancel(); use(.claude) }; grok.forget(); UserDefaults.standard.removeObject(forKey:"plan.grok"); show("riftdrive no longer uses Grok. You are still signed in to Grok Build itself; “grok logout” in Terminal ends that.") },spend:{ [unowned self] in
            let l=Bill.lines(book.job?.spend ?? []); show(l.isEmpty ? "Nothing was sent for this task yet." : "This task so far:\n"+l.joined(separator:"\n"))
        },reads:{ UserDefaults.standard.set(!UserDefaults.standard.bool(forKey:"reads"),forKey:"reads") },readView:{ [unowned self] in readView.show(agent.newest) },hand:{ [unowned self] in
            guard !isLive else { show("Press Stop first."); return }
            intruder=nil; handCheck=(now+10,Hands.presses() &- agent.ownPresses,NSEvent.mouseLocation); show("For 10 seconds: click an empty spot of the desktop, or press a letter key in another app. Nothing else happens.")
        },strict:{ [unowned self] in UserDefaults.standard.set(!stricter,forKey:"stricter") },isolate:{ [unowned self] in
            let on = !UserDefaults.standard.bool(forKey:"isolate"); UserDefaults.standard.set(on,forKey:"isolate")
            show((on ? "macOS will reduce background sound while Talk is on. Other sound may get quieter then. If it does not help, turn it off here again." : "Background sound is no longer reduced.")+(phase == .idle ? "" : " This starts with the next Talk."))
        },micMode:{ AVCaptureDevice.showSystemUserInterface(.microphoneModes) },replySize:{ [unowned self] in UserDefaults.standard.set($0,forKey:"replySize"); if !shownText.isEmpty { face.say(shownText,by:modelUsed ?? "") } },replyBack:{ [unowned self] in UserDefaults.standard.set($0,forKey:"replyBack"); toneAt = -9 },gptModel:{ [unowned self] in gpt.model=$0 },gptIn:{ [unowned self] in setup.show(.chatgpt) },gptOut:{ [unowned self] in signOutGPT()
        },mode:{ [unowned self] in mode.selectItem(at:$0); modePicked() },readAny:{ [unowned self] in agent.readAny = agent.readAny != true },tone:{ [unowned self] in UserDefaults.standard.set($0,forKey:Tone.key); toneAt = -9; followTone() },share:{ [unowned self] in agent.shareMemories.toggle(); Diary.note("approval",agent.shareMemories ? "memories go with requests" : "memories stay on this Mac") },useKey:{ [unowned self] in useKey($0) },setKey:{ [unowned self] in keyWindow($0).show() })
    }

    // MARK: spoken words
    func fill() {
        guard !turns.request.isEmpty, entry.stringValue.isEmpty else { return }
        entry.stringValue=turns.takeRequest(); entryVoice=true; filledAt=now
    }
    @objc func useUnsure() {
        guard !quitting else { return }
        if turns.addUnsure(at:now) { fill(); face.write(focus:false); paint("Added · check it, then Send") }
        else { paint(turns.offered(at:now)==nil ? "Expired · nothing added" : "Draft full · send or erase it first") }
    }
    /// Short status for the pill. The owner's own words are never shown as they speak.
    /// Only with hands-free off is a phrase offered, because it then waits for a click.
    func paint(_ tag:String,_ text:String="") {
        live=(tag,"")
        hint=tag.trimmingCharacters(in:CharacterSet(charactersIn:" ·")); hintAt=now
        if !handsFree, let offer=turns.offered(at:now) { unsure.isHidden=false; transcript.stringValue="Unsure, not added: \(offer.prefix(60))\(offer.count>60 ? "…" : "")" }
        else { unsure.isHidden=true; transcript.stringValue="" }
        face.layout()
    }

    // MARK: microphone
    func detach() {
        if let watch { NotificationCenter.default.removeObserver(watch); self.watch=nil }
        engine?.stop()
        if tapped { engine?.inputNode.removeTap(onBus:0); tapped=false }
        feed?.close(); engine=nil; level=0
    }
    func idle(_ text:String) { phase = .idle; voice=text; if renewing { renewing=false; if !quitting { renewed=true; talk() } } }
    func reply() { guard quitting else { return }; quitting=false; history.flush(); book.flush(wait:true); NSApp.reply(toApplicationShouldTerminate:true) }
    // Ends listening only. Work is stopped by cancel().
    func halt(_ message:String) {
        guard phase != .stopping else { return }
        if phase == .listening, message.isEmpty, !renewing { Diary.note("voice","microphone off") }
        id += 1; phase = .stopping; deadline=now+5; voice="Mic off · finishing"
        flush?.cancel(); flushing=false; detach(); job?.cancel(); reader?.cancel()
        salvage(); seen=0
        let old=analyzer, work=job, results=reader, barrier=flush
        flush=nil; analyzer=nil; job=nil; reader=nil; feed=nil
        let mine=id
        if !message.isEmpty { Diary.note("voice","mic off: \(message)",bad:true); if !quitting { show("The microphone is off: \(message)\nPress Talk to go on. The conversation is kept.") } }
        Task {
            await old?.cancelAndFinishNow(); await work?.value; await barrier?.value; _ = await results?.result
            if self.id==mine, self.phase == .stopping { self.idle(message) }
        }
        // Apple's speech service can fail to finish. Talk must work again anyway; the microphone itself is already off.
        Task {
            try? await Task.sleep(nanoseconds:4_000_000_000)
            if self.id==mine, self.phase == .stopping { Diary.note("voice","speech cleanup did not finish in 4 s, Talk freed",bad:true); self.idle(message) }
        }
    }
    // Words heard but not yet sorted outlive the microphone as a draft. Nothing here sends, even hands-free.
    // The transcript bubble hides with the mic, so this reports through show().
    func salvage() {
        let text=(finalWords+" "+draft).trimmingCharacters(in:.whitespacesAndNewlines); clearHeard(); paint("")
        guard !text.isEmpty, !quitting else { return }
        switch turns.hear(text,began:began,at:now) {
        case .ask(let q):
            if !turns.keep(q) { show(park(q) ?? "Mic off. Your last words were not sent. They are under Tasks > Review Conversations.") }
            else if !handsFree && entry.stringValue.isEmpty { fill(); face.write(focus:false); show("Mic off. Your last words were kept. Check them, then Send.") }
            else { show("Mic off. Your last words were not sent. They are in the menu under Use Spoken Draft.") }
        case .unsure where handsFree: break
        case .unsure: show("Mic off. The last words did not start with “riftdrive”, so they were not added.")
        default: break
        }
    }
    /// Saves spoken words for review only. Returns the problem, or nil when saved.
    func park(_ q:String) -> String? { queue.add(q,voice:true,approve:false).map { "Not saved · "+$0 } }
    func talk() {
        guard phase == .idle else { return }
        id += 1; let token=id; outcome=""
        if entry.stringValue.isEmpty { face.doneWriting() }
        // One press starts the whole conversation: check the sign-in and ask about the plan now, not mid-sentence.
        if handsFree { askPlan = !planOK; if brain == .claude && claude.state == .notChecked { connect(claudePath,false) } }
        phase = .checking; deadline=now+15; voice=""
        job=Task { await self.prepare(token) }
    }
    func prepare(_ token:Int) async {
        guard id==token else { return }
        let us=Locale(identifier:"en-US")
        var choices:[(String,any SpeechModule)] = []
        if SpeechTranscriber.isAvailable, let locale=await SpeechTranscriber.supportedLocale(equivalentTo:us), american(locale) {
            var timed=SpeechTranscriber.Preset.progressiveTranscription; timed.attributeOptions.insert(.audioTimeRange)   // when each word was said
            choices.append(("Live",SpeechTranscriber(locale:locale,preset:timed)))
            choices.append(("Standard",SpeechTranscriber(locale:locale,preset:.transcription)))
        }
        if let locale=await DictationTranscriber.supportedLocale(equivalentTo:us), american(locale) {
            var timed=DictationTranscriber.Preset.progressiveLongDictation; timed.attributeOptions.insert(.audioTimeRange)
            choices.insert(("Dictation",DictationTranscriber(locale:locale,preset:timed)),at:min(1,choices.count))
            choices.append(("Long",DictationTranscriber(locale:locale,preset:.longDictation)))
        }
        guard id==token else {return}
        var reasons=[String](), selected:(any SpeechModule)?
        for (name,module) in choices {
            let state=await SpeechFiles.state(module); guard id==token else {return}
            switch state {
            case .ready: route=name; selected=module
            case .downloading: reasons.append(name+": pending")
            case .needsDownload: reasons.append(name+": download needed")
            case .unsupported: reasons.append(name+": unsupported")
            }
            if selected != nil { break }
        }
        guard let transcriber=selected else {
            idle(""); outcome="Voice needs a one-time download"; Diary.note("voice","no speech files: \(reasons.joined(separator:", "))",bad:true)
            show("To hear you, riftdrive needs Apple's speech-to-text download. It only turns sound into text on this Mac; Claude does the thinking. You can type without it."); setup.show(.speech); return
        }
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else { idle(""); outcome="Microphone not allowed"; setup.show(.microphone); return }
        phase = .starting; voice="Starting · mic still off"
        await SpeechFiles.reserve(transcriber); guard id==token else { return }
        let a=SpeechAnalyzer(modules:[transcriber]); analyzer=a
        do {
            guard let fmt=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[transcriber]) else { if id==token { halt("No compatible format") }; return }
            guard id==token else { return }
            // Names it may hear: apps, and what the owner wrote or asked to be remembered. A hint for the recogniser on this Mac, nothing is sent.
            let hints=AnalysisContext(); hints.contextualStrings[.general]=Names.list(apps:Names.installed(),said:mind.memories.map(\.text)+book.jobs.suffix(3).flatMap { $0.notes.filter { $0.who == .you }.map(\.text) })
            do { try await a.setContext(hints) } catch { Diary.note("voice","name hints were not taken, code \((error as NSError).code)",bad:true) }
            guard id==token else { return }
            try await a.prepareToAnalyze(in:fmt)
            guard id==token else { return }
            let e=AVAudioEngine(), node=e.inputNode
            // Only when chosen, only inside this app's own microphone use, and gone when Talk ends. No macOS setting is changed.
            if UserDefaults.standard.bool(forKey:"isolate") {
                do {
                    try node.setVoiceProcessingEnabled(true); node.isVoiceProcessingAGCEnabled=false
                    node.voiceProcessingOtherAudioDuckingConfiguration=AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking:false,duckingLevel:.min)
                    Diary.note("voice","background sound reduced by macOS, microphone mode \(AVCaptureDevice.activeMicrophoneMode.rawValue)")
                } catch { Diary.note("voice","background reduction is not possible here, code \((error as NSError).code)",bad:true); show("macOS could not reduce background sound with this microphone. Talk works without it.") }
            }
            let input=node.outputFormat(forBus:0)
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized, let pipe=Feed(input,fmt) else { halt("Mic format or permission unavailable"); return }
            feed=pipe; engine=e
            reader=Task {
                do {
                    if let live=transcriber as? SpeechTranscriber {
                        for try await result in live.results {
                            if self.id != token {return}; self.heard(Self.words(result.text),result.isFinal)
                        }
                    } else if let dictation=transcriber as? DictationTranscriber {
                        for try await result in dictation.results {
                            if self.id != token {return}; self.heard(Self.words(result.text),result.isFinal)
                        }
                    }
                    if self.id==token {self.renew("the speech service ended")}
                } catch { if self.id==token {self.renew("speech error \((error as NSError).code)")}; throw error }
            }
            try await a.start(inputSequence:pipe.stream)
            guard id==token else { return }
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized, input==node.outputFormat(forBus:0) else { halt("Input changed · stopped"); return }
            node.installTap(onBus:0,bufferSize:1024,format:input,block:pipe.tap); tapped=true
            try e.start()
            watch=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:e,queue:.main) { [weak self] _ in
                Task { @MainActor in if let self, self.id==token { self.halt("Audio route changed · stopped") } }
            }
            loudness=[]; finals=[]; drafts=[]; crowd=0; nearby=Crowd(); if !renewed { micCode=VoiceMemory.mic(reduced:UserDefaults.standard.bool(forKey:"isolate")); levelBefore=VoiceMemory.load(micCode); learned=OwnLevel(kept:levelBefore); turns.talk(at:now,for:Turns.followUp) }; renewed=false; lastBuffer=now; phase = .listening; warmUp()
            voice=handsFree ? "Listening · just talk" : "Listening · start with “riftdrive”"; history.add(.permission,.done,"Microphone on · \(route)"); Diary.note("voice","microphone on, \(route), hands-free \(handsFree ? "on" : "off"), your level \(ownerLevel==nil ? "not learned yet" : "remembered")")
        } catch { if id==token { halt("Audio setup error \((error as NSError).code) · stopped") } }
    }
    func update() {
        guard let (n,db,fault)=feed?.sample() else { return }
        if n != seen { seen=n; lastBuffer=now }
        hearLevels()
        level=(db+60)/50
        if fault { renew("sound arrived faster than it could be used") }
    }
    func hearLevels() { loudness += feed?.levels() ?? []; if loudness.count>6000 { loudness.removeFirst(3000) } }   // one to two minutes of numbers
    nonisolated static func words(_ text:AttributedString) -> [Voices.Word] {
        text.runs.flatMap { r -> [Voices.Word] in
            let parts=String(text[r.range].characters).split(whereSeparator:\.isWhitespace).map(String.init); guard !parts.isEmpty else { return [] }
            guard let at=r.audioTimeRange, at.start.isNumeric, at.duration.isNumeric else { return parts.map { Voices.Word(text:$0) } }
            let step=at.duration.seconds/Double(parts.count)
            return parts.enumerated().map { Voices.Word(text:$1,from:at.start.seconds+Double($0)*step,to:at.start.seconds+Double($0+1)*step) }
        }
    }
    /// The speech part failed, the microphone did not. Starts listening again by itself, so nobody has to press Talk. Stop still ends it.
    func renew(_ why:String) {
        renewals=renewals.filter { now-$0<60 }; Diary.note("voice","\(why); \(renewals.count<3 ? "listening again" : "giving up")",bad:true)
        guard renewals.count<3, phase == .listening, !quitting else { halt("Speech stopped working: \(why)"); return }
        renewals.append(now); renewing=true; halt("")
    }
    func american(_ locale:Locale)->Bool { locale.language.languageCode?.identifier=="en" && locale.region?.identifier=="US" }
    /// `finalWords` and `draft` hold only what was as loud as the owner. Quieter speech cannot keep a request from ending, or end up in it.
    func heard(_ words:[Voices.Word],_ final:Bool) {
        guard phase == .listening else { return }
        let text=words.map(\.text).joined(separator:" ")
        if final && Turns.isStop(text) { spokenStop(text); return }
        hearLevels()
        if final { finals += words; drafts=[]; nearby.heard(words.count,at:now); ear.clear() } else { drafts=words; ear.heard(text,at:now) }
        let before=finalWords+"|"+draft, all=finals+drafts, v=handsFree ? Voices.mine(all,loudness,owner:learned.hint) : (keep:[Bool](repeating:true,count:all.count),level:nil,blur:false)
        spokeAt=startOf(zip(all,v.keep).filter { $0.1 }.map { $0.0 })
        finalWords=Voices.text(all[..<finals.count],v.keep[..<finals.count]); draft=Voices.text(all[finals.count...],v.keep[finals.count...]); mineLevel=v.level; blurred=v.blur; cut=v.keep[..<finals.count].filter { !$0 }.count
        if finalWords+"|"+draft != before {
            if let e=all.last, e.to>=0, let t=feed?.heardAt(e.to) { soundAt=t; wordLag=now-t; wordEnd=e.to } else { wordEnd=nil }
            if before=="|" { began=now }
            lastChange=now; if !draft.isEmpty { finishedAt=nil }
        }
        if final, finalWords.isEmpty {
            // Only quieter speech so far. The name still works from there; everything else is let go.
            crowd += words.count; let far=text; finals=[]; learned.quieter(words.count,at:now); cut=0
            if handsFree, far.range(of:Turns.name,options:.regularExpression) != nil { began=now; finalWords=far; spokeAt=startOf(words); mineLevel=nil; routeFinal(); return }
            if crowd>150 { Diary.note("voice","ignored \(crowd) quieter words"); crowd=0 }
        }
        // Speech as loud as the owner that never pauses. It cannot be told apart, so say so instead of going silent.
        if finalWords.count+draft.count>1200 {
            clearHeard(); Diary.note("voice","nonstop speech dropped, owner level \(ownerLevel==nil ? "not known" : "known")",bad:true)
            if handsFree { show("I hear nonstop talking and cannot tell which words are yours. A headset or closer microphone helps most. Or type.") } else { paint("Long speech dropped") }
            finishPhrase()
        }
    }
    /// When the first of these words was said. Not known: it can have been any time since the microphone went on.
    func startOf(_ words:[Voices.Word]) -> Double? {
        guard let feed, !words.isEmpty else { return nil }
        if words.contains(where:{ $0.from<0 }) { return feed.since }
        return words.map(\.from).min().flatMap { feed.heardAt($0) } ?? feed.since
    }
    func clearHeard() { ear.clear(); spokeAt=nil; blurred=false; finals=[]; drafts=[]; finalWords=""; draft=""; cut=0 }
    func finishPhrase() {
        guard phase == .listening, !flushing, let a=analyzer else {return}
        let token=id; flushing=true; deadline=now+6; lastChange=now
        flush=Task {
            do { try await a.finalize(through:nil) }
            catch { if self.id==token { self.useDraft(); self.renew("finishing a phrase failed, code \((error as NSError).code)") }; return }
            if self.id==token { self.flushing=false; self.flush=nil; self.finishedAt=self.now }
        }
    }
    /// The exact words did not come. What was understood so far is judged like any other phrase.
    func useDraft() { flushing=false; flush?.cancel(); flush=nil; let t=(finalWords+" "+draft).trimmingCharacters(in:.whitespaces), at=spokeAt; clearHeard(); if !t.isEmpty { finalWords=t; spokeAt=at; routeFinal() } }
    func routeFinal() {
        let text=finalWords, from=spokeAt; finals=[]; finalWords=""; spokeAt=nil; finishedAt=nil; learned.quieter(cut,at:now); cut=0
        guard handsFree else {
            switch turns.hear(text,began:began,at:now) {
            case .stop: spokenStop(text)
            case .ignore: paint("")
            case .summoned: turns.talk(at:now,for:Turns.followUp); paint("Yes? Go ahead")
            case .unsure: paint("Start with riftdrive, or Add unsure")
            case .ask(let q): spoken(q,from:from)
            case .more: break
            }
            return
        }
        turns.alias = brain == .claude || brain == .claudeKey   // "Opus" and "Claude" are not names for ChatGPT
        let heardAt=mineLevel, loud=learned.next(heardAt,at:now), familiar=learned.familiar(heardAt,at:now)
        if (loud ?? -100) >= Turns.close || text.range(of:Turns.name,options:.regularExpression) != nil { ownerAt=now; if agent.away, !Turns.isStop(text) { ownerBack() } }
        // Not asked with a password in it, and not while nothing could be sent.
        // While a task runs, a question to the assistant is under way most of the time. That used to switch this off, so during a task a sentence was held
        // back with "heard you, but did nothing" where the same sentence a second later was judged. Now the running task gets it, see below.
        let guess = !stricter && (!blurred || (loud ?? -100) >= Turns.close && learned.alone(heardAt,at:now)) && connected && planOK && link.online && !screen.busy && !queue.paused && (agent.busy || (!remoteBusy && queue.items.allSatisfy { $0.state != .ready && $0.state != .sending })) && !Secrets.found(text)
        let windowOpen=turns.open(at:began), since=began-lastReplyAt, warm=windowOpen || since<Turns.warm
        let about=About(request:agent.asked,reply:lastReply,app:agent.target?.localizedName ?? ""), repeated=turns.repeats(text,at:now), alone=learned.alone(heardAt,at:now)
        var verdict=turns.sort(text,began:began,at:now,loud:loud,busy:agent.busy,card:agent.card != nil || planCard || backCard || recover != nil,crowded:stricter && nearby.on(at:now),about:about,since:lastReply.isEmpty ? nil : since,around:nearby.nonstop(at:now),alone:alone,other:Turns.rival(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""),learning:learned.db==nil,familiar:familiar,guess:guess,mine:learned.likely(heardAt,at:now)); var guessed=turns.guessed
        if case .ask=verdict, agent.away { ownerBack() }
        if case .ask=verdict, !guessed { nearby.took(Turns.words(text).count) }
        // Saying the waiting step again is an answer to it, not a correction. As a correction it withdrew the question, and it came back.
        if verdict != .stop, let w=agent.waitingStep, Turns.echoes(text,step:w.words), (loud ?? 0)>=Turns.quieter { verdict = .ask(text) }
        // Another voice is about as loud. A mixed sentence must not be acted on, unless it was addressed by name.
        let mixed=blurred; blurred=false
        if mixed, case .ask=verdict, text.range(of:Turns.name,options:.regularExpression)==nil, !guessed, !turns.through(text,busy:agent.busy,warm:warm,about:about,repeated:repeated) {
            // A word of the television stuck to a sentence in the owner's own loudness, while he works with riftdrive: "of... open the calendar". Until 0.23.14 test 1
            // it was held back. Now the assistant judges it, like other words that are not certain. Nothing is done from it without that.
            if guess, agent.busy || warm { guessed=true } else { turns.doubt(text,at:now); verdict = .unsure(text) }
        }
        // A question is on screen and this sounds like stop: end it there. Never a yes, and nothing is sent.
        if verdict != .stop, agent.card != nil || planCard || backCard, Turns.nearStop(text) { Diary.note("stop","close to a stop phrase while a question was on screen"); verdict = .stop }
        // How long it took: from the end of the last word's sound to now, and how far the written word was behind the sound. Numbers only.
        let timing=soundAt.map { String(format:", decided %.1f s after the last word",now-$0) }.map { $0+(wordLag.map { String(format:", its text came %.1f s after its sound",$0) } ?? "")+(bySound ? ", ended by the silence of the room" : "") } ?? ""; soundAt=nil; wordLag=nil; wordEnd=nil; bySound=false
        do { let kind:String; switch verdict { case .stop: kind="stop"; case .ignore: kind="ignored"; case .summoned: kind="name only"; case .unsure: kind=turns.checks && !mixed ? "answered on the bar, nothing sent" : "unsure"; case .ask: kind=guessed ? "asking the assistant whether it was for riftdrive"+(agent.busy ? ", within the running task" : "") : "taken"; case .more: kind="unfinished, waiting" }
            let w=Turns.words(text)   // numbers only, never the words
            // The line about words that were held back: for a short sentence, and once in half a minute. It came after every long sentence the owner said to
            // somebody else, and again and again.
            // A short one always gets a sign. In 0.23.14 test 1 it was once in half a minute, and riftdrive looked deaf for the rest of it.
            barOK = now-heldHintAt>=(w.count<=25 ? 5 : 30)
            Diary.note("voice","\(kind), level "+(loud.map { String(format:"%+.0f dB",$0) } ?? (familiar ? "like before, not confirmed yet" : "not learned yet"))+learned.levels(heardAt)+", shape \(Turns.shape(w,busy:agent.busy)), \(w.count) words"+(windowOpen ? ", no name needed" : "")+(stricter && nearby.on(at:now) ? ", others talking" : "")+(mixed ? ", mixed with other talk" : "")+(agent.card != nil || planCard || backCard ? ", question on screen" : "")+(turns.why.isEmpty || kind=="taken" ? "" : ", because: "+turns.why)+(kind=="unsure" && !mixed && !turns.checks && !barOK ? ", nothing shown" : kind=="unsure" && !mixed && turns.prompts ? ", said on the bar to say it again" : kind=="unsure" && !mixed ? (turns.missed ? ", said so on the bar" : ", nothing shown") : "")+timing,bad:kind=="unsure") }
        switch verdict { case .ignore,.unsure: if !mixed { learned.passed(heardAt,words:Turns.words(text).count,at:now) }; default: break }
        // A pause does no harm, so a sentence that is only that is taken also when it was not certain who said it. Going on needs the owner's usual loudness.
        if !mixed, agent.card == nil, let r=Rest.parse(text,resting:agent.resting,working:agent.busy || !followIDs.isEmpty) {
            var heard=false; switch verdict { case .ask,.unsure: heard=true; default: break }
            if heard, r != .off || (loud ?? -100) >= Turns.close || familiar, pause(text) { if let h=heardAt, !guessed { learned.took(h,sure:false,alone:alone,at:now) }; turns.talk(at:now,for:Turns.followUp); return }
        }
        if thinksAloud(verdict,text,mixed:mixed,from:from) { return }
        switch verdict {
        case .stop: spokenStop(text)
        case .ignore:                                         // background: nothing sent or done
            // Silence looked like a hang. If it sounded like a request, say why nothing happens.
            if let loud, loud<Turns.quieter, loud>=Voices.lowest, !nearby.nonstop(at:now), Turns.shape(Turns.words(text),busy:agent.busy)>0 { paint("heard you quietly. Say it once more and I will take it") }
        case .summoned: turns.talk(at:now,for:Turns.followUp); paint("Yes? Go ahead")
        case .more: paint("go on, I am listening")
        case .unsure:
            if turns.checks, !mixed { paint(Turns.heardYou(known:ownerLevel != nil,ready:windowOpen || plainOK)); hintAt=now+4 }      // shown for 8 s
            else if !barOK {}
            else if mixed || turns.prompts { paint(mixed ? "someone else is talking as loud as you, please say it again" : Turns.againHint); hintAt=now+4; heldHintAt=now }
            else if turns.missed { paint(Turns.missedHint(other:turns.why=="another assistant is in front")); hintAt=now+4; heldHintAt=now }      // shown for 8 s
        // While a task runs, the task gets it at once, marked as possibly not meant for riftdrive. It used to wait until the task was over.
        case .ask(let q) where guessed: if agent.busy, agent.correct(q,doubt:true) { paint("") } else { askIfMine(q,heardAt) }
        case .ask(let q):
            if let h=heardAt { self.guessed=nil; learned.took(h,sure:repeated || Turns.confirms(Turns.words(text)) || text.range(of:Turns.name,options:.regularExpression) != nil,alone:alone,at:now); if let l=learned.worth { VoiceMemory.save(l,micCode) } }   // a stray first sentence must not set the level
            // Without the name, the assistant judges first whether it was meant for it. That is part of the same request.
            // Said twice by the owner's own voice, with nobody else as loud: that settles it, and nobody judges it again. A "yes" does not, since nothing was asked.
            // Said again after "heard you, but did nothing": the bar promised to take it, so nobody judges it a second time. Until 0.23.13 test 4 it was judged
            // again whenever a television was on, answered with nothing again, and the bar said the same again.
            overheard=text.range(of:Turns.name,options:.regularExpression)==nil && !repeated
            // riftdrive's own rules took it: the owner's loudness, nobody else as loud. The assistant is told so, and leaves it only if it is plainly for someone else.
            likely=overheard && alone && !mixed && (loud ?? -100) >= Turns.close
            spoken(q,from:from); overheard=false; likely=false
        }
    }
    // MARK: thinking aloud
    /// Thinking aloud may be kept and asked about: never with Stricter While Others Talk, never while a question is on screen, and not for 90 s after the
    /// assistant said that what it heard was not for riftdrive.
    var ideaOK:Bool { handsFree && !stricter && connected && planOK && link.online && !remoteBusy && agent.card==nil && !planCard && !backCard && recover==nil && turns.guesses(at:now) }
    /// True: the words were kept as a note, or ended the thinking, and nothing else is to be done with them.
    func thinksAloud(_ verdict:Turns.Decision,_ text:String,mixed:Bool,from:Double?) -> Bool {
        let taken:Bool, words:String
        switch verdict { case .ask(let q): taken=true; words=q; case .unsure(let t): taken=false; words=t; default: return false }
        guard !mixed, ideaOK, !(turns.checks && !taken) else { return false }
        let named=text.range(of:Turns.name,options:.regularExpression) != nil
        switch Ideas.command(words) {
        case .begin(let rest):
            ideas.begin(at:now); if let rest { _ = ideas.hear(rest,at:now) }
            Diary.note("idea","opened by voice"); turns.talk(at:now,for:Turns.followUp); paint("thinking with you. Say “do it” or “send it to Hermes” when it is right"); hintAt=now+4; return true
        case .drop where ideas.open || ideas.count>0:
            Diary.note("idea","dropped, \(ideas.count) note(s)"); ideas.end(); paint("dropped"); return true
        case .act where ideas.open || !ideas.unsent.isEmpty:
            // The assistant has the brief in the conversation. Sentences it has not seen yet go along, so "do it" means all of it.
            // Held-back words end it only when the owner opened it on purpose. Otherwise they stay held, as always.
            guard taken || named || ideas.open else { return false }
            let more=ideas.unsent; Diary.note("idea","ended with a request, \(ideas.count) note(s)"); ideas.end()
            spoken(more.isEmpty ? words : words+"\n"+Ideas.aside(more),from:from); return true
        default: break
        }
        // With the name it is a request, also in the middle of an idea.
        if ideas.open, !named { if ideas.hear(words,at:now) { Diary.note("idea","note \(ideas.count), \(Turns.words(words).count) words"); paint("noted") }; return true }
        // Not opened on purpose: only sentences that are no request and were held back until now. Whatever is taken as a request stays one.
        if !taken, !agent.busy, turns.why=="plain statement", !lastReply.isEmpty, now-lastReplyAt<Turns.long, ideas.hear(words,at:now) { Diary.note("idea","kept a held sentence, \(ideas.count) so far"); return true }
        return false
    }
    /// The owner has paused: one question without the screen, answered with a brief. No step can come of it.
    func briefIfDue() {
        guard phase == .listening, ideas.count>0 || ideas.open else { return }
        let idle=draft.isEmpty && finalWords.isEmpty && !flushing && !agent.busy && ideaOK && !queue.paused && queue.items.allSatisfy { $0.state != .ready && $0.state != .sending }
        guard let q=ideas.due(at:now,quiet:now-lastChange,idle:idle) else { return }
        if let issue=queue.add(q,voice:true,approve:true) { Diary.note("idea","brief not asked: \(issue)",bad:true); return }
        if let k=queue.items.last?.key { waitingSince[k]=now; doubts.insert(k); briefs.insert(k) }
        Diary.note("idea","brief asked, \(ideas.count) note(s)"); pump()
    }
    /// Without the name, and perhaps not for riftdrive: the assistant judges it, as one request without the screen. If it was not, nothing stays of it.
    func askIfMine(_ q:String,_ heardAt:Double?) {
        if let issue=queue.add(q,voice:true,approve:true) { paint("Not sent · "+issue); return }
        if let k=queue.items.last?.key { waitingSince[k]=now; doubts.insert(k); guesses.insert(k); if let heardAt { guessLevels[k]=(heardAt,Turns.words(q).count) } }
        if agent.busy { paint("heard you. I look at that when this is done") } else if showSteps { paint("checking if that was for me") }; pump()
    }
    /// Words without the name would be taken now, or the assistant asked about them.
    var plainOK:Bool { let s=now-lastReplyAt; return !lastReply.isEmpty && (s<Turns.warm || (s<Turns.long && !stricter && connected && planOK && link.online && turns.guesses(at:now))) }

    // MARK: while the owner is away
    func awayFacts() -> Away.Facts {
        var f=Away.Facts(); f.go = agent.mode == .go; f.connected=connected && planOK; f.online=link.online; f.reads=agent.readAny == true; f.control=AXIsProcessTrusted() && CGPreflightPostEventAccess()
        f.asking=agent.card != nil || planCard || backCard || recover != nil; f.hold=awayHold; f.left=Away.daily-Away.used
        f.busy=quitting || agent.busy || remoteBusy || learner.busy || screen.busy || setup.visible || needsResume || queue.items.contains { $0.state == .ready || $0.state == .sending }
        f.locked=Away.locked; f.dark=Away.dark; f.quiet=min(Away.still,now-ownerAt); return f
    }
    /// Every tick. Looks for work every 5 s, and for the owner's hand all the time.
    func awayTick() {
        if agent.away, agent.busy {
            if let h=awayHands, Hands.presses() != h.presses || (Grip.countsMoves != true && Hands.moves() &- h.moves >= Grip.few) { ownerAt=now; ownerBack() }
            else if Away.locked || Away.dark { leaveOpen("The screen was locked or off.") }
            return
        }
        if awayStay != nil, !agent.following { awayEnded() }   // ended some other way
        if !awayIDs.isEmpty, !agent.busy, Away.hand<2 || now-ownerAt<2 {
            let l=awayIDs.compactMap { book.find($0) }.map(Away.news); awayIDs=[]; if !l.isEmpty { show("While you were away:\n"+l.joined(separator:"\n")) }
        }
        guard Away.on, now-awayLook>5, !agent.resting else { return }; awayLook=now
        // After a start Claude Code is only asked whether it is still signed in, as with a request.
        var f=awayFacts(); let e=Away.pick(book.jobs,by:assistantNow)
        if e != nil, !connected, brain == .claude, claude.state == .notChecked, planKept, link.online, f.quiet>=Away.rest { connect(claudePath,false); return }
        awayWhy=Away.waits(f) ?? ""; guard awayWhy.isEmpty, let e else { return }
        f.awake=Away.awake; if let w=Away.waits(f) { awayWhy=w; return }   // asked last, it is the slowest
        if book.current != e.job { agent.forget() }; book.visit(e.job); book.tries(e.errand.id); if !awayIDs.contains(e.errand.id) { awayIDs.append(e.errand.id) }
        Diary.note("task","the owner is away: goes on with an open task, try \((e.errand.tries ?? 0)+1), \(f.left) requests left today")
        awayHands=(Hands.presses(),Hands.moves()); awayStay=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleDisplaySleepDisabled],reason:"Working on an open task")
        agent.start(Away.request(e.errand),away:min(Away.rounds,f.left)) { _,_ in }
        if !agent.busy { awayEnded() }
    }
    // MARK: work that another assistant has
    /// Looks again at a chat the owner's work was given to. Only while Talk is on, only what was handed over since then, and never while the owner speaks or uses
    /// the mouse or keyboard. The pointer is one: nothing else runs meanwhile, and the owner's next words make it stand back at once.
    func followTick() {
        guard !followIDs.isEmpty, !agent.busy, now-followLook>1 else { return }; followLook=now
        guard phase == .listening else { return }   // Stop empties the list; a restart of the speech part does not
        guard let e=FollowUp.pick(book.jobs,ids:followIDs,by:assistantNow) else {
            for id in followIDs { guard let f=book.find(id), f.state == .waiting, let h=f.hand else { followIDs.remove(id); continue }
                if h.looks>=FollowUp.looks { followIDs.remove(id); Diary.note("task","looked often enough at handed-over work, no more by itself"); show(FollowUp.tired(f)) } }
            return
        }
        var f=FollowUp.Facts(); f.go = agent.mode == .go; f.hold=awayHold; f.resting=agent.resting
        f.ready=connected && planOK && link.online && agent.readAny == true && AXIsProcessTrusted() && CGPreflightPostEventAccess()
        f.asking=agent.card != nil || planCard || backCard || recover != nil; f.busy=remoteBusy || screen.busy || queue.paused || !queue.items.allSatisfy { $0.state != .ready && $0.state != .sending }
        f.speaking = !finalWords.isEmpty || !draft.isEmpty || flushing; f.hand=Away.hand; f.said=now-max(ownerAt,lastReplyAt); f.dark=Away.locked || Away.dark; f.left=Away.daily-Away.used
        let w=FollowUp.waits(f); if let w, w != followWhy { Diary.note("task","a look at handed-over work waits: \(w)") }; followWhy=w ?? ""
        guard w == nil else { return }
        if book.current != e.job { agent.forget() }; book.visit(e.job); book.handOff(e.errand.id) { $0.looks += 1; $0.due=Date().addingTimeInterval(FollowUp.wait($0.looks)) }
        Diary.note("task","looks again at handed-over work, time \((e.errand.hand?.looks ?? 0)+1), \(f.left) requests left today")
        awayHands=(Hands.presses(),Hands.moves()); paint("checking \(e.errand.hand?.place ?? "that chat")"); hintAt=now   // on the bar: an answer the owner may still be reading stays
        agent.start(FollowUp.request(e.errand),away:min(FollowUp.rounds,f.left),follow:true) { _,_ in }
        if !agent.busy { followEnded() }
    }
    /// What it found stays on screen. The conversation that was open before is open again, and the owner can go on without the name.
    func followEnded() {
        awayHands=nil; let e=book.errand; if let e, e.state != .waiting || e.hand == nil || e.needs != nil { followIDs.remove(e.id) }
        let news=e.map { $0.state != .waiting || $0.needs != nil } ?? false
        if news { outcome=e?.state == .done ? "Done" : "Waiting for you"; turns.talk(at:now,for:Turns.followUp) }
        book.back(); agent.forget()
    }
    /// Stop: also nothing by itself after that, until the next request. The hand on its way to Stop already made riftdrive stand back, so a Stop shortly after it still ends that task.
    func holdAway() {
        if agent.busy { awayHold=true }; followIDs=[]
        if let b=awayBack, now-b.at<15 { awayHold=true; book.stop(b.id); Diary.note("task","stopped by the owner just after standing back") }
        awayBack=nil
    }
    func ownerBack() {
        if agent.following, agent.busy { Diary.note("task","the owner speaks or moves: the look at handed-over work waits"); agent.standBack("The owner needed the Mac, so this look was put off.")
            if let e=book.errand, e.hand != nil { book.close(.waiting); book.handOff(e.id) { $0.looks=max(0,$0.looks-1); $0.due=Date().addingTimeInterval(20) } }; followEnded(); return }
        guard agent.away, agent.busy else { return }; awayBack=book.errand.map { ($0.id,now) }; Diary.note("task","the owner is back: stands back"); agent.standBack("The owner came back, so riftdrive stopped working on this by itself."); awayEnded() }
    /// The conversation that was open before is open again.
    func awayEnded() { if let s=awayStay { ProcessInfo.processInfo.endActivity(s); awayStay=nil }; awayHands=nil; outcome=""; lastSay=""; show(""); book.back(); agent.forget() }

    /// `from`: when the first word was said. Recognition can finish seconds later, on another question.
    func spoken(_ q:String,from:Double?) {
        heardFrom=from; defer { heardFrom=nil }
        let said=Turns.words(q).joined(separator:" ")
        let answer=Turns.answer(Turns.words(q)) ?? (agent.waitingStep.map { Turns.echoes(q,step:$0.words) } == true ? .yes : nil)
        if answer != nil, asking != nil, !belongs(from) { paint("that was said before this question came up, please say it again"); return }
        if backCard, let answer { _ = decide(answer != .no,from:from,by:.voice); return }
        if recover != nil, agent.card==nil, let answer { if answer == .no { _ = decide(false,from:from,by:.voice) } else { paint("going on with that task needs a click") }; return }
        if planCard, answer != nil { paint("using your plan needs a click"); return }   // spending is never approved by voice
        if let card=agent.card, let answer {
            switch (answer,card) {
            case (.no,_): if decide(false,from:from,by:.voice) { paint("Skipped") }
            // Letting an app be read needs the app's own name, so a stray "yes" in the room is not enough.
            case (.allow,.app(let app)):
                let want=Turns.words(app), got=Set(Turns.words(said))
                if !want.isEmpty, want.allSatisfy({ got.contains($0) }), decide(true,from:from,by:.voice) { paint("Allowed for this task") } else { paint("say “allow \(app)”, or click") }
            case (.yes,.app(let app)): paint("say “allow \(app)”, or click")
            case (_,.step(_,nil)),(_,.paused): if decide(true,from:from,by:.voice) { paint("Going ahead") }
            // Heard, and the question stays as it is. A voice does not prove who is speaking.
            default: cardNote="I heard you. This step needs your own click or typing “do it”, because a voice nearby could say the same."; paint("needs your click")
            }
            return
        }
        if pause(q) { return }
        if agent.correct(q,first:quick(q),doubt:overheard) { paint("Correction noted · ",q); return }
        if !link.online && Reply.local(q,installed:{ Agent.app($0) != nil })==nil {
            if let said=Mind.command(q,routine:{ mind.routine($0) != nil },task:{ book.named($0) != nil }), ![.resume(nil)].contains(said) { if case .run=said {} else { _ = memory(said); return } }
            // Clearly heard and never sent, so it can go out when the connection is back.
            if Secrets.found(q) { paint("Not saved · it looks like a password or key") }
            else if let issue=queue.add(q,voice:true,approve:true) { paint("Not saved · "+issue) } else { if let k=queue.items.last?.key { waitingSince[k]=now }; show("You are offline. I will send that when the internet is back."); paint("Offline · saved") }
            return
        }
        if handsFree, submit(q,voice:true) { paint(""); turns.talk(at:now,for:6); return }   // a pause mid-sentence: the rest joins this request. If not taken, it stays as a draft below
        if turns.keep(q) {
            if entry.stringValue.isEmpty { fill(); face.write(focus:false); paint("Check it, then Send") } else { paint("Draft waiting in the menu · ",turns.request) }
        } else if let issue=park(q) { paint("Draft full · "+issue) } else { paint("Not sent · kept under Tasks > Review Conversations · ",q) }
    }

    /// What the bar says, from what is true now. Every tick, and at once when the task loop changes its state, so a step shows as it begins
    /// instead of up to a tenth of a second later.
    func paintFace() {
        let on=isLive; if wasLive && !on { settleUntil=now+0.7 }; wasLive=on
        var f=DiveFace.Facts(); f.steps=showSteps
        // Your words as they are heard, so it is plain at once that riftdrive is hearing you. Only what was kept as your voice, and never a password.
        if handsFree, phase == .listening { let h=(finalWords+" "+draft).trimmingCharacters(in:.whitespaces); if !h.isEmpty, !Secrets.found(h) { f.hearing=DiveFace.tail(h) } }
        f.listening = phase == .listening; f.checking = phase == .checking; f.starting = phase == .starting; f.stopping = phase == .stopping; f.level=level
        if handsFree && f.listening && !agent.busy { f.hint = now-hintAt<4 && !hint.isEmpty ? hint : Turns.idleHint(known:ownerLevel != nil,open:turns.open(at:now),warm:plainOK,other:Turns.rival(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")) }
        else if f.listening && now-hintAt<4 { f.hint=hint }
        // The bar names the work, not riftdrive's own state: the task in hand, then what is done for it. A password that was said is not put up there.
        if agent.busy, !agent.light { let g=book.errand?.goal ?? agent.asked; f.task=Secrets.found(g) ? "" : DiveFace.short(g) }
        if agent.state == .thinking { f.asking=agent.light ? "Checking if that was for me" : "Working"; f.assistant=agent.assistant; f.slow=SubscriptionClient.isSlow(now-agent.since) }
        f.looking = agent.state == .looking ? (agent.working.isEmpty ? "the app in front" : agent.working) : ""; f.acting = agent.state == .acting; f.yielding = agent.yielding; f.doing = f.acting ? agent.working : ""; f.yourTurn = agent.busy && agent.state == .waiting
        if case .paused = agent.card { f.paused=true }; if agent.resting, agent.busy { f.paused=true }
        f.connecting=remoteBusy && agent.state != .thinking
        f.choosing=screen.model.phase == .choosing || screen.model.phase == .review; f.recording=screen.capturing && screen.model.use == .record; f.watching=screen.capturing && screen.model.use == .observe
        let waiting=queue.items.isEmpty || agent.busy || planCard ? "" : "Not sent yet · "+queueStatus()
        f.outcome=waiting.isEmpty ? (voice.isEmpty ? outcome : voice) : waiting
        if screen.model.phase == .stuck { f.alert=screen.status }
        face.connectWord(useOwn || useGrok || keyed != nil ? "Set up…" : useGPT ? (gpt.state == .signingIn ? "Signing in…" : "Sign in…") : claude.state == .checking ? "Checking…" : claude.state == .signingIn ? "Signing in…" : claude.state == .signedOut ? "Sign in…" : claude.state == .missing ? "Set up…" : "Connect",on:!remoteBusy)
        face.show(DiveFace.make(f),connected:connected)
    }
    @objc func tick() {
        // A long gap means the app was stuck, which feels like lost clicks. macOS sleep is not counted in this clock.
        if let h=handCheck, now>h.until {
            handCheck=nil; let n=Hands.presses() &- agent.ownPresses, m=NSEvent.mouseLocation, by=intruder.flatMap { NSRunningApplication(processIdentifier:$0.0)?.localizedName } ?? ""
            let r=HandCheck(real:Hands.pressed(n,since:h.start) ? n &- h.start : 0,moved:hypot(m.x-h.from.x,m.y-h.from.y)>4,other:by)
            Diary.note("action","takeover check: real \(r.real), moved \(r.moved), other program \(!by.isEmpty)"); show(r.words)
        }
        if tickAt>0, now-tickAt>1.5 { Diary.note("app",String(format:"stalled for %.1f s",now-tickAt),bad:true) }
        briefIfDue()
        // Short stalls are what makes the bar feel sluggish. Counted here, written to the log when a task ends.
        if tickAt>0, now-tickAt>0.25 { stalls += 1; stallMost=max(stallMost,now-tickAt) }
        tickAt=now
        let world="displays \(NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator:" ")), control \(AXIsProcessTrusted() ? "on" : "off"), clicks and keys \(CGPreflightPostEventAccess() ? "on" : "off"), network \(link.online ? "on" : "off"), mode \(agent.mode)"
        if world != facts { facts=world; Diary.note("mac",world) }
        if !unsure.isHidden && turns.offered(at:now)==nil { paint(live.0,live.1) }
        // Anything still waiting when the connection drops needs one click to go out again.
        let ready=queue.items.filter { $0.state == .ready }
        for i in ready where waitingSince[i.key]==nil { waitingSince[i.key]=now }
        if !link.online {
            if wasOnline { wentOff=now; wasOnline=false; lostTold=false }
            if !lostTold, agent.state == .thinking, now-wentOff>1 { lostTold=true; show("The internet connection dropped while \(agent.assistant) was answering. The task is saved. This request will not be sent twice.") }
            if !ready.isEmpty { needsResume=true }
        } else if !wasOnline {
            wasOnline=true
            if needsResume, !ready.isEmpty {
                let alone=Reconnect.alone(ages:ready.map { now-(waitingSince[$0.key] ?? 0) },attempts:ready.map(\.attempt))
                Diary.note("task","back online after \(Int(now-wentOff)) s, \(ready.count) never sent, \(alone ? "sending" : "asking")")
                needsResume=false; backCard = !alone; if alone { queue.resume() }
            }
            // Something that may have been sent is only pointed out.
            if doubtful { doubtful=false; show("Back online. One request may have been sent before the connection dropped, so it was not repeated. Say “continue” to pick the task up.") }
        }
        if queue.items.contains(where:{ $0.state == .uncertain }), !link.online { doubtful=true }
        if !agent.busy, queue.items.contains(where:{ $0.state == .review || $0.state == .uncertain }) { shelve() }
        if backCard && ready.isEmpty { backCard=false }
        if waitingSince.count>200 { waitingSince=[:] }
        if needsResume && !queue.items.contains(where:{ $0.state == .ready }) { needsResume=false }
        pump(); awayTick(); followTick()
        if quitting && (screenDone || now>quitBy) && (phase == .idle || now>deadline) { reply(); return }
        if !agent.busy { followAccess() }
        if gptNext && phase == .idle { gptNext=false; connectGPT() }
        paintCard(); face.remember(); followTone()
        learner.tick(at:now,idle:!agent.busy && !remoteBusy && agent.card==nil && !planCard && !backCard && queue.items.allSatisfy { $0.state != .ready && $0.state != .sending })
        if agent.busy, now-asideAt>0.7 { asideAt=now; face.stepAside() }
        // The screen is the only place a reply appears, so it stays long enough to read, then clears during a conversation.
        if agent.busy { shownAt=max(shownAt,now) }
        if shownAt>0, !agent.busy {
            let life=replying ? Fade.after(shownText) : max(30,Double(shownText.count)/10)
            if replying, face.bubble.inUse || agent.card != nil || NSWorkspace.shared.isVoiceOverEnabled { shownAt=max(shownAt,now-life+3) }   // being read
            else if now-shownAt>life, replying || phase == .listening { show(""); shownAt=0 }
        }
        paintFace()
        switch phase {
        case .listening:
            update(); guard phase == .listening else {return}
            if AVCaptureDevice.authorizationStatus(for:.audio) != .authorized || engine?.isRunning != true { halt("Microphone stopped or access lost") }
            else if now-lastBuffer>3 { halt("Input stalled · mic off") }
            else if flushing && now>deadline { useDraft(); if phase == .listening { renew("finishing a phrase took over 6 s") } }
            // A short steady "stop" counts before the phrase is final. The wait lets "stop the timer" finish.
            else if !draft.isEmpty && now-lastChange>0.4 && Turns.isStop(finalWords+" "+draft) { spokenStop(finalWords+" "+draft); finishPhrase() }   // finished, so the next words do not join "stop"
            else if let s=ear.due(at:now) { spokenStop(s); finishPhrase() }
            else {
                // Only in Hands-Free with the owner's level known: quieter than their voice by a clear margin, for the whole time.
                let heard=handsFree ? wordEnd.flatMap { e in mineLevel.flatMap { Pace.hush(loudness,after:e,below:$0-Pace.under) } } : nil
                if let heard, heard>Pace.silence, now-lastChange<=Pace.silence { bySound=true }
                switch Pace.next(draft:!draft.isEmpty,words:!finalWords.isEmpty,flushing:flushing,quiet:now-lastChange,heard:heard,finished:finishedAt.map { now-$0 },
                                 unfinished:{ handsFree && Turns.dangling(finalWords+" "+draft) },
                                 command:{ handsFree && !agent.busy && agent.mode != .chat && Reply.local((finalWords+" "+draft).trimmingCharacters(in:.whitespaces),installed:{ Agent.app($0) != nil }) != nil }) {
                case .finish: finishPhrase()
                case .route: routeFinal()
                case .wait: break
                }
            }
        case .starting,.checking: if now>=deadline { halt("Speech setup timed out · mic off") }
        case .stopping: if now>=deadline { voice="Mic off · cleanup still pending" }
        case .idle: break
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        leaveOpen("riftdrive was quit."); quitting=true; quitBy=now+8; reset(); link.stop(); history.flush(); book.flush(wait:true)
        // Does not depend on the main thread: if macOS holds a call forever, riftdrive still quits.
        DispatchQueue.global().asyncAfter(deadline:.now()+12) { _exit(0) }
        if phase != .idle { halt("") }
        Task { await self.screen.finish(); self.screenDone=true }   // a recording gets a few seconds to finish
        return .terminateLater
    }
}
