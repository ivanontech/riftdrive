# Privacy: what leaves your Mac

This describes riftdrive 0.23.14 test 1. It follows [riftdrive.com/privacy](https://www.riftdrive.com/privacy), which was written for 0.23.6. New since then: Check for Updates asks GitHub, lines from older conversations can go along with a request, words without the name can go to your AI model to ask whether they were meant for riftdrive, and riftdrive can read its own menu and the menu bar.

- riftdrive works on your Mac. **We do not receive your requests, your screen, your memories or your keys.** There is no tracking.
- **The AI company you choose does receive text from you**, and more of it than just your question.
- Learning, and sending your saved memories and matching lines from older conversations along, are on from the start. You can turn both off.

## It depends on the mode
| Mode | Screen text sent |
|---|---|
| Chat Only | No new screen text. What an earlier task noted from your screen can still be in the conversation |
| Ask Before Each Step, Go | Yes, during tasks in your apps |

Your words, the conversation, the task list, memories, skills and learning work the same way in all three. **Words the microphone picked up by mistake, from a TV or another person, can go along as if you had said them.**

**Words without the name.** In the half hour after a reply, a sentence of up to 60 words about as loud as you, that may not be meant for riftdrive, goes to your AI model to ask whether it was. This conversation goes along, your screen does not. If it was not for riftdrive, it is not kept here. What the AI company keeps is up to its terms. *Stricter While Others Talk* turns this off, but then it also misses more of your requests. Since 0.23.14 more is judged this way while you are working with riftdrive, that is while a task runs or for three minutes after a reply, and for about 20 seconds after Talk: a sentence from a voice a little quieter than yours when nobody else is heard, a single word, and a sentence from a voice as loud as yours was in earlier sessions. **While a task runs, such a sentence goes to that task at once, and the task sends your screen as in any of its steps.**

**Timings in the log.** The diagnostics log on your Mac now also says how long things took: from your last word to the decision, how far the written word was behind its sound, whether the phrase was ended by the silence of the room, how long a look waited for a newer picture, whether Claude Code was already started and which model it named, how long an answer was in letters, and when its first words came. Numbers only, never what was said or answered. The log stays on your Mac unless you send it to somebody.

**Words that may not be for riftdrive.** riftdrive does not ask you whether a sentence was meant for it; your AI model judges that, without your screen. Since 0.23.13 this includes sentences that sound like said to a person ("are you coming too?"), but only within three minutes after a reply or while it works, at your own loudness, and not after the model said you were talking to somebody else, for a minute and a half. So a remark to somebody in the room can reach your AI provider then. *Stricter While Others Talk* turns the judging off.

**Thinking aloud.** Sentences you say that are no request are kept for up to three minutes, on your Mac and only in memory; with "I have an idea", for up to five. When you pause, they go to your AI model as one request without the screen, with your conversation and, if *Send Along With Requests* is on, your memories, like any other request. A sentence from a television or another person that is as loud and clear as you can get in among them; the AI model is told to answer nothing when it is not an idea, and then nothing is kept. Sentences with a password or key that riftdrive recognizes are not kept. *Stricter While Others Talk* turns all of this off. The log notes how many sentences, never the words.

**Looking again at other assistants' chats.** When you have riftdrive give work to a chat, for example in Hermes, it opens that chat again by itself while Talk is on and sends its text to your AI model, as in any task, up to 12 times for each piece of work. The name of the app and the chat, what was asked and what was seen last are kept with your tasks on this Mac. Stop ends it.

**While you are away.** If you turn on *Tasks > Go On While I Am Away*, riftdrive reads your screen and sends its text, as in any task, while you are not there. It is off at first.

## What goes to the AI model with each request
One task can take many requests.

| What | At most |
|---|---|
| What you ask, with your corrections | In full |
| This conversation, older parts shortened | About 48,000 characters |
| The end of the conversation before, if it was with the same AI model within a day | About 12,000 characters |
| Up to eight lines from older conversations with the same AI model, when words match your request. After *New Task* only when you ask about one, such as "last time". Off with *Memory > Send Along With Requests* | About 4,000 characters |
| A list of your tasks and how far each one got | The last six, and up to six older ones that are still open. Also up to eight open ones from older conversations with the same AI model, from the last two weeks. After *New Task* only when you ask what is open. Off with *Memory > Send Along With Requests* |
| In your apps: text and controls of the front window, its title and web address, and the names of open apps | About 24,000 characters, and 20 app names |
| Text from earlier screens of the same task | About 14,000 characters, from up to six pages |
| Your saved memories, the matching ones first | About 12,000 characters |
| Skills that match your request | Three |

**Web addresses** go along with everything after ? and #, up to 300 characters. That can hold search words or a private link.

**Hidden:** password fields. In text from your screen, card-like numbers, common key formats and mixed strings of 32 or more letters and numbers become [hidden]. **Other private text on the screen can go along:** names, addresses, messages, balances, shorter codes and passwords in plain view.

**Which apps.** Before the first task in your apps, riftdrive asks whether the AI model may read any app or whether to ask for each one. **A yes counts for every model you connect, also for an API key you add later.** To take it back, turn off *Read Any App During Tasks* under *Use This Mac*. riftdrive does not work in System Settings, Keychain Access, Apple Passwords, 1Password, Bitwarden, Dashlane or LastPass. Other password apps are not on the list.

**Not sent:** sound and pictures. macOS turns both into text on your Mac.

What the AI company does with the text, and how long it keeps it, is up to its own terms and your settings there.

## The menu and the menu bar
Only when you ask about riftdrive's own menu, its lines go to the AI you chose, without the names of tasks and routines, your account or your own server. For a task that needs the menu bar, the names of the icons there and of the apps they belong to go along, and the text of a menu or panel opened from one. Password apps and System Settings are left out, but a menu can still show private text.

## Memories and learning
Saved memories and matching skills go to the AI company **from the start, without a question**. To keep them on your Mac, turn off *Send Along With Requests* under *Memory*. Each AI model has its own switch. It does not take back what was already sent.

After some tasks riftdrive sends the same AI model one more request, to find preferences worth keeping. It holds up to 24 recent requests, up to 40 menus, keys and apps it used and, unless sharing is off, up to 40 memories and 8 skills. **With an API key you pay for it too.** Turn it off with *Learn by Itself* under *Memory*.

## Your API key
It is saved encrypted on your Mac, with the encryption key in your login Keychain, and sent only to the company it belongs to. *Check* sends the key and none of your words. If you remove the key you are using, riftdrive goes back to Claude without saying so.

## What stays on your Mac
Memories, skills, conversations, sign-ins and keys are saved encrypted in `~/Library/Application Support/com.riftdrive.app`. There is no private mode, so do not tell it secrets. The diagnostics log has times, app names and numbers, not what you said. How loud you usually are is kept as one number for each microphone. It is loudness only and cannot recognise a voice.

## Other contacts
- **Check for Updates**, only when you choose it, asks GitHub for the list of versions. It sends nothing about you or your version, but GitHub sees your IP address. The download page then opens in your browser.
- **GitHub** sees your IP address and account when you use these pages, under its own terms.
