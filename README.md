# riftdrive

A voice-first assistant for the Mac. Press Talk, say what you want, and it works in your apps with the AI model you choose. It costs nothing and needs no riftdrive key. **You bring your own AI account.**

**Website:** [www.riftdrive.com](https://www.riftdrive.com)

> [!WARNING]
> **Preview. Use at your own risk.** riftdrive clicks and types on your Mac for you. It makes mistakes, and it can take a risky step without asking. **We are not responsible for mistakes it makes**, as far as the law allows. Read [Use at your own risk](#use-at-your-own-risk) first.
>
> - **It acts without asking.** Once you allow it to control your Mac, *Go* is on: it does not ask before a step, not even before it sends, buys or deletes.
> - **It can take a TV or another person for you.** It failed its newest test for this. Do not use Go near a TV or other people.

## See it work
<p align="center"><img src="docs/images/demo.gif" width="800" alt="Screen recording of about 10 seconds. A blank TextEdit document is open, with the riftdrive bar and a typed request in front. After Send, the bar says Thinking, Asked Claude. A marker named riftdrive appears, the words Hello from riftdrive! are typed into the document, and the bar says Done. A reply confirms the result."></p>

A typed request asks riftdrive to click the blank document and type "Hello from riftdrive!". From *Send* to *Done* takes about 8 seconds.

- **Real recording, real speed,** nothing cut out. Only the menu bar and the empty lower part of the window are cropped. The request was typed before the recording starts, so you see only the end of it.
- **riftdrive 0.23.8 in Go,** so it did not ask before clicking and typing. The model was Claude (`claude-opus-5-5`). Replies look different since 0.23.9: black words on white. Since 0.23.12 the bar says "Working" instead of "Thinking", the pointer is smaller and black, and the steps are not named on screen unless you turn that on.
- **One short, harmless task.** It does not show Talk, and it does not mean longer tasks work.

<details><summary>The result as a still picture</summary>
<p align="center"><img src="docs/images/demo.png" width="800" alt="Screenshot. A TextEdit document contains the words Hello from riftdrive! Beside it are the riftdrive bar, which says Done, the request box set to Go with no questions before steps, and a reply that confirms the text."></p>
</details>

**On this page:** [Download](#download) · [Is it for you?](#is-it-for-you) · [Features](#features) · [Things to say](#things-to-say) · [How a task runs](#how-a-task-runs) · [Your AI account](#your-ai-account) · [Start](#start) · [Hands-free](#hands-free-leave-the-microphone-on) · [Privacy](#privacy-in-short) · [Known problems](#known-problems) · [Tests](#what-was-tested) · [Questions](#questions)

## Download
**[Open the page of the latest version](https://github.com/ivanontech/riftdrive/releases/tag/v0.23.14)** (0.23.14) and take the file ending in `.dmg`. "Source code" there is not the app. The app is signed by Warren Baum and checked by Apple. [What's changed](CHANGELOG.md) lists what is new in each version.

You need a Mac with Apple silicon (M1 or newer), macOS 26 or later, and US English for Talk. You can type instead.

## Is it for you?
| Good | Not so good |
|---|---|
| **Free and open source** (Apache 2.0). No riftdrive account or key | You need your own AI account, and its company may charge you |
| **You choose the AI:** Claude, OpenAI, Grok or your own server | Only the Claude plan was used in real tests |
| **Speech becomes text on your Mac.** Sound and pictures are not sent to the AI | Text is sent, and that can include private text on your screen |
| **Some commands need no AI,** such as "Open Notes" | Bigger tasks are slow: a simple web task took about 36 seconds |
| **Ask Before Each Step** lets you approve what it does | **It is not on by itself.** In Go it does not ask, not even before it sends, buys or deletes |
| **One shortcut stops it** from any app | Stop cannot undo a step already taken |
| You can read, edit and delete what it remembers | Memories go to your AI company from the start, unless you turn that off |
| Signed, and checked by Apple. A 3 MB download that uses only Apple's own frameworks | An early preview. Nobody outside the project has checked it |

**Try it if** you like testing early Mac tools and can watch it work. **Wait if** you need something dependable, use an Intel Mac, or would run it near a TV or other people.

## Features
Real use so far is one person's Mac. "Offline" means tests with a pretend Mac and made-up requests, not real use.

| Feature | What it does | Modes | Tested |
|---|---|---|---|
| **Talk or type** | Press Talk and speak, or type. macOS turns speech into text on your Mac | All | Talk: real use with 0.23.7. It answered a TV twice. Typing: one real request with 0.23.8 |
| **Works in your apps** | Reads the window in front, then clicks, types, scrolls and uses menus. The model can send up to eight steps at once; then it looks again | Ask, Go | One real web task with 0.23.7 and one short typing task with 0.23.8. Long tasks offline only |
| **Menu bar** | Reads its own menu when you ask about it, and can click icons of other apps in the menu bar. Its modes, permissions, sharing, recording and deleting stay your own click | Ask, Go | Offline |
| **Simple commands without AI** | "Open Notes", "Scroll down" or "Go to YouTube" run without asking a model | Ask, Go | Offline |
| **Follow-ups** | "Now make it shorter" can point to an earlier request. Older parts of a long conversation are shortened | All | Offline |
| **Task list** | Ask for something else meanwhile and it comes next. After a pause, say "continue the task" | Ask, Go | Offline |
| **Memory** | "Remember that I like short replies." It also learns preferences by itself and tells you. You can edit, delete or switch off what it saved | All | Offline. It can miss or misread things |
| **Skills** | Save steps under a name, such as Morning Setup, and say "Run Morning Setup". It can also learn a skill from tasks it did for you | Ask, Go | Offline |
| **Your choice of AI** | Claude, ChatGPT, Grok or your own server, see [below](#your-ai-account) | All | Real use with a Claude plan only |

**Modes**, under *Use This Mac*:
- **Chat Only** answers and does not work in your apps. It starts this way.
- **Ask Before Each Step** shows a step and waits for you. Only scrolling, waiting and small pointer moves can go ahead without a question.
- **Go** does not ask before a step. It is on by itself once you allow riftdrive to control your Mac, unless you choose another mode.

**Memories and skills are not private from your AI company.** Saved memories and matching skills go along with your requests from the start, and learning sends extra requests. Both can be turned off under *Memory*.

riftdrive is set to refuse System Settings, Keychain Access, Apple Passwords, 1Password, Bitwarden, Dashlane and LastPass. Other password apps are not on the list.

## Things to say
**Without AI.** These run on your Mac and cost nothing. In Chat Only they do not run.

| Say or type | What happens |
|---|---|
| "Open Notes" · "Quit Notes" · "Restart Notes" | Opens, quits or reopens an app. The app may ask about unsaved work |
| "Go to YouTube" · "Open example.com in Safari" | Opens a website |
| "Search Google for lighthouse pictures" | Opens the search |
| "Scroll down" · "Press Command plus S" | Scrolls, or presses keys in the app in front |
| "Click Save" · "Menu File > Save As" | Presses a button or menu item with that name |
| "Type hello there" | Types those words where the cursor is |
| "Move the mouse to the top right corner" | Moves only the pointer |

**With your AI.** For everything else riftdrive asks the model you chose:
- "Open TextEdit and write a short note about lighthouses." Then: "Now make it shorter."
- "Find when the library opens tomorrow and write it in a note."
- "Remember that I like short replies." This one is saved on your Mac without asking the model.

The first list is covered by offline tests. The examples with AI show how to ask, not results we promise.

## How a task runs
1. **It hears or reads your request.** macOS turns speech into text on your Mac.
2. **A simple command runs at once.** Anything else goes to your AI as text, with the conversation and the text of the window in front.
3. **The AI answers with steps,** eight at most. In *Ask Before Each Step* you approve them one by one; in *Go* they run.
4. **riftdrive clicks and types.** A small black marker shows where. The screen does not name each step; *Use This Mac > Show What It Is Doing* turns that on. If you move the mouse during a click, it lets go.
5. **It looks again** and goes on until the task is done, blocked or stopped. If the screen does not show the result, it should say so instead of claiming it is done.

## Your AI account
riftdrive has no AI model of its own and comes with no account or key. Set up **one** of these:
| Choice | What you need | Who charges you |
|---|---|---|
| **Claude plan** | Your own Claude Pro, Max or Ultra plan, and Anthropic's [Claude Code](https://code.claude.com/docs/en/setup) installed and signed in | Your plan; its limits apply |
| **Anthropic API key** | Your own key from [platform.claude.com](https://platform.claude.com/settings/keys) | Anthropic, for every request |
| **OpenAI API key** | Your own key from [platform.openai.com](https://platform.openai.com/api-keys) | OpenAI, for every request |
| ChatGPT plan | Your own ChatGPT account. OpenAI decides whether an app like this may use the plan, and may refuse | Your plan; its limits apply |
| Grok | Your own Grok plan, and xAI's Grok Build installed and signed in | Your plan; its limits apply |
| Your own server | A server with chat completions, such as Ollama or LM Studio. A small model often cannot follow the steps | You |

**A Claude or ChatGPT plan does not pay for an API key.** One task can take many requests, and learning adds some of its own. Set a spending limit at the company. The Claude plan is the choice that was used in the live tests; the API keys were never tried with a real key.

## Start
1. Open the DMG, drag riftdrive to **Applications** and open it there.
2. Read the notice, then follow **Set Up**: your AI model, microphone, mouse and keyboard.
3. With no TV or other voices around, press **Talk** and say "Open TextEdit and write a short note about lighthouses".
4. **Stop** in the bar, or Control-Shift-Command-Period from any app, ends a task. It cannot undo a step. Saying "stop the task" works too, but **the button and the shortcut are the sure way:** see [Known problems](#known-problems).

Each step in detail: **[docs/INSTALL.md](docs/INSTALL.md)**. Modes, hearing, tasks: **[docs/USE.md](docs/USE.md)**.

## Hands-free: leave the microphone on
Press **Talk** once and keep going. With *Hands-Free* on, you do not press Send, and you do not press Talk again for the next request.

1. **Pick a quiet place,** with no TV, other people or other voice assistant. Under *Use This Mac*, choose **Chat Only** or **Ask Before Each Step**.
2. Check that **Hands-Free** is ticked in the riftdrive menu. It is on from the start.
3. Press **Talk**, say your request, then be quiet for a moment. It goes out by itself. If the bar says to start with "riftdrive", put the name first; it does not know yet how loud you are. It remembers that for next time.
4. Wait for the answer, then say the next one. **The microphone stays on.**
5. To finish, press **Stop** in the bar, or Control-Shift-Command-Period. Saying "stop listening" does the same. "Stop" or "stop the task" ends only the task and leaves the microphone on.

**While the microphone is on,** what riftdrive takes for a request goes to your AI company as text, also when it came from a TV or another person. Do not leave it on in *Go* near them: in Go it acts without asking.

**How far this is tested:** in one real session it kept listening after an answer until Stop was pressed. A TV and another assistant were on, and it also took a sentence that was not meant for it. In a simulated quiet room, with four requests after one press of Talk, it understood 160 of 160. Leaving it on for hours has not been tested.

## Privacy in short
- We do not receive your requests, your screen, your memories or your keys. There is no tracking.
- **The AI company you choose receives text from you, and more than just your question:** the conversation, in your apps the text of the front window with its title and web address, your saved memories, and lines from older conversations that match. Words picked up by mistake go along too.
- Sound and pictures stay on your Mac. Learning, and sending memories along, are on from the start; you can turn both off.

| Goes to the AI you chose | Stays on your Mac |
|---|---|
| Your request, in full | Sound from the microphone |
| The conversation, with older parts shortened | Pictures of your screen |
| In your apps: text of the front window, its title and web address, and names of open apps | Text in password fields |
| Saved memories, matching skills, up to eight matching lines from older conversations and your open tasks of the last two weeks, unless you turn that off | Your API key, except to the company it belongs to |

riftdrive also hides card-like numbers and common key formats in text from your screen. **It can miss some, and other private text can go along:** names, messages, balances, or a password in plain view.

All of it, with limits: **[docs/DATA.md](docs/DATA.md)**.

## Known problems
- **0.23.14 has little real use behind it.** It came out as two test builds in one evening, after its maker reported that the first one did not hear him. He approved the second as the release. No log of real use of that file was read before it was published. The real-use tests named here were made with 0.23.7 and 0.23.8.
- **A television as loud as you that never pauses: it does not hear you at all.** With generated voices it answered 0 of 12 sentences, in this and every earlier version, and acted on nothing from the television either. Turn the television down or say "riftdrive" in a pause. A real microphone near you may do better; that was not tested.
- **It goes back to chats you had it give work to.** Since 0.23.14, while Talk is on, riftdrive opens such a chat again by itself, up to 12 times for each piece of work, and may write up to two messages there. It moves the pointer and brings that app to the front, each look is two to four requests to your AI model, and it sends what that chat shows. It is built not to say yes, publish, pay or delete for you there, by a list of words, **which can miss some.** Stop ends it. In a real Hermes this was not tested.
- **Background speech:** in a simulation with 400 new phrases, 0.23.8 obeyed 34 that were not meant for it, about 1 in 12. Later versions were not measured with new phrases; with the known ones they did the same. That is not a real room. In a real test of 0.23.7 in Chat Only with a TV on it answered twice without being asked. It is weakest right after you press Talk, before it knows how loud you are. With only a TV on, 0.23.10 obeyed 46 sentences in 66 simulated minutes when it remembered your level; 0.23.9 obeyed 36.
- **Do not rely on your voice to stop it.** "Stop", "stop the task" and similar phrases end the task, but that was tested with written words, not with real speech. It can miss them, and a TV that says "stop" can end your task. The Stop button and the shortcut are the sure way.
- **Words not meant for it can go to your AI model.** For half an hour after a reply, a sentence of up to 60 words about as loud as you, said without the name, is sent to your AI model to ask whether it was meant for riftdrive. The conversation goes along, your screen does not. So something you say to another person, or on the phone, can be sent, and each time is a request on your plan or key. Whether the model judges that rightly was not measured. *Stricter While Others Talk* turns it off, but then more of your requests are missed. Since 0.23.13 that includes sentences that sound like said to a person, within three minutes after a reply, and sentences you say while thinking aloud: after a pause they go to the model as one request for a brief.
- **With a TV about as loud as you it cannot tell you apart.** Say "riftdrive" first, or turn the TV down. A TV clearly quieter than you no longer gets in the way.
- ***Tasks > Go On While I Am Away*** is off until you turn it on. Then riftdrive uses your Mac and your AI plan while you are not there, up to 100 requests a day. It leaves sending, buying, deleting, quitting and commands to you **as far as it recognizes them; it can miss one.** It was tested only on a pretend Mac.
- **In Go you do not see a step before it happens.** Since 0.23.12 the screen shows answers, questions and results, not each step. The marker shows where it is working, and *History* shows what it did afterwards. To see each step as it begins, turn on *Use This Mac > Show What It Is Doing*.
- **It may want its name first.** Until it knows how loud you are, you can leave out "riftdrive" only for about 20 seconds after Talk or a reply. The bar tells you that it did nothing; saying it again teaches it. It remembers your level for each microphone, so this is mostly the first time; *Background Sound > Forget How Loud I Am* starts over.
- **Other voice assistants:** if ChatGPT or another assistant is listening too, riftdrive can take words meant for it. While ChatGPT, Codex, Skydive or Claude is the app in front it leaves ordinary sentences alone, but a request such as "can you ..." can still be taken.
- It can show "heard you, but did nothing" while people talk nearby. Once it knows how loud you are, that is at most once a minute for ordinary sentences.
- **A sentence said twice is carried out.** Since 0.23.13, a sentence that riftdrive heard and did nothing with is taken as a request when it is said again within half a minute, without the AI model judging it. That is also so when somebody else said it, or a television repeats itself.
- **It never asks whether something was meant for it.** When in doubt about a request, the AI model now takes it. It is told to ask before anything that is hard to undo, and can miss that.
- **You see two sentences of an answer.** The rest is behind *More*. A third sentence that mattered is one click away.
- **Words that are only inside a picture are not read** in an app that lists its own text, until you ask about a picture or the AI model asks for them.
- **Slow:** a simple web task took about 36 seconds with 0.23.7. Since 0.23.9 it saves some waits, about a fifth of the time in a simulation of five short tasks.
- It can ask again after a yes when something is new or the AI model insists, or leave a related tab open.
- Searching in Apple Maps can fail, mostly when an open place card hides the search field.
- Without *Watch*, the bar stays dark, also on a light page. *Text Color* in the menu changes that, and the look of the replies.

## What was tested
| Test | Result |
|---|---|
| 0.23.14 offline, on a pretend Mac | 4,022 checks passed |
| 0.23.14, 330 known background phrases, simulated | 28 obeyed, limit 36. 7 more were sent to the AI model to be judged |
| 0.23.14, 270 known requests, simulated | 28 missed, limit 28 |
| 0.23.14, only a TV as loud as you, your level remembered, simulated | 46 sentences obeyed in 66 minutes, limit 99 |
| 0.23.14, hearing with sound: generated voices through Apple's recogniser, no microphone | 98 of 108 sentences answered in nine situations (0.23.12: 85). With a TV as loud as the voice or louder and never pausing: 0 of 12, in every version |
| 0.23.14, switching between tasks, a real Claude model, made-up chats on a pretend Mac | Three runs, all 11 expectations met each time, after a first run with an unfinished version failed 4 |
| **0.23.8, 400 new background phrases, simulated** | **Failed:** 34 obeyed, limit 31. Not measured again since |
| 0.23.8, 200 new requests, simulated | 19 missed. Not measured again since |
| Real use of 0.23.14 | Its maker approved the second test build as the release. No measured test, and no log of the released file was read. Hearing with a real voice, microphone and television, and looking again at a real Hermes chat: not tested |
| Real use of 0.23.13 | Its maker used its test builds for a day and approved the last one. His logs of three of them led to the fixes in the later ones. No measured test, and no log of the released file was read. Thinking aloud, hearing with a television on, and the time saved: not measured |
| Real use of 0.23.12 | Its maker tried the test build and approved it. No measured test. The new wait in a real app, and how much faster it is: not measured |
| Real use of 0.23.11 | No measured test. Whether the AI model judges overheard sentences rightly: not measured |
| Real use of 0.23.10 | Installed on one MacBook, its data stayed intact. No measured test |
| Real use of 0.23.8 in Go, typed, one person | One short task worked, in about 8 seconds |
| Real use of 0.23.7 in Go, TV on, one person | One web task worked, in about 36 seconds |
| Real use of 0.23.7 in Chat Only, TV on | Answered twice without being asked |
| Real API keys, long tasks, Maps search | Not tested on a real Mac |

Details: [0.23.14](docs/releases/0.23.14.md), [0.23.13](docs/releases/0.23.13.md), [0.23.12](docs/releases/0.23.12.md), [0.23.11](docs/releases/0.23.11.md), [0.23.10](docs/releases/0.23.10.md), [0.23.9](docs/releases/0.23.9.md) and [0.23.8](docs/releases/0.23.8.md).

## Questions
**Does it cost anything?** riftdrive is free. Your AI company may charge you, and an API key is charged for every request.

**Does it work without internet?** The commands without AI work, except websites. Chat and bigger tasks need your AI. Talk needs a one-time download from Apple first.

**Is there a version for Intel Macs, Windows or Linux?** No. It needs Apple silicon and macOS 26 or later.

**Which languages?** Talk understands US English.

**Can it see my passwords?** It leaves out password fields and is set to refuse several password apps. A password shown as plain text can still be read and sent.

**How do I update or remove it?** *Check for Updates* opens the page of a newer version. Removing it: [docs/INSTALL.md](docs/INSTALL.md#update-and-remove).

**Is it made by Anthropic, OpenAI, xAI or Apple?** No, and none of them has approved it. Whether your AI company allows its plan in an app like this is up to that company.

**How can I help?** You do not need to code. [Teach it once](docs/TEACH-IT-ONCE.md) is a memory test of about 15 minutes, and there are [four more small tasks](CONTRIBUTING.md). Failures are as welcome as successes. Leave out private text, keys and full logs. Security problems go [here](SECURITY.md) instead.

## Use at your own risk
riftdrive clicks and types on your Mac for you. It makes mistakes, and it can take a risky step without asking.

**You are responsible for**
- What you ask it to do, and what you let it touch
- Watching it work and checking the result
- Keeping backups
- Your AI model: its cost, its rules and what you send to it

**Do not use it for**
- Emergencies, medical care, or anything where a mistake could hurt someone
- Payments, or legal and financial decisions
- Files, messages or accounts you cannot afford to lose
- A Mac or account you do not have permission to use

**We are not responsible for**

riftdrive comes "as is". We do not promise that it is free of errors or right for your purpose. As far as the law allows, we are not responsible for loss or damage from using it. That includes lost or changed files, messages sent, purchases made, missed work and AI model charges.

Nothing here takes away rights the law gives you.

## More
[Help without code](CONTRIBUTING.md) · [Build it](docs/BUILD.md) · [Report a problem](https://github.com/ivanontech/riftdrive/issues/new/choose) · [Security](SECURITY.md) · [Third-party material](THIRD-PARTY.md)

News and questions: [@riftdrive on X](https://x.com/riftdrive). If riftdrive is useful to you, a star on this page helps other Mac users find it.

License of the code: [Apache License 2.0](LICENSE)
