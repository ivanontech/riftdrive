# Help riftdrive

**You do not need to write code.** The most useful thing right now is to try riftdrive on harmless things and tell us what happened, also when it failed.

riftdrive is an early preview. It makes mistakes, and in *Go* mode it acts without asking. Please read [Use at your own risk](README.md#use-at-your-own-risk) first.

## Pick a small task
| Task | Needs riftdrive? | Start here |
|---|---|---|
| **Teach it once:** a memory test of about 15 minutes | Yes | [docs/TEACH-IT-ONCE.md](docs/TEACH-IT-ONCE.md) |
| **Install walkthrough:** install it and write down where you got stuck | Yes | [Report an install](https://github.com/ivanontech/riftdrive/issues/new?template=install-walkthrough.yml) |
| **Make one sentence clearer** in the guides | No | [See below](#change-a-sentence-in-the-browser) |
| **Routine recipe:** share steps others can copy | Yes | [docs/ROUTINES.md](docs/ROUTINES.md) |
| **Short clip:** up to 30 seconds of a real result | Yes | [See below](#short-clips) |

All open tasks: [issues labelled "no code needed"](https://github.com/ivanontech/riftdrive/issues?q=is%3Aissue+is%3Aopen+label%3A%22no+code+needed%22). You do not have to ask before you start, and several people can do the same one.

To run riftdrive you need a Mac with Apple silicon, macOS 26 or later, and your own AI account or a model on your own computer. [Installing](docs/INSTALL.md) takes about ten minutes.

## Keep private things out
**Everything on GitHub is public, also your user name.** Copies can stay even after something is deleted.

- Use made-up preferences and empty documents, not your real work, messages or accounts.
- Do not post API keys, passwords, whole logs, conversations, or names and addresses of people.
- Look at a screenshot or clip before you post it: other windows, notifications, file names, browser tabs, the menu bar.
- riftdrive sends text to the AI you choose, and that can include text from the window in front. [What leaves your Mac](docs/DATA.md)

| Fine to post | Please do not post |
|---|---|
| "I said: Remember that I like answers as a list" | Your real health, family, money or work details |
| "It answered without using it" | A copy of your whole conversation |
| A picture of only the riftdrive bar on an empty desktop | Your full screen with mail or messages open |

Found a security problem? [Report it privately](SECURITY.md), not as an issue.

## Failures count
"It did not work" is a full contribution when you say what you did and what you saw. We count failures in the same table as successes and do not ask anybody to change a result.

## Change a sentence in the browser
You need a free GitHub account, nothing else.

1. Open a guide, for example [INSTALL.md](docs/INSTALL.md) or [USE.md](docs/USE.md).
2. Press the pencil (*Edit this file*). GitHub makes your own copy.
3. Change one thing: a confusing sentence, a typo, a missing step.
4. Press *Commit changes*, then *Propose changes*, then *Create pull request*. Say in one line what confused you.

Prefer not to edit? [Open an issue](https://github.com/ivanontech/riftdrive/issues/new?template=confusing-docs.yml) with the sentence and what you thought it meant. That counts too.

Please keep warnings and limits in. We will not merge a text that makes riftdrive sound safer or more tested than it is.

## Short clips
Up to 30 seconds, one real result, cut for length if you like but not sped up or staged. A clip of a failure is welcome.

1. Empty desktop, other apps closed, a Focus on so that no notification appears.
2. Record only the area around the riftdrive bar (Shift-Command-5). No other people's voices, no music.
3. Watch it once in full, then attach it to the [clip task](https://github.com/ivanontech/riftdrive/issues?q=is%3Aissue+is%3Aopen+label%3Aclip). Write the riftdrive version and the AI model next to it.

We use a clip elsewhere, such as on the website or on X, **only if you write that we may.**

## Credit, only if you want it
Say so in your report: your GitHub name, another name, or no credit. Without a clear yes we list nobody. Names go into [CONTRIBUTORS.md](CONTRIBUTORS.md) and may be thanked in release notes. Ask at any time and we take your name out; older versions of the file stay in the project's history.

## Code
Ideas and fixes are welcome, but please open an issue before a larger change. [Build it](docs/BUILD.md), keep a pull request to one thing, and say how you tested it and on which Mac. riftdrive is small on purpose: only Apple's own frameworks.

Contributions are under the project's [Apache License 2.0](LICENSE).

## Be kind
Be patient and friendly, and talk about the work, not the person. We remove insults, harassment and other people's private details, and may block who keeps posting them.
