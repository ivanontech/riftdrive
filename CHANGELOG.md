# What's changed

Newest first. The full notes of each version, with what was tested, are in [docs/releases](docs/releases).

## 0.23.14
What changed since 0.23.13. First published as 0.23.14 test 2, the same file:
- A normal voice is heard again after sentences that were held back: they no longer count as a television, and a yes from the AI model settles how loud you are.
- A softer voice, and a sentence with a stray word of the television in it, are judged by the AI model while you work with riftdrive instead of being dropped.
- The first word of a sentence is no longer cut off.
- Your newest words come first. Something else you ask for during a task becomes a task of its own, and the earlier one goes on afterwards where it was.
- Work given to another assistant, for example a chat in Hermes, is looked at again while Talk is on, and you get the result with an opinion.
- "Pause for a minute", "hold on" and "go on" work at once. "Where are we?" is answered from the list of tasks.
- Fewer questions about things that can be undone, and "heard you, but did nothing" appears less often.
- The pointer is slower and the dart stays longer, also where riftdrive types.
- Stop ends thinking aloud too.

## 0.23.14 test 2
What changed since 0.23.14 test 1:
- A normal voice is heard again: your own held-back sentences no longer count as a television.
- Raising your voice no longer makes the raised voice the usual one, and a softer voice is judged while you work with riftdrive.
- The first word of a sentence is no longer cut off.
- Something else you ask for during a task becomes a task of its own; the earlier one goes on afterwards where it was.
- Work given to another assistant, for example a chat in Hermes, is looked at again while Talk is on, and you get the result with an opinion.
- "Pause for a minute", "hold on" and "go on" work at once.
- "Where are we?" is answered from the list of tasks.
- Fewer questions about things that can be undone.
- The pointer is slower and the dart stays longer, also where riftdrive types.

## 0.23.14 test 1
What changed since 0.23.13:
- Your newest words come first: what you say while riftdrive works is done before the earlier work goes on.
- During a task, a sentence riftdrive is not sure about goes to the task at once instead of being held back or waiting for the task to end.
- More is judged instead of answered with "heard you, but did nothing": a slightly quieter voice when nobody else is heard, one word, the first sentence after Talk.
- That line appears only for short sentences, and once in half a minute.
- Stop ends thinking aloud too.

## 0.23.13
What changed since 0.23.12. First published as 0.23.13 test 5, the same file:
- A sentence you say again after "heard you, but did nothing" is taken for certain, with a television on too.
- What riftdrive took by its own rules is handed to the AI model as meant for it, so the model no longer answers it with nothing.
- One such answer no longer makes riftdrive forget how loud you are, unless a voice as loud as yours is talking on.
- Two sentences on screen, and a question at the end if there is one. The rest is behind More.
- Claude Code is started ahead with the right text again, so a request in Go no longer has to start it anew.
- The words in the picture of the screen are read only when the app says little about itself, when you ask about a picture, or when the AI model asks.
- The AI model is told not to add a wait after every click.
- It no longer asks "was that for me?". The AI model decides, and the bar says when nothing was done; saying it again is enough.
- Fewer sentences are held back within three minutes after a reply or during a task: the AI model judges them, without the screen.
- Thinking aloud becomes a brief: sentences that are no request are kept for a few minutes, and when you pause the AI model is asked once for what you want, its parts and what is missing. Nothing is done from it until you say "do it" or "send it to Hermes". "I have an idea" opens it on purpose.
- More works at once, without the AI model: "go to Hermes", "bring up Safari", "page down", "scroll down a bit".
- A scroll takes a place in the window that riftdrive's own panel does not cover, and on the part that scrolls.
- The end of what you say is counted from your voice, not from the written words, when the room has been quiet since. About 0.8 seconds sooner.
- An open riftdrive menu no longer holds back answers and heard words. Nothing is clicked or typed while it is open.
- No wait of 2 seconds on every look while Watch is on.
- In Go, the AI no longer writes commentary that is not shown.
- Quitting an app that asks about unsaved work is given up after 4 seconds, not 15.
- More timings in the diagnostics log, in numbers only.

## 0.23.12
What changed since 0.23.11. First published as 0.23.12 test 2, the same file:
- The screen shows answers, questions and results only. It does not repeat your request, show your words as you speak, name each step or show what the AI says as it works. *Use This Mac > Show What It Is Doing* brings that back.
- The AI model can wait until the screen holds still, instead of a fixed time and another look.
- A plain answer from ChatGPT appears while it is written.
- A smaller, black pointer, without the name tag while it works.
- The bar changes the moment something changes.
- The diagnostics log has timings, in numbers only.

## 0.23.11
What changed since 0.23.10. First published as 0.23.11 test 4, the same file:
- Needs the name "riftdrive" less: for half an hour after a reply it asks your AI model whether a sentence without the name was meant for it. A television clearly quieter than you does not get in the way.
- Asks for the same permission once. A "yes" counts for the rest of that task, also without the name.
- Knows open tasks from the last two weeks, also after a restart. Quitting or sleep no longer ends a task.
- New menu line, off at first: *Tasks > Go On While I Am Away*.
- The bar names the task and what is being done for it. "Listening" and "Thinking" are gone; "Slow connection" after 6 seconds without an answer.
- The bar says so when it hears you but holds your words back, and asks sooner when you try again. "You're not answering me" gets an answer on the bar.
- Some of what is said near the Mac goes to your AI model to be judged. *Stricter While Others Talk* turns that off.

## 0.23.10
What changed since 0.23.9. First published as 0.23.10 test 1, the same file:
- Remembers how loud you are after Stop and after quitting, for each microphone.
- Asks "was that for me?" while it is still learning that, instead of dropping what you said.
- New menu line: *Background Sound > Forget How Loud I Am*.
- A TV about as loud as you gets through a little more often after Talk.

## 0.23.9
What changed since 0.23.8:
- Saying "stop" ends the task and keeps listening. "Stop listening" and the Stop button turn the microphone off.
- "Can you hear me?" gets an answer on the bar, and the bar says when the name is needed.
- Asks "was that for me?" less often.
- Fewer waits during tasks.
- Up to eight matching lines from older conversations can go to your AI model. *Memory > Send Along With Requests* turns that off.
- Reads its own menu and the menu bar when you ask.
- Replies are black on white, and go away by themselves.
- Donate opens GitHub Sponsors.
