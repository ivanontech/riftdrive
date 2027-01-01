# Install and set up

About ten minutes. You need a Mac with Apple silicon and macOS 26 or later.

## 1. Install
1. Download the file ending in `.dmg` from the [0.23.13 test 1 page](https://github.com/ivanontech/riftdrive/releases/tag/v0.23.13-test1).
2. Optional check: in Terminal, run `shasum -a 256 ~/Downloads/riftdrive-0.23.13-TEST1.dmg` and compare it with the number on the release page.
3. Open the DMG, drag riftdrive to **Applications**, then eject the DMG.
4. Open riftdrive from Applications. macOS asks once whether to open an app from the internet. **If macOS says that it is damaged or cannot be checked, stop.** Do not go around the warning; download it again from the releases page.

## 2. Read the notice
riftdrive shows *Before You Use It* until you press **I Understand**. You find it again in the riftdrive menu. No riftdrive key or account is needed.

## 3. Choose an AI model
riftdrive comes without one. Every choice needs an account of your own, except a server you run yourself.

| Choice | Do this | Paid by |
|---|---|---|
| **Claude plan** | Install [Claude Code](https://code.claude.com/docs/en/setup), sign in to it, then press **Connect** | Your Pro, Max or Ultra plan |
| **Anthropic API key** | **Claude > Set Up an API Key…**, paste, **Check**, choose a model, **Use This Key** | Your Anthropic account, for every request |
| **OpenAI API key** | **ChatGPT > Set Up an API Key…**, the same steps | Your OpenAI account, for every request |
| ChatGPT plan | **ChatGPT > Set Up ChatGPT…**. OpenAI may refuse it for this app | Your ChatGPT plan |
| Grok | **Grok > Set Up…**, through xAI's Grok Build | Your Grok plan |
| Your own server | **Your Own Model > Set Up…** | You |

Never paste a key into the conversation or a bug report. Only the key window is for it.

## 4. Permissions
macOS asks for each one. You can skip any of them.

| Permission | For | Without it |
|---|---|---|
| Speech to text | A one-time download from Apple | You type |
| Microphone | Talk, from Talk until Stop | You type |
| Accessibility | Reading windows, clicking and typing | It can only chat |
| Screen Recording | Only Watch and Record | Everything else works |

If Setup says **Reopen to finish**, quit riftdrive and open it again.

## 5. First try
1. Open an empty TextEdit document.
2. Press **Talk** and say "Write a short note about lighthouses in TextEdit".
3. It asks whether the model may read the apps you use during tasks. **Any app** counts for every model you connect later. **Ask for each** asks per app.
4. Say "now make it shorter". You do not have to repeat what "it" is.

As soon as you allow Accessibility, riftdrive is in **Go** and does not ask before a step. To be asked, choose **Use This Mac > Ask Before Each Step**. It keeps your choice.

## If something does not work
| You see | Try |
|---|---|
| Claude Code not found | Install it, then **Check Again**, or **Choose File…** |
| Not signed in | **Sign In…**, or run `claude` in Terminal and sign in there |
| "The last download did not finish" | Quit riftdrive, open it again and retry |
| "not sure that was for me" | Say "yes", or say it again closer to the Mac |
| It lets go of the mouse | You moved it. That is meant |
| Talk obeys the television | Turn the TV off while you say your first request after Talk, choose **Stricter While Others Talk**, or use a headset |

## Update and remove
**Update:** quit riftdrive, drag the new version to Applications and choose **Replace**. Your data stays.

**Remove:** first delete memories and tasks in the app if you want them gone, then quit it and move it to the Trash. Its data is in `~/Library/Application Support/com.riftdrive.app`. Turn off its permissions in System Settings under Privacy & Security.
