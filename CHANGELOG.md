# What's changed

Newest first. The full notes of each version, with what was tested, are in [docs/releases](docs/releases).

## 0.23.11 test 4
What changed since 0.23.11 test 3. Everything since 0.23.10 is this list and the one below it:
- Answers with a television on: only talk about as loud as you stops the check with your AI model and the line on the bar, not a quieter television.
- Sentences of up to 60 words, and sentences with "he", "she" or "I said", go to that check. What you say during a task is checked when it is over.
- The bar names the task and what is being done for it. "Listening" and "Thinking" are gone; "Slow connection" after 6 seconds without an answer.
- More of what is said near the Mac goes to your AI model to be judged.

## 0.23.11 test 3
What changed since 0.23.10:
- Needs the name "riftdrive" less: for half an hour after a reply it asks your AI model whether a plain sentence was meant for it.
- Asks for the same permission once. A "yes" counts for the rest of that task, also without the name.
- Knows open tasks from the last two weeks, also after a restart. Quitting or sleep no longer ends a task.
- New menu line, off at first: *Tasks > Go On While I Am Away*.
- The bar says so when it hears you but holds your words back, and asks sooner when you try again.
- "Just talk" is shown only when that is true. "You're not answering me" gets an answer on the bar.
- Some sentences said to others near the Mac go to your AI model to be judged. *Stricter While Others Talk* turns that off.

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
