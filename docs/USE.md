# Use

**Modes**, under *Use This Mac*:
| Mode | What it does |
|---|---|
| Off, Chat Only | Answers only. It cannot see or use your apps. This is how it starts until you allow Accessibility |
| Ask Before Each Step | Shows each step and waits for you |
| **Go, No Questions Before Steps** | Does each step at once, also sending, paying and deleting. **This is on by itself as soon as Accessibility is allowed**, unless you chose another mode |

Your own choice is kept, also after a restart or an update. The first task may still ask once whether the model may read the apps you use.

**Light or dark.** With *Text Color* on Automatic, replies are black on solid white, on every page. The bar and the other windows are dark, unless *Watch* is on and shows a light background.

**The menu and the menu bar.** Ask about riftdrive's own menu, for example "why is that line gray?" or "make your reply text larger". It can use most lines for you. What it may do or read, watching, recording, tasks, deleting, sign-ins and quitting stay your own click. For icons of other apps in the menu bar, ask for them, such as "click the Wi-Fi icon in the menu bar". That needs *Read Any App During Tasks* and access to the whole Mac.

**While it works, your newest words come first.** Say the next thing whenever you like. riftdrive turns to it at once and goes on with the earlier work afterwards, unless your new words replace it. Say "after that" or "when you are done" if it can wait. The answer it is waiting for from the AI model still has to arrive first, which is a few seconds.

**The bar** says "Mic on" while the microphone is on, "Working" while riftdrive works, and "Slow connection" when the answer of your AI model has taken more than 6 seconds; that can be the model or the network. The panel holds only what is for you: answers, questions it needs answered, and results. It does not repeat your request, show your words as you speak, name its steps or show what the AI says while it works. To see all of that, turn on *Use This Mac > Show What It Is Doing*; in Go that is the only way to see a step before it happens. VoiceOver always hears the steps, and everything it did is under *History*. A plain answer from ChatGPT appears while it is still being written.

**Hearing.** After Talk, just speak. Make the first request with no TV or other voices around, because riftdrive learns from it how loud you are. It keeps that for the next time, for each microphone. Until it knows, you can leave out the name only for about 20 seconds after Talk, or after a reply; then the bar says that it did nothing, and saying it again teaches it. To start over: *Background Sound > Forget How Loud I Am*. Ask "can you hear me?" and the bar answers; nothing is sent. You do not have to speak up: at your usual loudness it hears you, and the name "riftdrive" works however quietly you say it. Most of the time you can leave the name out. For three minutes after its last reply it takes what you say. For half an hour it asks your AI model, without your screen, whether a plain sentence was meant for it, and drops it if not. A television or other talk clearly quieter than you does not stop that; then it also counts when you are a little quieter than usual. It is not done while somebody about as loud as you keeps talking, for a minute and a half after the model said you were talking to somebody else, for more than 60 words at once, or with *Stricter While Others Talk* on. What you say during a task is looked at when the task is over. **With a television as loud as you, riftdrive cannot tell you apart: say "riftdrive" first, or turn it down.** Later than that, or with ChatGPT, Codex, Skydive or Claude in front, a plain sentence needs the name; the bar says "start with riftdrive" then. When it holds back something you said, the bar says so: say it again and it is taken for certain, with a television on too. It never asks you whether something was meant for it. Words it takes by mistake go to your model, in Chat Only too.

**Stop** in the bar, or Control-Shift-Command-Period from any app. Saying "stop" or "stop the task" ends the task and leaves the microphone on; "stop listening" or "mute" turns it off. Moving the mouse during a click also makes it let go.

**Tasks.** Each request is a task with its own state: active, waiting its turn, not finished, blocked, done, stopped, or not confirmed on the screen. If you ask for something else meanwhile, it does that first and then goes on with the earlier one. After a restart it still knows what is open: ask "what were we working on", or say "go on". Open tasks are known for two weeks.

**What you see of an answer.** Two sentences, and a question at the end if there is one. The rest is behind *More*. Ask for "all of it" or "in detail" and you get all of it.

**Thinking aloud.** You do not have to speak in commands. Sentences that are no request ("the agents page should be dark", "it needs a column for what each one is doing") used to be held back. Now riftdrive keeps them for three minutes, and when you pause for 6 seconds after two of them it asks your AI model once, without the screen, and shows a brief: what you want, its parts, and what is missing. Nothing is done from a brief. Say "do it" to have it done, "send it to Hermes" to hand it on, or just go on talking and the brief is made again with the new sentences. To do this on purpose, say "I have an idea" or "let me think out loud": then everything you say is a note, also what sounds like a request, until "do it", "send it to Hermes" or "never mind". A request with "riftdrive" in it is still carried out at once. There is no switch for it; *Stricter While Others Talk* turns it off. It uses one request of your plan for each brief.

**Said the way you say it.** "Go to Hermes", "bring up Safari", "show me Notes", "page down", "scroll down a bit" and "scroll up a lot" work at once, without the AI model.

**Several things at once.** Ask for something else while it works, and it becomes a task of its own: done first, then the earlier one goes on where it was. A correction ("make that 950") stays with the task in hand. Say "where are we" for a summary with an opinion, or choose *Tasks > Where Things Stand* for the plain list, which asks no AI.

**Work for other assistants.** Say "ask the SetGlyph chat in Hermes to fix the export". riftdrive finds the chat, writes what the other assistant needs to know, and goes on with your next task. While Talk is on, it opens that chat again after a minute, later less often, at most 12 times within 6 hours, and tells you the result. It waits while you speak or use the mouse or keyboard. It may write up to two messages there by itself when something you asked for is missing. It is built never to say yes, publish, pay or delete for you there, **as far as it recognizes that; it can miss something.** Stop ends the looking; say "check SetGlyph" to begin again.

**Pause.** "Pause for a minute", "hold on", "give me two minutes": riftdrive stops clicking, typing and asking, and then goes on. "Go on" continues sooner. Anything new you ask for ends the pause.

**Go on while I am away.** Off at first: *Tasks > Go On While I Am Away*. Then, in Go, riftdrive goes on with an open task when nobody has used the Mac or spoken to it for 3 minutes. The Mac must be on and its screen unlocked. It waits while a video or call keeps the screen on. It leaves sending, buying, deleting, quitting and commands to you, **as far as it recognizes them; it can miss one**. Move the mouse, press a key or speak, and it stops and tells you what it did. Each task gets two tries until you ask for it again. Up to 100 AI requests a day come from your plan or key.

**More about tasks.** When it pauses with a question, "continue the task" and the Continue button do the same.

**API keys.** Menu > Claude or ChatGPT > *Set Up an API Key...*. The company charges the key for every request; a plan does not cover it. The key is encrypted on this Mac and sent only to that company. Set a spending limit there.
