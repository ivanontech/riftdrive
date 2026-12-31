# riftdrive

A voice-first assistant for the Mac. Press Talk, say what you want, and it works in your apps with the AI model you choose. It costs nothing and needs no riftdrive key. **You bring your own AI account.**

**Website:** [www.riftdrive.com](https://www.riftdrive.com)

> [!WARNING]
> **Preview. Use at your own risk.** riftdrive clicks and types on your Mac for you. It makes mistakes, and it can take a risky step without asking. **We are not responsible for mistakes it makes**, as far as the law allows. Read [Use at your own risk](#use-at-your-own-risk) first.
>
> - **It acts without asking.** Once you allow it to control your Mac, *Go* is on: it does not ask before a step, not even before it sends, buys or deletes.
> - **It can take a TV or another person for you.** It failed its newest test for this. Do not use Go near a TV or other people.

## Download
**[Open the releases page](https://github.com/ivanontech/riftdrive/releases)** and take the file ending in `.dmg` from the newest version. "Source code" there is not the app. The app is signed by Warren Baum and checked by Apple.

You need a Mac with Apple silicon (M1 or newer), macOS 26 or later, and US English for Talk. You can type instead.

## Features
Real use so far is one person's Mac. "Offline" means tests with a pretend Mac and made-up requests, not real use.

| Feature | What it does | Modes | Tested |
|---|---|---|---|
| **Talk or type** | Press Talk and speak, or type. macOS turns speech into text on your Mac | All | Real use with 0.23.7. It answered a TV twice |
| **Works in your apps** | Reads the window in front, then clicks, types, scrolls and uses menus. The model can send up to eight steps at once; then it looks again | Ask, Go | One real web task with 0.23.7. Long tasks offline only |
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
4. **Stop** in the bar, or Control-Shift-Command-Period from any app, ends a task. It cannot undo a step.

Each step in detail: **[docs/INSTALL.md](docs/INSTALL.md)**. Modes, hearing, tasks: **[docs/USE.md](docs/USE.md)**.

## Privacy in short
- We do not receive your requests, your screen, your memories or your keys. There is no tracking.
- **The AI company you choose receives text from you, and more than just your question:** the conversation, in your apps the text of the front window with its title and web address, and your saved memories. Words picked up by mistake go along too.
- Sound and pictures stay on your Mac. Learning, and sending memories along, are on from the start; you can turn both off.

All of it, with limits: **[docs/DATA.md](docs/DATA.md)**.

## Known problems
- **0.23.8 was tested offline only** before its release. The real-use tests named here were made with 0.23.7.
- **Background speech:** in a simulation with 400 new phrases it obeyed 34 that were not meant for it, about 1 in 12. The version before obeyed 35. That is not a real room. In a real test of 0.23.7 in Chat Only with a TV on it answered twice without being asked. It is weakest right after you press Talk, before it knows how loud you are.
- **Slow:** a simple web task took about 36 seconds.
- It can ask again after a yes, or leave a related tab open.
- Searching in Apple Maps can fail, mostly when an open place card hides the search field.

What was tested: [docs/releases/0.23.8.md](docs/releases/0.23.8.md).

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
[Build it](docs/BUILD.md) · [Report a problem](SECURITY.md) · [Third-party material](THIRD-PARTY.md)

License of the code: [Apache License 2.0](LICENSE)
