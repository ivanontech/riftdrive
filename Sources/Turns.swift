import Foundation

// Sorts finished phrases into two local drafts. Neither is ever sent from here:
// `request` waits for Use final, an unsure phrase waits for a click and expires.
//
// The only positive signal is the spoken name, or one phrase begun right after
// Talk. This is NOT background rejection or speaker identification. Text cannot
// tell the owner from a television, a guest or talk to the cat, so everything
// unnamed is unsure, including the owner's own follow-ups.
struct Turns {
    var context = ""
    var pending = ""
    var ticket = 0
    var waiting = false
    private(set) var request = ""
    private var unsureText = "", unsureAt = -1.0, nextUntil = -1.0

    static let nextWindow = 8.0     // s after the bare name or Talk in which one phrase may begin without the name
    static let unsureLife = 30.0    // s an unsure phrase can still be added
    static let sendLimit = 4000     // UTF-8 bytes, same bound as typed()
    /// The new name, the old one, and how the recogniser may write them.
    static let called = ["open dive","opendive","rift drive","riftdrive","riff drive","riffdrive","rift dive","riftdive"]
    static let name = #"(?i)^\s*(?:(?:hey|ok|okay)[, ]+)?(?:open\s?dive|rift\s?drive|riff\s?drive|rift\s?dive)\b[\s,.!?:-]*"#

    /// Said to another assistant by name. Never acted on, not even as Stop.
    static func forOther(_ text:String) -> Bool {
        text.range(of:#"(?i)^\s*(?:(?:hey|ok|okay|no|and)[, ]+)*(?:sky\s?dive|siri|alexa|cortana|(?<=hey |hey, |ok |okay )(?:google|hermes))\b"#,options:.regularExpression) != nil
            || text.range(of:#"(?i),\s*(?:sky\s?dive|siri|alexa)[\s.!?]*$"#,options:.regularExpression) != nil
    }
    /// The owner also calls it by its model. That counts as a name only in front of a request, so talk about the model does not.
    var alias = true
    private func called(_ raw:String,busy:Bool) -> String? {
        guard alias, let m=raw.range(of:#"(?i)^\s*(?:(?:hey|ok|okay)[, ]+)?(?:opus|claude)\b[\s,.!?:-]+"#,options:.regularExpression) else { return nil }
        let rest=String(raw[m.upperBound...]); if ["is","s","was","are","has","does","did","says","said"].contains(Turns.words(rest).first ?? "") { return nil }   // about it, not to it
        return Turns.isRequest(Turns.words(rest),busy:busy) ? rest : nil
    }
    enum Decision: Equatable { case ignore, summoned, stop, ask(String), unsure(String), more; var taken:Decision { if case .unsure(let s)=self { return .ask(s) }; return self } }   // more: clearly unfinished, waiting for the rest

    /// began: when the phrase started, so a long sentence is not judged by when it ended.
    mutating func hear(_ text:String, began:Double?=nil, at time:Double) -> Decision {
        let raw = text.trimmingCharacters(in:.whitespacesAndNewlines)
        let said = Turns.words(raw)
        if said.isEmpty || Turns.forOther(raw) { return .ignore }
        if Turns.isStop(raw) { return .stop }
        if let rest=called(raw,busy:false) { nextUntil = -1; return .ask(rest) }
        if let match = raw.range(of:Turns.name,options:.regularExpression) {
            let rest = String(raw[match.upperBound...])
            let asked = Turns.words(rest)
            if asked.isEmpty { nextUntil=time+Turns.nextWindow; return .summoned }
            nextUntil = -1
            if asked == Turns.words(unsureText) { unsureText="" }   // repeated with the name
            return .ask(rest)
        }
        if Turns.isAside(said) { return .ignore }
        if (began ?? time) <= nextUntil { nextUntil = -1; return .ask(raw) }
        unsureText=raw; unsureAt=time
        return .unsure(raw)
    }
    /// Talk was pressed: the next phrase needs no name, whoever says it.
    mutating func talk(at time:Double,for seconds:Double=Turns.nextWindow) { nextUntil=time+seconds }
    /// True while the next phrase needs no name.
    func open(at time:Double) -> Bool { time <= nextUntil }
    static let followUp = 20.0      // s after Talk or a reply in which the owner may go on without the name

    /// Adds addressed text to the request. False if it would exceed what Send accepts; nothing is trimmed.
    mutating func keep(_ text:String) -> Bool {
        let joined = request.isEmpty ? text : request+" "+text
        guard joined.utf8.count <= Turns.sendLimit else { return false }
        request=joined; return true
    }
    mutating func takeRequest() -> String { let text=request; request=""; return text }
    func offered(at time:Double) -> String? {
        if unsureText.isEmpty || time-unsureAt > Turns.unsureLife { return nil }
        return unsureText
    }
    /// The Add unsure click. Moves the phrase into the request; it still needs Use final and Send.
    mutating func addUnsure(at time:Double) -> Bool {
        guard let text = offered(at:time) else { return false }
        guard keep(text) else { return false }
        unsureText=""; return true
    }

    // MARK: Hands-free: was that meant for riftdrive?
    // Judged on this Mac from three things: how loud it was next to the owner's own voice, whether it sounds like a
    // request, and whether riftdrive had just answered. It does not know WHO is speaking. A loud television
    // that asks a question can still pass, which is why risky steps keep needing a click.
    static let quieter = -8.0       // dB below the owner's usual level that counts as background
    /// `loud` is dB relative to the owner's usual level, nil until that is known. `card` is true while a question waits on screen.
    /// `crowded`: somebody else keeps talking, see Crowd. `around`: others are heard. Left out, the room counts as quiet, which is the harder case.
    /// `alone`: nobody else as loud has said anything lately, see OwnLevel. It matters only while `loud` is nil, when the owner's level is not known.
    /// `other`: another assistant is the app in front, see `rival`.
    /// `familiar`: as loud as the owner was in an earlier Talk, see OwnLevel. It counts like the time right after Talk, and only while `loud` is nil.
    mutating func sort(_ text:String, began:Double, at time:Double, loud:Double?, busy:Bool, card:Bool,crowded:Bool = false,about:About? = nil,since:Double? = nil,around:Bool = false,alone:Bool = true,other:Bool = false,learning:Bool = false,familiar:Bool = false,guess:Bool = false,mine:Bool = false) -> Decision {
        guessed=false
        let d=judge(text,began:began,at:time,loud:loud,busy:busy,card:card,crowded:crowded,about:about,since:since,around:around,alone:alone || (loud==nil && familiar),other:other,familiar:loud==nil && familiar); prompts=false; missed=false
        if case .ask=d { askedText=""; asks=0; heldAt = -1000 }
        let engaged = busy || (since ?? Turns.long) < Turns.warm, fresh = since == nil && began <= nextUntil
        // A quiet voice while the owner is working with riftdrive, in a room where nobody else is heard: the assistant judges it. It used to be dropped as
        // background, and the owner had to speak up.
        if case .ignore=d, why=="quiet", guess, mine, alone, engaged, !card, !other, !crowded, !around, let loud, loud >= Turns.back, time-elseAt > Turns.elseLife {
            let w=Turns.words(text); if (2...25).contains(w.count), !Turns.broadcast(w), !Turns.room(w) { guessed=true; askedText=""; asks=0; heldAt = -1000; return .ask(text.trimmingCharacters(in:.whitespacesAndNewlines)) }
        }
        guard case .unsure=d, !checks else { return d }
        // "Others keep talking" counted every word that was heard, also a television clearly quieter than the owner and the owner's own words that were held
        // back. With a television on it was always true, so nothing was asked, nothing was said on the bar and nothing was judged. Now it is the
        // loudness that tells: nobody else about as loud as this voice has been talking, see OwnLevel.alone.
        let noisy = around && !(alone && (loud ?? -100) >= Turns.close) && !mine
        // Long talk from close by, or words only people say to each other: the owner is talking to somebody else. For a while nothing is guessed.
        let said=Turns.words(text), personal=why=="sounds like for a person" && !About.softly(said)
        // Words people say to each other, while the owner is in the middle of working with riftdrive: a list of words cannot tell "did you get that one" said to
        // riftdrive from the same said to a friend. It used to hold them back, ask the owner, and hold back everything else for a minute and a half. Now the
        // assistant judges them, without the screen. Later than three minutes after a reply they stay on this Mac, as before.
        let warmly = personal && (busy || (since ?? Turns.long) < Turns.warm)
        if (loud ?? -100) >= Turns.close, said.count>Turns.longest || (personal && !warmly) { elseAt=time }
        // Without the name, in a conversation or up to half an hour after the last reply: the assistant is asked whether it was meant for it, without the
        // screen, instead of dropping the words. Only the owner's own loudness, a short sentence, nobody else talking, no question on screen.
        // Not held up by a running task: it is asked about when the task is over. Nor by "he" or "I said", which the owner says as often as a film does.
        // A little quieter than usual counts only as the louder voice of two: with a quieter television running it is known which one the owner is. In a
        // quiet room a voice 5 dB down may as well be a television alone.
        // Since 0.23.14, while the owner is working with riftdrive (a task runs, or the last reply is under three minutes old), more is judged instead of
        // answered with "heard you, but did nothing": a voice a little quieter than usual in a room where nobody else is heard, one word, a request that
        // was "not close", and a voice as loud as in earlier sessions whose level is not confirmed yet. The same right after Talk, before any reply.
        let known = loud ?? (familiar || mine ? 0 : -100), single = alone || mine
        // Words that sound like said to a person keep the stricter loudness: from a quieter voice they are more likely a phone call.
        let floor = (engaged || fresh) && !around && why != "sounds like for a person" ? Turns.quieter : around && alone ? Turns.close : Turns.closest
        let held = why=="plain statement" || (why=="sounds like for a person" && (!personal || warmly)) || ((engaged || fresh) && (why=="not close" || (loud==nil && (familiar || mine) && why=="your voice level is not known yet")))
        if guess, !card, !other, !crowded, !(around && !(single && known >= Turns.close)), loud != nil || !around || mine, single, known >= floor, ((engaged ? 1 : 2)...Turns.longest).contains(said.count), !Turns.broadcast(said), !Turns.room(said),
           busy || fresh || (since ?? Turns.long) < Turns.long, time-elseAt > Turns.elseLife, held { guessed=true; askedText=""; asks=0; heldAt = -1000; return d.taken }
        // Asking "was that for me?" after every sentence somebody says is noise. A request or an answer always gets the question. A plain sentence
        // gets it once a minute, so the owner is not left without a sign, and never while they talk to another assistant.
        let w=Turns.words(text), plain=Turns.shape(w,busy:busy)==0 && !(card && Turns.answer(w) != nil)
        // While it is not learned how loud the owner is, every sentence held back gets the question, because a "yes" is what teaches it. Six times at most,
        // then once a minute again, and not while others keep talking.
        let eager = learning && !around && !crowded && asks<Turns.mostAsks && time-plainAt>=Turns.askEvery
        // The owner's own loudness, nobody else talking, and the second short sentence in a row that was held back: somebody is trying again. Three questions
        // at most until something is taken, then once a minute again.
        let close = !noisy && !crowded && !other && w.count<=25 && (loud ?? -100) >= Turns.closest
        let retry = close && time-heldAt<=Turns.retryLife && asks<Turns.mostRetries && time-plainAt>=Turns.askEvery
        prompts = !plain || (!card && !other && (eager || retry || time-plainAt>=Turns.plainEvery)); if prompts, plain, eager || retry { asks += 1 }
        // Everything else held back from close by gets a line on the bar. It asks nothing, a "yes" to it takes nothing, and it is not shown while others
        // keep talking. Without it the bar went on saying "just talk" while the owner's words were dropped, and he spoke louder and louder.
        missed = !prompts && !card && !noisy && !crowded && (loud.map { $0 >= Turns.close } ?? true)
        if close { heldAt=time }
        if prompts { askedText=unsureText; askedAt=time; if plain { plainAt=time } }
        return d
    }
    /// True when the phrase just held back is worth the question on screen. Only then does a "yes" take it, and it takes that phrase, not a later one.
    private(set) var prompts=false
    /// Taken only so that the assistant can judge it, see above. No loudness is learned from it.
    private(set) var guessed=false
    private var elseAt = -1000.0
    static let long = 1800.0, elseLife = 90.0, longest = 60
    /// The assistant said it was for somebody else. Not asked again at once: each time costs a request.
    mutating func notMine(at time:Double) { elseAt=time }
    /// The assistant took up a sentence after that, so the owner is back with riftdrive. Until 0.23.14 test 2 one "not for me", also about a word of the
    /// television, kept him from being asked about for a minute and a half, however much he and riftdrive had talked since.
    mutating func forMe() { elseAt = -1000 }
    func guesses(at time:Double) -> Bool { time-elseAt > Turns.elseLife }
    /// Held back without that question. The bar says so.
    private(set) var missed=false
    private var askedText="", askedAt = -100.0, plainAt = -1000.0, asks=0, heldAt = -1000.0
    static let retryLife = 20.0, mostRetries = 3
    static let mostAsks = 6, askEvery = 5.0
    static let plainEvery = 60.0
    /// Another assistant the owner may be speaking to.
    static func rival(_ bundle:String) -> Bool { ["com.openai.","com.anthropic."].contains { bundle.lowercased().hasPrefix($0) } }
    /// The last phrase only asked whether it is heard. riftdrive answers that itself on the bar.
    private(set) var checks=false
    /// "Testing the mic here, can you hear me?" Held back before as something said to a person, so riftdrive kept silent when asked whether it hears.
    /// The whole phrase must be about that: "yeah I'm still here, can you hear me now" is somebody on the phone.
    static func micCheck(_ said:[String]) -> Bool { said.count<=14 && said.joined(separator:" ").range(of:micWords,options:.regularExpression) != nil }
    private static let micWords:String = {
        let name="(rift ?drive|riff ?drive|rift ?dive|open ?dive)", count="( (testing|one|two|three|1|2|3|123))*"
        let part="(testing\(count)( (the |my |your |this )?(\(name) )?(mic|mike|microphone)| \(name))?( here| again)?|mic (check|test)\(count)|(can|could|do|did) you (still )?hear me( now| okay| at all)?|why (can|could|do|don|won) (t )?you (not )?(still )?hear me( now| at all)?|are you (there|listening|hearing me)|you ((re|are) not|aren t) (answering|responding|listening|hearing)( to)?( me)?)"
        return "^((hey|hi|hello|ok|okay|so|um|uh|well|yo|dude|bro|man|\(name)) )*\(part)( (and )?\(part))*( (please|dude|bro|man|\(name)))*$"
    }()
    /// What the bar says to that. While the owner's level is not known, the name is what always works, and it teaches the level.
    /// `ready`: a plain sentence would be taken now. "Go ahead" was wrong three minutes after the last reply.
    static func heardYou(known:Bool,ready:Bool = true) -> String { known && ready ? "yes, I can hear you. Go ahead" : "yes, I can hear you. Start with “riftdrive”" }
    /// What the bar says while it listens. "Just talk" was wrong once the time after Talk had passed and the owner's level was still not known.
    /// The same with the level known: three minutes after the last reply a plain sentence is held back, and while another assistant is in front as well.
    static func idleHint(known:Bool,open:Bool,warm:Bool = true,other:Bool = false) -> String { other ? "start with “riftdrive”" : open || (known && warm) ? "just talk" : known ? "ask me, or start with “riftdrive”" : "start with “riftdrive”" }
    static func missedHint(other:Bool) -> String { other ? "heard you. Another assistant is in front, so start with “riftdrive”" : "heard you, but did nothing. Say it again, or start with “riftdrive”" }
    /// Instead of "was that for me?". riftdrive never asks the owner that: it decides, and says how to go on if it was wrong.
    static let againHint = "heard you, but did nothing. Say it again and I take it"
    private mutating func judge(_ text:String, began:Double, at time:Double, loud:Double?, busy:Bool, card:Bool,crowded:Bool,about:About?,since:Double?,around:Bool,alone:Bool,other:Bool,familiar:Bool) -> Decision {
        why=""; checks=false
        var raw=text.trimmingCharacters(in:.whitespacesAndNewlines), said=Turns.words(raw)
        if said.isEmpty || Turns.forOther(raw) { return .ignore }
        if let rest=called(raw,busy:busy) { unsureText=""; nextUntil = -1; return .ask(rest) }
        if Turns.isStop(raw) { return .stop }     // from anyone: stopping is always safe
        if raw.range(of:Turns.name,options:.regularExpression) != nil { return hear(raw,began:began,at:time) }   // the name still works
        let far = loud.map { $0 < Turns.quieter } ?? false
        // Answered on the bar and nothing else: not sent, not kept for a "yes" or a repeat, no level learned, no time without the name opened.
        // So it does no harm when a television or somebody on the phone says it.
        if !far, Turns.micCheck(said) { checks=true; why="microphone check"; return .unsure(raw) }
        if card, let yes=Turns.answer(said) {
            // A question is on screen, so a plain answer counts even before the owner's level is known. A quiet one counts when repeated.
            if !far || offered(at:time).flatMap({ Turns.answer(Turns.words($0)) }) == yes { unsureText=""; return .ask(raw) }
            unsureText=raw; unsureAt=time; return .unsure(raw)
        }
        if Turns.isAside(said) { return .ignore }
        // A question is waiting. Talk nearby must not count as a correction, because that would withdraw the question.
        if card, !far, stub.isEmpty, Turns.shape(said,busy:busy) < 2, !["no","actually","instead","wait","wrong","not"].contains(said[0]) { unsureText=raw; unsureAt=time; return .unsure(raw) }
        // "I want you to" ... "make a presentation": the rest belongs to it, unless it came from far away.
        var joined=false
        if !far, !stub.isEmpty { if began <= stubAt+Turns.stubLife, !Turns.broadcast(said) { raw=stub+" "+raw; said=Turns.words(raw); joined=true }; stub="" }
        let again = same(said,at:time), open = joined || began <= nextUntil || familiar, near = loud.map { $0 >= Turns.close } ?? open
        // What was added in 0.23.6 is a weaker sign than the older rules, so it counts only from close by. From farther away it is as before: nothing.
        let sign=Turns.sign(said,busy:busy), shape = sign.weak && !near && !joined ? 0 : sign.shape
        func take() -> Decision { unsureText=""; nextUntil = -1; return .ask(raw) }
        if far {
            // The owner has moved back, or a video runs. A clear request right after a reply counts, and from farther away one that was said twice.
            // Not while others keep talking, and never from farther than this: from across the room the name still works.
            // One quiet sentence may be a video as well, so said once it must be a plain command, see plainly().
            if let loud, loud >= Voices.lowest, !around, !crowded, said.count <= 25, !Turns.broadcast(said), about?.verdict(said,shape:sign.shape) != .elsewhere, (open && loud >= Turns.back && Turns.plainly(said,busy:busy)) || (again && sign.shape >= 1) { return take() }
            why="quiet"; unsureText=raw; unsureAt=time; return .ignore
        }
        // Said twice on purpose.
        if again { return take() }
        // "Yes, that was for you" after "not sure that was for me".
        if !card, !askedText.isEmpty, time-askedAt <= Turns.confirmLife, Turns.confirms(said) { raw=askedText; return take() }
        // Another assistant is in front: a plain sentence is for that one, also in a warm conversation. Taken, it sent that window's text along.
        // Requests, the name, a repeated sentence and a short answer to riftdrive's own question still count.
        if other, !joined, shape==0, !Turns.leadOnly(said), !(open && near && about?.asked == true && said.count<=7) {
            why="another assistant is in front"; unsureText=raw; unsureAt=time; return Turns.broadcast(said) ? .ignore : .unsure(raw)
        }
        // Doors, tools, bags and bodies are for people in the room, however close the voice is. Said twice, or with the name, it still counts.
        if Turns.room(said), about?.shares(said) != true { why="about things in the room"; unsureText=raw; unsureAt=time; return .unsure(raw) }
        // What was just talked about, and signs that a person is meant. Only a cue: it holds words back, it never makes a quiet voice count.
        if let about, !joined, shape<3, about.verdict(said,shape:shape) == .elsewhere { why="sounds like for a person"; unsureText=raw; unsureAt=time; return .unsure(raw) }
        // "Set the table for dinner" from the other end of the room is for the family. From close by, "schedule dinner with my wife" is work.
        if about != nil, !joined, !near, shape==2, About.homely(said) { why="sounds like for a person"; unsureText=raw; unsureAt=time; return .unsure(raw) }
        // Right after Talk nobody knows yet how loud the owner is, and a television sounds as close as the owner. So nothing counts just because it was
        // heard: only a clear request, and while nobody else is talking also a question or words that go on with the conversation.
        if loud == nil {
            if open, !crowded, !Turns.broadcast(said) {
                if Turns.dangling(raw), said.count<=25, Turns.leadOnly(said) || shape>=2 { stub=raw; stubAt=time; return .more }
                let clear = joined || (shape>=2 && said.count<=150 && (alone || Turns.plainly(said,busy:busy)))
                if clear || (alone && said.count<=25 && ((shape==1 && !sign.weak) || about?.shares(said) == true)) { return take() }
            }
            why="your voice level is not known yet"; unsureText=raw; unsureAt=time; return Turns.broadcast(said) ? .ignore : .unsure(raw)
        }
        let fits = about?.verdict(said,shape:shape) == .fits && (loud ?? 0) >= (about?.asked == true && said.count<=7 ? Turns.close : Turns.closest)
        if open, fits, !crowded, said.count<=40, !Turns.dangling(raw), !Turns.broadcast(said) { return take() }
        if said.count <= (shape>=2 ? 150 : 60), !Turns.broadcast(said) {
            if Turns.dangling(raw), said.count<=25, open || shape>=2 || Turns.leadOnly(said), near || shape==3 { stub=raw; stubAt=time; return .more }
            if open {
                // Right after a reply or Talk. Close by, a plain statement counts too, unless it talks about other people like a story does.
                if crowded { if shape==3 || (near && shape>=1) { return take() } }
                else if joined || shape>=2 || (near && shape==1) || ((loud ?? 0) >= Turns.closest && !Turns.story(said)) { return take() }
            } else if loud != nil, said.count <= 40 {
                // Out of the blue. A video can also say "open the door", so a bare command must come from close by.
                if shape==3 || (near && shape>=1) { return take() }
                // The conversation is still warm: a close, plain sentence may go on with it. The assistant judges it before anything happens.
                if let since, since < Turns.warm, !crowded, said.count>=2, fits || ((loud ?? 0) >= Turns.closest && !Turns.story(said)) { return take() }
            }
        }
        why=Turns.broadcast(said) ? "like a broadcast" : shape==0 ? "plain statement" : crowded ? "others talking" : "not close"; unsureText=raw; unsureAt=time
        return Turns.broadcast(said) ? .ignore : .unsure(raw)
    }
    /// Which rule held the last phrase back. Fixed words for the log, never what was said.
    private(set) var why = ""
    static let confirmLife = 15.0    // s after "not sure that was for me" in which a yes takes it
    static func confirms(_ said:[String]) -> Bool {
        said.joined(separator:" ").range(of:#"^(yes|yeah|yep|yes it was|it was|that was( meant)? for you|yes (that|it) was( meant)? for you|i (was|am|m) talking to you|yes i (was|am|m) talking to you|i meant you|yes you)$"#,options:.regularExpression) != nil
    }
    /// How long the owner may go on without the name after a reply: time to read it, and longer when it asked something.
    static func after(_ reply:String) -> Double { min(40,followUp+Double(reply.count)/15+(reply.trimmingCharacters(in:.whitespaces).hasSuffix("?") ? 15 : 0)) }
    static let warm = 180.0      // s after the last reply in which a plain sentence may still belong to the conversation
    /// Another voice was about as loud, so words of both may be in one sentence. It is still taken when it looks like a request or was
    /// repeated; the assistant then asks back if words do not fit. The name is not needed.
    func through(_ text:String,busy:Bool,warm:Bool,about:About?,repeated:Bool) -> Bool {
        let w=Turns.words(text); if repeated { return true }
        guard warm, w.count<=40, !Turns.broadcast(w) else { return false }
        // Sharing a word with the conversation counts; merely being short after a question does not, because a video is often short too.
        return about?.verdict(w,shape:Turns.shape(w,busy:busy)) != .elsewhere && (Turns.shape(w,busy:busy)>=2 || about?.shares(w) == true)
    }
    mutating func doubt(_ text:String,at time:Double) { unsureText=text; unsureAt=time; askedText=text; askedAt=time }   // so saying it again is recognised
    /// The assistant did nothing with it. Saying it again takes it; a "yes" does not, because nothing was asked.
    mutating func remember(_ text:String,at time:Double) { unsureText=text; unsureAt=time }
    func repeats(_ text:String,at time:Double) -> Bool { same(Turns.words(text),at:time) }
    static let close = -5.0, closest = -3.0, back = -11.0, stubLife = 8.0
    private var stub = "", stubAt = -1.0
    /// How much it sounds like something said to an assistant. 3: "can you ...", 2: a command, 1: a question or a wish, 0: neither.
    static func shape(_ said:[String], busy:Bool) -> Int { sign(said,busy:busy).shape }
    /// `weak`: only the rules added in 0.23.6 say so.
    static func sign(_ said:[String], busy:Bool) -> (shape:Int, weak:Bool) {
        var w=said[...]
        while let f=w.first, ["so","um","uh","ok","okay","hey","now","and","then","also","well","alright","right","yes","yeah","no","actually"].contains(f), w.count>1 { w=w.dropFirst() }
        let polite = w.first=="please" || (said.last=="please" && said.count>1)
        if w.first=="please" { w=w.dropFirst() }
        for lead in [["can","you"],["could","you"],["would","you"],["will","you"],["i","want","you","to"],["i","need","you","to"],["i","d","like","you","to"],["i","would","like","you","to"],["go","ahead","and"]] where w.starts(with:lead) {
            var rest=w.dropFirst(lead.count); if rest.first=="please" { rest=rest.dropFirst() }
            if ["believe","imagine"].contains(rest.first ?? "") { return (0,false) }
            return rest.isEmpty ? (0,false) : isRequest(Array(rest),busy:busy) ? (3,added.contains(rest.first ?? "")) : (1,false)
        }
        if story(Array(w)), !polite { return (0,false) }
        let verb = w.first.map { !["what","what's","who","where","when","why","how","which","is","are","do","does","did","should","was","were"].contains($0) } ?? false
        if isRequest(Array(w),busy:busy) { return (verb ? (polite ? 3 : 2) : 1, added.contains(w.first ?? "")) }
        if w.count>=2, w.count<=6, polite { return (1,true) }      // "slower please"
        // Sentences about other people are theirs, not the owner's wish.
        let others = !Set(w).isDisjoint(with:["he","she","him","her","they"])
        // The request comes after its reason: "my hours are seven to three, can you update my calendar".
        for i in w.indices.dropFirst(2) where w[i...].count >= 3 {
            let two=Array(w[i...].prefix(2)); if [["can","you"],["could","you"],["would","you"],["will","you"]].contains(two), let f=w[i...].dropFirst(2).first, !["believe","imagine","hear","see","hold"].contains(f), isRequest(Array(w[i...].dropFirst(2)),busy:busy) { return (2,true) }
        }
        if !others, (" "+w.joined(separator:" ")).range(of:#" (what should i do|what (is|s) my \w+( now)?|how (do|can|would|should) i( \w+)+|put (that|this|it) (down|in|on)( \w+)*)$"#,options:.regularExpression) != nil { return (1,true) }
        // "Is there a way to": asked of whoever can do it. "What about", "how about" and "what if" are questions already; listed here they only let
        // talk about other people through, and "I mean" is what people say to each other all day.
        for lead in [["is","there","a","way"],["is","it","possible"],["any","chance","you"],["i","meant"]] where w.starts(with:lead) && w.count>lead.count { return (1,true) }
        for lead in [["can","we"],["could","we"]] where w.starts(with:lead) && isRequest(Array(w.dropFirst(2)),busy:busy) { return (1,true) }
        // The owner about himself and something on a computer. Not "we": that is how presenters talk ("we'll put a link in the show notes").
        // A wish or a state of now, not a story of what happened.
        if ["i","my"].contains(w.first ?? ""), !others, !Set(w).isDisjoint(with:computer), Set(w).isDisjoint(with:["was","were","had","took","went","saw","got","said","told","thought","did","made","left","came","used"]) { return (1,true) }
        for lead in [["i","want"],["i","need"],["i","d","like"],["i","would","like"],["let","me","see"],["let","s"]] where w.starts(with:lead) && w.count>lead.count { return (1,false) }
        return (0,false)
    }
    /// Asks for something with the hands: "lock the doors", "can you pass me the scissors". riftdrive has none, so it was meant for a person.
    /// Not when it is about writing, finding or a file, or asks for a fact.
    static func room(_ said:[String]) -> Bool {
        var w=said[...]
        while let f=w.first, ["so","um","uh","ok","okay","hey","now","and","then","also","well","alright","right","yes","yeah","no","please","just"].contains(f), w.count>1 { w=w.dropFirst() }
        for lead in [["can","you"],["could","you"],["would","you"],["will","you"],["i","want","you","to"],["i","need","you","to"],["go","ahead","and"]] where w.starts(with:lead) { w=w.dropFirst(lead.count); if w.first=="please" { w=w.dropFirst() }; break }
        guard let f=w.first, !desk.contains(f), !w.starts(with:["look","up"]), !w.starts(with:["look","for"]) else { return false }
        let all=Set(said); return !all.isDisjoint(with:things) && all.isDisjoint(with:computer) && all.isDisjoint(with:pages)
    }
    private static let desk:Set<String>=["what","where","when","why","how","which","who","is","are","does","find","search","show","tell","write","draft","type","reply","text","message","email","add","remind","schedule","create","draw","design","generate","google","order","buy","translate","explain","summarize","summarise","describe","define","name","title","rename","read","play","research","recommend","suggest","compare","list","note","jot","remember","plan","calculate","convert","edit","insert","replace","color","crop"]
    private static let pages:Set<String>=["picture","pictures","image","images","website","site","page","pages","title","word","words","sentence","text","list","cart","price","prices","online","recipe","arrow","shortcut","video","song","movie","game","map","directions","search"]
    private static let things:Set<String>=["door","doors","car","cars","truck","van","porch","driveway","garage","kitchen","bathroom","bedroom","hallway","stairs","upstairs","downstairs","keys","bag","bags","coat","jacket","shoe","shoes","boots","gloves","mug","spoon","fork","knife","pan","oven","stove","fridge","sink","drawer","cupboard","pencil","scissors","hammer","drill","screw","screws","screwdriver","nail","nails","wrench","ladder","hole","holes","wood","rope","bucket","towel","blanket","pillow","couch","sofa","chair","arm","arms","leg","legs","knee","knees","shoulder","shoulders","elbow","elbows","hips","chest","hands","breath","breathe","inhale","exhale","stretch","gun","weapon","dog","baby"]
    static let computer:Set<String>=["app","apps","email","emails","mail","inbox","file","files","folder","folders","document","doc","spreadsheet","sheet","slide","slides","presentation","tab","tabs","browser","website","link","download","downloads","photo","photos","screenshot","calendar","appointment","meeting","reminder","reminders","notification","notifications","alarm","timer","note","notes","playlist","screen","window","windows","desktop","printer","wifi","bluetooth","cursor","keyboard","mouse","laptop","computer","mac","typing","spelling","paragraph","invoice"]
    /// Talks about other people, or tells a story. An owner's short correction rarely does.
    static func story(_ said:[String]) -> Bool {
        !Set(said).isDisjoint(with:["he","she","him","his","hers","said","told","believe","honey","darling","detective","ladies","gentlemen","folks","everybody"]) && said.count>=5
    }
    /// Phrases of videos, news and adverts. Matched as whole expressions, so one word such as "subscribe" is not enough.
    static func broadcast(_ said:[String]) -> Bool {
        (" "+said.joined(separator:" ")+" ").range(of:#" (like and subscribe|subscribe to (my|our|the|this) channel|hit (the|that) (bell|like)|smash that|links? in the description|in (this|today s|the next|our last) (video|episode)|welcome back( to|,| everyone| guys)|(what s|hey|hello|hi|alright|okay) (up )?(guys|everyone|everybody|folks|youtube)|today s (sponsor|video|episode)|sponsored by|brought to you by|stay tuned|coming up (next|after)|after the break|breaking news|reporting (live|from)|back to you|call now|months? free|exclusions apply|see (store|website) for|percent off|(a )?limited time( only)?|while supplies last|terms (and conditions )?apply|free shipping|order (yours )?(now|today)|let me know in the comments|comments? (below|section)|let s (dive|jump|get) (right )?in(to)?|don t forget to (like|subscribe)|see you (guys )?in the next) "#,options:.regularExpression) != nil
    }
    /// The owner repeats the step that is waiting: "click Reply" for “Click “Reply” in WhatsApp”.
    static func echoes(_ said:String, step:String) -> Bool {
        let pad:Set<String>=["please","ok","okay","yes","yeah","just","the","on","button","now","go","ahead","and","press","do","it"]
        func core(_ s:String) -> [String] { words(s).map { $0=="press" || $0=="tap" || $0=="hit" ? "click" : $0 }.filter { !pad.contains($0) } }
        let a=core(said), b=core(step); return a.count>=2 && a.count<=8 && a.first==b.first && Set(a).isSubset(of:Set(b))
    }
    /// Only the opening of a request: "can you", "I want you to", "open".
    static func leadOnly(_ said:[String]) -> Bool {
        let s=said.drop { ["so","um","uh","ok","okay","hey","now","and","then","please","also","well","alright","yes"].contains($0) }.filter { !["please","um","uh"].contains($0) }.joined(separator:" ")
        return ["can you","could you","would you","will you","i want you","i want you to","i need you","i need you to","i d like you to","i would like you to","i want","i want to","i need","i need to","i d like","i d like to","i would like","go ahead and","let s","let me","open","create","make","type","search","write","add","put","find","show me","tell me","go to","change","rename","move"].contains(s)
    }
    /// Stops where a sentence cannot end, so the owner is still thinking.
    static func dangling(_ text:String) -> Bool {
        let w=words(text); guard let last=w.last else { return false }
        if text.trimmingCharacters(in:.whitespaces).hasSuffix("?") { return false }
        if leadOnly(w) { return true }
        guard w.count>1 else { return false }
        if ["the","a","an","and","or","but","my","your","our","because","if","called","named","titled","saying","then","than","um","uh","which","whose","where","into","between","every","like","whether","except","until","unless","under","behind","near","since","while","during","without","many","some","any","other","next","new","per","via"].contains(last) { return true }
        // "The address is", but not "tell me what this is".
        if ["is","are","was","were","will","should","says"].contains(last) { return Set(w).isDisjoint(with:["what","who","where","which","how","when","whatever"]) }
        guard ["to","for","with","in","on","of","at","from","by","about"].contains(last) else { return false }
        // "turn it on", "zoom in", "what is this for" are whole.
        return !["what","who","where","which","how","when"].contains(w.first ?? "") && !["it","them","that","this","these","those","zoom","log","sign","turn","move","come","hold","keep","carry","scroll","one","something"].contains(w[w.count-2])
    }
    private func same(_ said:[String], at time:Double) -> Bool {
        guard said.count>=2, let old=offered(at:time) else { return false }
        let a=Set(Turns.words(old)), b=Set(said)
        return Double(a.intersection(b).count) >= 0.8*Double(max(a.count,b.count))
    }
    enum Answer: Equatable { case yes, no, allow }
    /// A plain answer to the question on screen, with the usual padding: "yes please", "ok do it", "go ahead now".
    static func answer(_ said:[String]) -> Answer? {
        // "Do it, bro" is the same answer as "do it". Only words for the person spoken to are taken off, and only when an answer is left.
        let kind:Set<String>=["bro","bruh","dude","man","buddy","mate","pal","riftdrive"], bare=said.filter { !kind.contains($0) }
        if bare.count<said.count {
            guard !bare.isEmpty, kind.contains(said[0]) || kind.contains(said[said.count-1]) || said.last=="please", let a=answer(bare) else { return nil }
            // "Yeah, man" is how people on television talk too. A yes needs the words of an answer: do it, go ahead.
            return a == .yes && Set(bare).isDisjoint(with:["do","go","continue","approve","approved"]) ? nil : a
        }
        guard let first=said.first else { return nil }
        if first=="allow" { return .allow }
        let pad:Set<String>=["please","now","ok","okay","yes","yeah","yep","sure","just","then","uh","um","it","again","already"], all=said.joined(separator:" ")
        if ["no","nope","skip","skip it","skip this","cancel that","don t","don't","do not","end task","not this app","not now","no thanks"].contains(all) { return .no }
        if ["continue","use my plan"].contains(all) { return .yes }
        if said.count<=6, ["no","nope","don","not"].contains(said[0]) { return .no }     // "no, don't do it"
        var core=[String](); for w in said where !pad.contains(w) && !core.contains(w) { core.append(w) }   // "do it, do it" is one answer
        if core.isEmpty { return said.contains { ["ok","okay","yes","yeah","yep","sure"].contains($0) } ? .yes : nil }
        return [["do"],["go","ahead"],["do","that"],["go","for"],["continue"],["approve"],["approved"],["go","on"],["keep","going"],["carry","on"],["resume"],["continue","task"],["continue","the","task"],["continue","this","task"],["continue","my","task"],["resume","task"],["continue","with","the","task"],["go","on","with","the","task"],["resume","the","task"]].contains(core) && said.count<=8 ? .yes : nil
    }
    /// Verbs added in 0.23.6. They count like the others from close by, and not at all from farther away, see sign().
    static let added:Set<String>=["text","message","email","order","buy","reserve","pick","choose","clear","clean","empty","enter","tap","swipe","refresh","reload","sync","connect","disconnect","join","end","finish","cut","trim","split","merge","combine","count","round","draw","color","arrange","align","group","organize","tidy","archive","mark","flag","pin","quit","exit","dim","lower","raise","increase","decrease","reduce","swap","dictate","jump","navigate","preview","install","update","note","jot","log","track","plan","suggest","recommend","research","analyze","review","proofread","correct","define","unmute","expand","collapse","lock","enable","disable","reopen"]
    /// A quiet voice gets less benefit of the doubt: a short, plain command, and nothing said to or about other people.
    /// Tutorials say "give your project a name", films "tell them we found it". Anything else quiet is taken when it is said twice.
    static func plainly(_ said:[String], busy:Bool) -> Bool {
        guard said.count<=12, Set(said).isDisjoint(with:["your","yours","them","him","her","us","we","our"]) else { return false }
        let s=sign(said,busy:busy); return s.shape>=2 && !s.weak && !About.homely(said) && !room(said)
    }
    /// Sounds like something said to an assistant: a command, or a question that is not about "he", "she" or "they".
    static func isRequest(_ said:[String], busy:Bool) -> Bool {
        var w=said[...]
        while let f=w.first, ["so","um","uh","ok","okay","hey","now","and","then","please","also","well","alright","right"].contains(f) { w=w.dropFirst() }
        for lead in [["can","you"],["could","you"],["would","you"],["will","you"],["i","want","you","to"],["i","need","you","to"],["i","d","like","you","to"],["go","ahead","and"],["let","s"]] where w.starts(with:lead) {
            w=w.dropFirst(lead.count); if w.first=="please" { w=w.dropFirst() }
            break
        }
        guard let f=w.first else { return false }
        // "The second one" corrects. "The bridge was closed" tells something, and is mostly somebody else.
        if busy, f=="the" { return w.count<=6 && Set(w).isDisjoint(with:["is","was","were","are","has","had","have","will","would","said","says","came","went","got","did","does"]) }
        if busy, ["no","not","actually","instead","wait","use","make","add","also","only"].contains(f) { return true }   // corrections to work in hand
        if ["open","close","click","press","type","scroll","go","visit","search","find","look","show","read","write","draft","reply","send","copy","paste","select","drag","move","switch","save","create","make","add","remove","delete",
            "rename","play","pause","turn","set","start","launch","summarize","summarise","explain","tell","give","list","check","compare","translate","remind","fix","change","fill","book","schedule","calculate","convert","help","undo","redo","minimize","record","watch","describe","remember","forget","run","learn","continue","resume","return","keep","do","use","google","put","bring","pull","take","get","insert","format","center","bold","highlight","zoom","maximize","hide","replace","duplicate","rewrite","shorten","edit","generate","build","design","prepare","restart","name","call","title","resize","crop","sort","filter","cancel","leave","try","write","print","export","share","attach","download","mute","skip","next","previous"].contains(f) { return w.count>=2 || ["undo","redo","copy","paste","save","pause","help","continue","resume"].contains(f) }
        // Many of these are things as well: "flag it" is a command, "flag and the goal stands" is not.
        if added.contains(f) { return w.count>=2 && !["and","or","but","is","was","were","are","has","had","will","of"].contains(w.dropFirst().first ?? "") }
        if ["what","what's","who","where","when","why","how","which","is","are","do","does","did","should","was","were"].contains(f) {
            return w.count>=3 && Set(w).isDisjoint(with:["he","she","him","her","they","them","detective","honey","darling"])
        }
        return false
    }

    /// Whole phrase only. Checked before every other rule, with or without the name.
    static func isStop(_ text:String) -> Bool {
        let w=words(text); return exactStop(w) || exactStop(bare(w))
    }
    /// "Okay, stop the task", "no no, please stop the task now", "can you stop the task": the words around it do not change what is meant.
    /// Whole phrases still, and short ones: "don't stop", "stop the timer" and a sentence with "stop" in it are left alone.
    private static func bare(_ said:[String]) -> [String] {
        guard said.count<=10 else { return said }; var w=said[...]
        let front:Set<String>=["ok","okay","no","wait","hey","hold","on","oh","um","uh","so","and","now","just","please","alright","bro","dude","man"], back:Set<String>=["please","now","bro","dude","man","okay","ok","immediately","already","thanks"]
        while w.count>1, let f=w.first, front.contains(f) { w=w.dropFirst() }
        for c in Turns.called.map(words) where w.count>c.count && w.starts(with:c) { w=w.dropFirst(c.count); break }
        for lead in [["can","you"],["could","you"],["will","you"],["would","you"],["i","want","you","to"]] where w.count>lead.count && w.starts(with:lead) { w=w.dropFirst(lead.count); break }
        while w.count>1, let f=w.first, ["please","just"].contains(f) { w=w.dropFirst() }
        while w.count>1, let l=w.last, back.contains(l) { w=w.dropLast() }
        while w.count>1, w.last=="stop", w.first=="stop" { w=w.dropLast() }     // "stop the task, stop"
        return Array(w)
    }
    /// Not one of the phrases that stop, but close. Counts as a stop only while riftdrive waits for a yes: holding a step back is always safe.
    static func nearStop(_ text:String) -> Bool {
        let w=words(text), s=w.joined(separator:" "); guard w.count<=12, answer(w)==nil, !s.contains("don t stop"), !s.contains("do not stop"), !s.contains("never stop") else { return false }
        return s.range(of:#"\b(stop|cancel|end|quit|abort)( \w+)? (task|it|that|this|doing|working)\b|^(\w+ )?stop( \w+)?$|\b(please|just|no) stop$"#,options:.regularExpression) != nil
    }
    private static func exactStop(_ w:[String]) -> Bool {
        var said = w.joined(separator:" ")
        for lead in ["hey ","ok ","okay "] {
            if Turns.called.contains(where: { said.hasPrefix(lead+$0+" ") }) {
                said = String(said.dropFirst(lead.count)); break
            }
        }
        for lead in ["opus ","claude ","please "] where said.hasPrefix(lead) { said = String(said.dropFirst(lead.count)); break }
        if said.range(of:#"^(stop|quit) (moving|controlling|using|touching|taking over) (the|my) (mouse|pointer|cursor|keyboard|screen|mac|computer)( please| now)?$|^let go of (the|my) (mouse|keyboard)$|^(stop it|stop that|stop now|stop please|stop stop)$"#,options:.regularExpression) != nil { return true }
        // "Stop the task" went to the assistant as a correction instead of stopping.
        for c in Turns.called where said.hasPrefix(c+" ") { said = String(said.dropFirst(c.count+1)); break }
        if said.range(of:#"^((stop|cancel|end|quit|abort) (the|this|that|my|your|the current|this current) task|stop (working|doing (that|this)|what you (are|re) doing))( please| now)?$"#,options:.regularExpression) != nil { return true }
        for word in ["stop","stop listening","mute"] {
            if said == word { return true }
            for called in Turns.called {
                if said == called+" "+word || said == word+" "+called { return true }
            }
        }
        return false
    }
    /// Of the spoken stops, the ones about the microphone. All others end the work and leave it on.
    static func mutes(_ text:String) -> Bool { let s=" "+words(text).joined(separator:" ")+" "; return isStop(text) && (s.contains(" listening ") || s.contains(" mute ")) }
    // Acknowledgments match the whole phrase; pet talk matches its beginning. Add the cat's name here.
    static func isAside(_ said:[String]) -> Bool {
        let phrase = said.joined(separator:" ")
        if ["thanks","thank you","okay","ok"].contains(phrase) { return true }
        for start in ["good girl","good boy","here kitty","get down","off the keyboard","kitty","kitten"] {
            if phrase == start || phrase.hasPrefix(start+" ") { return true }
        }
        return false
    }
    static func words(_ text:String) -> [String] {
        text.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    mutating func begin(_ question:String, at time:Double) -> (Int,String) {
        let background = context + (waiting ? "\nInterrupted request: "+pending : "")
        pending=question; ticket += 1; waiting=true
        return (ticket,String(background.suffix(32000)))
    }
    mutating func accept(_ answer:String, for key:Int, at time:Double) -> Bool {
        guard key==ticket && waiting else { return false }
        context=String((context+"\nUser: "+pending+"\nAssistant: "+answer).suffix(32000))
        waiting=false; pending=""; return true
    }
    /// STOP or a failed request: late answers are dropped. Drafts and Recall stay.
    mutating func interrupt() { ticket += 1; waiting=false; pending=""; nextUntil = -1; askedText="" }
    /// Erase: everything goes.
    mutating func stop() { let next=ticket+1; self=Turns(); ticket=next }
}

/// When a spoken phrase is over. Silence is waited for once: after the exact words arrive, only a moment more.
enum Pace {
    enum Next { case wait, finish, route }
    static let silence = 1.15, short = 0.8, settle = 0.25
    /// quiet: since the last change in the words. finished: since they were made final on request, nil if speech went on.
    static let thinking = 2.6      // silence allowed after words that cannot end a sentence
    /// heard: for how long the room itself has been quiet since the last word ended, nil when that is not known. The written words come about a second
    /// after their sound, so waiting for silence in the writing alone makes every request that much slower. With `heard`, the same silence is asked for,
    /// counted from the voice. It can only make the end earlier, and never while there is any sound as loud as speech.
    static func next(draft:Bool, words:Bool, flushing:Bool, quiet:Double, heard:Double? = nil, finished:Double?, unfinished:() -> Bool = { false }, command:() -> Bool) -> Next {
        if flushing { return .wait }
        let h = quiet > settle ? heard ?? 0 : 0
        let enough = (quiet > silence || h > silence) && (quiet > thinking || h > thinking || !unfinished())
        if !draft { return words && (enough || (finished.map { $0 > settle } ?? false && quiet > settle && !unfinished())) ? .route : .wait }
        return enough || (quiet > short && command()) ? .finish : .wait
    }
    /// Seconds without a break in which the room was quieter than `below`, from `after` (on the clock of the sound) to the newest loudness that is known.
    /// One slice of 20 ms as loud as speech starts the count again. nil: too little is known, so nothing is ended early.
    static let under = 9.0, slack = 0.1
    static func hush(_ levels:[Voices.Level], after:Double, below:Double) -> Double? {
        guard let newest = levels.last?.at, newest > after + slack else { return nil }
        var from = after + slack, n = 0
        for l in levels.reversed() { if l.at <= after + slack { break }; n += 1; if l.db >= below { from = l.at; break } }
        // Loudness comes every 20 ms. Gaps mean it was not measured, and then it is not known to have been quiet.
        guard Double(n) >= (newest - (after + slack)) * 50 * 0.8 || from > after + slack else { return nil }
        return max(0, newest - from)
    }
    /// The owner's usual loudness. One loud sentence must not turn their normal voice into background.
    static func level(_ old:Double?, _ new:Double) -> Double { old.map { $0 + (new - $0) * (new > $0 ? 0.15 : 0.4) } ?? new }
}

/// The words of the phrase being said, before the quieter ones are taken out. A quiet "stop the task" next to a louder video used to wait until
/// speech recognition ended the phrase by itself, which can take seconds.
struct StopEar {
    static let steady = 0.4      // s without a change, so "stop the timer" can finish
    private var said = "", since = 0.0
    mutating func heard(_ text:String,at t:Double) { if text != said { said=text; since=t } }
    mutating func clear() { said=""; since=0 }
    /// The phrase, once it is steady and a stop. Given once.
    mutating func due(at t:Double) -> String? { guard !said.isEmpty, t-since > Self.steady, Turns.isStop(said) else { return nil }; defer { clear() }; return said }
}

/// Tells the owner from quieter speech, such as a video, by how loud each word was. Loudness only: it does not know who speaks.
enum Voices {
    struct Word: Equatable { var text: String, from = -1.0, to = -1.0 }      // seconds of sound since the mic went on; -1: not known
    struct Level { var at: Double, db: Double }
    static let near = -6.0, spread = 8.0
    /// How far below the usual level the owner may still be, and how many words one sentence may have.
    static let lowest = -14.0, most = 40
    /// Two groups of loudness with a gap between them, compared with how much each varies in itself. One voice wanders; two voices leave a hole.
    /// `v` is sorted. 
    static func two(_ v: [Double]) -> Bool {
        guard v.count >= 4 else { return (v.last ?? 0)-(v.first ?? 0) >= spread }
        for i in 1..<v.count {
            let a = v[..<i], b = v[i...], ma = a.reduce(0,+)/Double(a.count), mb = b.reduce(0,+)/Double(b.count)
            guard mb-ma >= 6 else { continue }
            let s = ((a.reduce(0) { $0+($1-ma)*($1-ma) }+b.reduce(0) { $0+($1-mb)*($1-mb) })/Double(v.count)).squareRoot()
            if mb-ma >= 3.2*max(s,1.2) { return true }
        }
        return false
    }
    /// Halfway between two voices that are clearly apart, nil for one voice. `v` is sorted. At least two words must be the louder one's.
    static func middle(_ v: [Double]) -> Double? {
        guard v.count >= 5 else { return nil }
        var best = 0.0, at: Double?
        for i in 1..<(v.count-1) {
            let a = v[..<i], b = v[i...], ma = a.reduce(0,+)/Double(a.count), mb = b.reduce(0,+)/Double(b.count), score = Double(a.count*b.count)*(mb-ma)*(mb-ma)
            guard score > best else { continue }; best = score
            let s = ((a.reduce(0) { $0+($1-ma)*($1-ma) }+b.reduce(0) { $0+($1-mb)*($1-mb) })/Double(v.count)).squareRoot()
            at = mb-ma >= 6 && mb-ma >= 3.2*max(s,1.2) ? (ma+mb)/2 : nil
        }
        return at
    }
    static func level(_ w: Word, _ l: ArraySlice<Level>) -> Double? {
        guard w.from >= 0 else { return nil }
        let v = l.filter { $0.at >= w.from-0.03 && $0.at <= w.to+0.03 }.map(\.db).sorted()
        return v.isEmpty ? nil : v[min(v.count-1,v.count*4/5)]
    }
    /// For each word: is it as loud as the owner? Without a learned level, only a clear gap between two voices is used.
    static func mine(_ words: [Word], _ levels: [Level], owner: Double?) -> (keep: [Bool], level: Double?, blur: Bool) {
        let first = words.first { $0.from >= 0 }?.from ?? 0
        let some = levels[(levels.firstIndex { $0.at >= first-0.1 } ?? levels.endIndex)...]
        let db = words.map { level($0,some) }, known = db.compactMap { $0 }.sorted()
        func loudness(_ k: [Bool]) -> Double? { let v = zip(db,k).compactMap { $1 ? $0 : nil }.sorted(); return v.isEmpty ? nil : v[v.count/2] }
        let all = [Bool](repeating:true,count:words.count)
        guard known.count >= 1 else { return (all,nil,false) }
        var bar = owner.map { $0+near }
        if bar == nil, known.count >= 5 { let hi = known[known.count*9/10], lo = known[known.count/5]; if hi-lo >= spread { bar = hi+near } }
        // Two voices that are clearly apart are parted halfway between them. At the fixed distance words of the quieter one came so close to the line
        // that a sentence heard word for word was called a mix of both, and refused.
        let soft = bar      // a soft ending is measured from here, wherever the two voices are parted
        if let m = middle(known), bar.map({ abs(m-$0) < 4 }) ?? true { bar = m }
        guard let bar else { return (all,loudness(all),false) }
        // One person talking, only quieter than before: leaning back, looking away. Nothing is cut out of such a sentence and nothing is dropped
        // here; how quiet it was is judged with its words, in Turns.sort. Before, every word under the line vanished without a trace.
        if known.count <= most, known[known.count/2] >= bar-near+lowest, !two(known) { return (all,loudness(all),false) }
        var keep = db.map { $0.map { $0 >= bar } ?? true }
        // One or two soft words inside a loud sentence belong to it.
        for i in keep.indices where !keep[i] { if let a = keep[..<i].lastIndex(of:true), let b = keep[(i+1)...].firstIndex(of:true), b-a <= 3, words[b].from-words[a].to < 1.2 { keep[i] = true } }
        // A single loud word inside other speech is a peak of the video, unless it stands alone.
        for i in keep.indices where keep[i] {
            let left = i > 0 && !keep[i-1] && words[i].from-words[i-1].to < 0.25, right = i+1 < keep.count && !keep[i+1] && words[i+1].from-words[i].to < 0.25
            if left && right { keep[i] = false }
        }
        // The first word after a pause: the recogniser puts its beginning into the silence before it, so it measures as quiet. Until 0.23.14 test 1 it was cut off:
        // "scroll down" arrived as "down", "the left" as "left". Kept when the next word follows at once and is the owner's.
        for i in keep.indices.dropLast() where !keep[i] && keep[i+1] && words[i+1].from-words[i].to < 0.1 && (i == 0 || words[i].from-words[i-1].to >= 0.4) { keep[i] = true }
        // People drop their voice at the end. Up to three softer words there are kept, if nothing else was softer.
        if let end = keep.lastIndex(of:true), end >= 2, end+1 < keep.count, keep.count-end-1 <= 3, !keep[...end].contains(false), db[(end+1)...].allSatisfy({ ($0 ?? 0) >= min(bar,soft ?? bar-2)-6 }) { return (all,loudness(all),false) }
        // Two voices of nearly the same loudness: the words cannot be told apart, so nothing may be done with them.
        let mixed = keep.contains(true) && keep.filter { !$0 }.count >= 3, close = db.compactMap { $0 }.filter { abs($0-bar) < 1.8 }.count
        return (keep,loudness(keep),mixed && close*8 >= known.count && close >= 2)
    }
    static func text(_ words: ArraySlice<Word>, _ keep: ArraySlice<Bool>) -> String { zip(words,keep).filter { $1 }.map(\.0.text).joined(separator:" ") }
}

/// Is somebody else talking, such as a TV? Counts words that did not become a request. While it goes on, only commands
/// and close questions are taken: most of what a TV was wrongly answered for were plain statements.
struct Crowd {
    static let enough = 30, span = 30.0
    private var said: [(at: Double, n: Int)] = []
    mutating func heard(_ n: Int, at: Double) { said.append((at, n)); said.removeAll { at - $0.at > Self.span } }
    /// These words were the owner's.
    mutating func took(_ n: Int) { var n = n; while n > 0, let l = said.last { if l.n > n { said[said.count - 1].n -= n; n = 0 } else { n -= l.n; said.removeLast() } } }
    /// Others are talking, or a video runs: ten seconds of it are enough. Three missed requests of the owner in a row are still fewer words.
    func nonstop(at: Double) -> Bool { said.reduce(0) { $0 + (at - $1.at <= Self.span ? $1.n : 0) } >= 25 }
    func on(at: Double) -> Bool { said.reduce(0) { $0 + (at - $1.at <= Self.span ? $1.n : 0) } >= Self.enough }
}

/// How loud the owner is. Learned after each Talk, starting from what was learned before with the same microphone, see VoiceMemory. One sentence that was only taken for the owner's must not set it: it may have been the
/// television, and everything the television says after that would sound like the owner. Until a second one agrees, the first only tells
/// which voices are quieter than that. It never makes a voice count.
struct OwnLevel {
    private(set) var db: Double?
    /// From an earlier Talk. All it does: a voice about as loud as that is heard as if Talk had just been pressed, see `familiar`. It gives no loudness, so
    /// nothing is taken for close or ignored as too quiet because of an old number. What is learned in this Talk is learned as before.
    private var kept: Double?, doubted = false, steady = 0
    /// `below` lies between the owner on another day, about 5 dB, and a television clearly behind them, about 10. Louder than before is most often the owner
    /// nearer to the microphone, so there is more room `above`. `chatter`: words in half a minute.
    static let below = 7.0, above = 9.0, chatter = 24, enough = 5
    init(kept: Double? = nil) { self.kept = kept }
    private var recalled: Double? { db == nil && !doubted ? kept : nil }
    /// What is known now, from this Talk or an earlier one.
    var level: Double? { db ?? recalled }
    /// What is good enough to keep: said with the name, said twice or confirmed, or five sentences taken in a row that were alike.
    var worth: Double? { sure || steady >= Self.enough ? db : nil }
    private var first: Double?, last: Double?, sure = false, others: [(at: Double, db: Double, n: Int)] = [], under: [(at: Double, n: Int)] = []
    static let alike = 6.0, span = 30.0, few = 8
    /// For parting the voices in what was heard.
    var hint: Double? { db ?? first }
    /// How loud a sentence was, next to the owner. nil: not known yet.
    func next(_ h: Double?, at t: Double = 0) -> Double? {
        guard let h else { return nil }; if let d = db { return h - d }
        if let f = first, h < f - Self.alike || foreground(h, at: t) { return h - f }
        return nil
    }
    /// Words that were left out because they were clearly quieter than the sentence around them, or than what was taken before.
    mutating func quieter(_ n: Int, at t: Double) { under.removeAll { t - $0.at > Self.span }; if n > 0 { under.append((t, n)) } }
    /// Somebody clearly quieter has been talking lately. A television alone has nobody below it; the owner in front of one has.
    func foreground(_ h: Double, at t: Double) -> Bool {
        under.reduce(0) { $0 + (t - $1.at <= Self.span ? $1.n : 0) } + others.reduce(0) { $0 + (t - $1.at <= Self.span && $1.db < h - Self.alike ? $1.n : 0) } >= Self.few
    }
    /// Not learned in this Talk yet, but about as loud as the owner was before, and there has not been much talk as loud as this lately. A television never
    /// pauses, so it passes that limit within seconds. A few sentences of the owner that were held back do not.
    func familiar(_ h: Double?, at t: Double) -> Bool {
        guard let h, let k = recalled, (-Self.below ... Self.above).contains(h - k) else { return false }
        return others.reduce(0) { $0 + (t - $1.at <= Self.span && $1.db >= h - Self.alike ? $1.n : 0) } < Self.chatter
    }
    /// Good enough to let the assistant judge a sentence, never to take one: about as loud as in earlier Talks, or known from this one, and no television
    /// as loud. A television says 60 to 90 words in half a minute. The owner's own sentences that were held back are fewer, and until 0.23.14 test 1 they
    /// counted as a television: after one long sentence his level was "not known" and everything he said next was held back as well.
    static let mostOwn = 45, nearBelow = 10.0, nearAbove = 15.0
    func likely(_ h: Double?, at t: Double) -> Bool {
        guard let h, others.reduce(0, { $0 + (t - $1.at <= Self.span && $1.db >= h - Self.alike ? $1.n : 0) }) < Self.mostOwn else { return false }
        if db != nil { return true }
        return recalled.map { (-Self.nearBelow ... Self.nearAbove).contains(h - $0) } ?? false
    }
    /// For the log: how loud this was, how loud the owner is taken to be, and what was kept from earlier. Loudness only, nothing about the words or the voice.
    func levels(_ h: Double?) -> String { " (" + [("heard", h), ("owner", db), ("before", kept)].compactMap { n, v in v.map { n + String(format: " %.0f", $0) } }.joined(separator: ", ") + ")" }
    /// The assistant was asked about a sentence and answered it or acted on it: it was the owner's, so it teaches like one that was taken.
    /// As loud as in earlier Talks besides: that settles it, where a sentence that riftdrive took by its own rules needs a second one. Of those a television
    /// behind the owner can be the first.
    mutating func accepted(_ h: Double, at t: Double) {
        if db == nil, let k = trusted, abs(h - k) <= Self.alike { db = Pace.level(k, h); first = nil; last = h; steady += 1; return }
        took(h, sure: false, alone: true, at: t)
    }
    /// The level from earlier Talks, as long as nothing speaks against it, and what was learned in this Talk agrees with it.
    private var trusted: Double? { doubted ? nil : kept.flatMap { k in db.map { abs($0 - k) <= Self.alike } ?? true ? k : nil } }
    /// Raising the voice must not make it the usual one: then the normal voice counts as background, and the owner has to go on shouting.
    private func calmer(_ h: Double) -> Double { trusted.map { k in let b = db ?? k; return h > b + 3 ? b + (h - b) * 0.4 : h } ?? h }
    /// Nobody else as loud as this has said anything lately. Quieter talk does not matter. If somebody quieter has been talking, this is the louder voice of
    /// two, so an earlier sentence as loud was the owner's own that was not taken, not another person's.
    func alone(_ h: Double?, at t: Double) -> Bool {
        let line = (h ?? -200) - Self.alike
        return others.reduce(0) { $0 + (t - $1.at <= Self.span && $1.db >= line ? $1.n : 0) } < Self.few || foreground(h ?? -200, at: t)
    }
    /// A sentence was heard and not taken.
    mutating func passed(_ h: Double?, words n: Int, at t: Double) { guard let h else { return }; others.removeAll { t - $0.at > Self.span }; others.append((t, h, n)) }
    /// A sentence was taken. `sure`: with the name, said twice or confirmed. `alone`: see above.
    mutating func took(_ h: Double, sure s: Bool, alone: Bool, at t: Double = 0) {
        if !alone { steady = 0 } else if let l = level ?? last, abs(h - l) <= Self.alike { steady += 1 } else { steady = 1 }
        last = h
        if s, !sure { sure = true; if db == nil || h > db! { db = calmer(h); first = nil; return } }
        if let d = db {
            // Learned from somebody quieter, and now the owner speaks: twice clearly louder moves it at once.
            if !sure, trusted.map({ abs(h - $0) <= Self.alike }) ?? true, h > d + Self.alike { if let f = first, abs(f - h) <= Self.alike { db = Pace.level(f, h); first = nil; return }; first = h }
            db = Pace.level(d, h); return
        }
        guard alone else { return }
        if let f = first, abs(f - h) <= Self.alike { db = Pace.level(f, h); first = nil } else if foreground(h, at: t), h >= (first ?? h) - Self.alike { db = h; first = nil } else { first = max(first ?? h, h) }
    }
    /// The assistant said that the sentence was not for it, so what was learned from it goes. A level the owner confirmed stays.
    /// The assistant said a sentence was for somebody else. What was learned in this Talk is dropped, as before. The level kept from earlier Talks is dropped
    /// too, unless this sentence was about as loud as that: then it was most likely the owner saying something that was not a request, and forgetting how loud
    /// the owner is made riftdrive hold back everything that followed ("your voice level is not known yet", ten times in a row in the owner's log).
    mutating func wrong(words n: Int, at t: Double) {
        // A television or other people as loud as this, talking on and on: then the old number is dropped as before, see `familiar`.
        let calm = { if let l = self.last { return self.others.reduce(0) { $0 + (t - $1.at <= Self.span && $1.db >= l - Self.alike ? $1.n : 0) } < Self.chatter }; return false }()
        passed(last, words: n, at: t); steady = 0
        let same = { if let k = self.kept, let l = self.last { return calm && abs(l - k) <= Self.alike }; return false }()
        if !sure { db = nil; first = nil; doubted = !same }
    }
}

/// The conversation so far as a cue for who is being spoken to. It can be wrong in both directions, so an unclear phrase is asked about,
/// and nothing here approves a step.
struct About {
    enum Verdict { case fits, unknown, elsewhere }
    var words: Set<String>, asked: Bool
    private static let small: Set<String> = ["that","this","the","and","for","with","what","was","were","you","your","our","can","did","does","about","from","have","has","are","one","two","there","here","its","it","not","but","all","get","got","want","need","which","when","where","how","who","will","would","then","than","them","they","his","her","out","now","just","like","into","over","some","any","more","please","open","make","put","see","find","show","look","tell","going","been","back","next","last","first","okay","yes","yeah"]
    static func stems(_ w:[String]) -> Set<String> {
        let long:[String]=w.filter { $0.count>2 && !small.contains($0) }
        return Set(long.map { (s:String) -> String in for e in ["ing","ed","es","s"] where s.count>e.count+3 && s.hasSuffix(e) { return String(s.dropLast(e.count)) }; return s })
    }
    init(request:String,reply:String,app:String) { words=About.stems(Turns.words(request+" "+reply+" "+app)); asked=reply.trimmingCharacters(in:.whitespaces).hasSuffix("?") }
    /// Said to a person: things only people do, family, the phone, objects in the room.
    static let person = #"\b(are you (coming|going|taking|getting|on|still|ready|home|done|ok|okay|sure|free|busy|hungry|there)|(did|do|were|have) you (ever|get|sign|eat|see|hear|feed|call|bring|take|remember|know|want|need|like|still|have|lock|leave|pick|pack)|can you (hear|see) me|hear me|pick (me|you|him|her|them|us) up|call(ing)? you( back)?|call me|talk to you|your (mom|mum|mother|dad|dads|father|sister|brother|wife|husband|kids?|coat|shoes|keys|chair|elbow|glasses|turn|food|dinner|lunch|bag|jacket|phone|hands?)|(pass|hand|bring|grab|get) me|hang on|hold on|hold the|wait for me|come here|come on|sit down|be right (there|back)|see you|love you|thanks for|thank you|good (night|morning)|bye|on my way|in the (fridge|oven|kitchen|car|garage|drawer|sink)|(ask|tell) (her|him|them|your|the kids|the crew|mum|mom|dad)|i thought you|you (guys|two)|you ('re|re|are) (late|early|right|kidding))\b"#
    /// Of these, what people also say to an assistant: "do you remember the other file", "I thought you sent it", "hold on". Nothing else of `person` may be in it.
    static let soft = #"\b(are you (still|ready|done|sure)|(did|do|were|have) you (get|see|remember|know|want|need|still|have)|hang on|hold on|come on|i thought you|you ('re|re|are) (late|right|kidding))\b"#
    static func softly(_ said:[String]) -> Bool {
        let s=said.joined(separator:" "), rest=s.replacingOccurrences(of:soft,with:" ",options:.regularExpression)
        return rest != s && rest.range(of:person,options:.regularExpression) == nil && rest.range(of:home,options:.regularExpression) == nil
    }
    /// Family and meals. They hold back a plain sentence, not a request: "schedule dinner with my wife" is work.
    static let home = #"\b((for|with|to|at) (your|my) (mom|mum|mother|dad|father|sister|brother|wife|husband|kids?|son|daughter|boss|friend|neighbou?r)|dinner|lunch)\b"#
    static func homely(_ said:[String]) -> Bool { said.joined(separator:" ").range(of:home,options:.regularExpression) != nil }
    func shares(_ said:[String]) -> Bool { !About.stems(said).isDisjoint(with:words) }
    func verdict(_ said:[String],shape:Int) -> Verdict {
        let s=said.joined(separator:" "), hits=About.stems(said).intersection(words).count
        if s.range(of:About.person,options:.regularExpression) != nil || (shape<2 && s.range(of:About.home,options:.regularExpression) != nil) { return .elsewhere }
        if hits>=1 { return .fits }
        if asked, said.count<=7, !Turns.story(said) { return .fits }
        return .unknown      // the assistant judges it, with the conversation in front of it, before any step
    }
}
