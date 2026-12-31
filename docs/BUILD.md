# Build

Needs Xcode or its command line tools with the macOS 26 SDK. Nothing is downloaded; only Apple's own frameworks are used.

```
./build.sh
```

The app is written to `build/riftdrive.app`, signed only for this Mac, with the ID `local.riftdrive.source`. It never touches the data of the released app. It needs no riftdrive key. The released app is compiled with this same script and then signed.

## How this source belongs to the download
The DMG on the releases page is made from exactly this folder. Only the script that signs it and sends it to Apple is not included. `SOURCES.sha256` lists every file. Your build will not be the same byte for byte, because of the signature, the ID and the compiler version.

## Where things are
| File | What |
|---|---|
| `Converse.swift` | The app: Talk, the queue, which model is asked |
| `Agent.swift` | The loop: look, ask, act, look again |
| `Plan.swift` | Instructions for the model, reading its reply, rules for steps |
| `TaskBook.swift`, `Recall.swift` | Conversations, tasks and what of them is sent along |
| `Mind.swift`, `Learn.swift` | Memories, skills, learning |
| `Turns.swift` | Was that for riftdrive? |
| `VoiceMemory.swift` | Keeps how loud the owner is |
| `Eyes.swift`, `Hands.swift`, `Grip.swift` | Reading windows, clicking, letting go |
| `Client.mm`, `Grok.swift`, `OpenAI.swift`, `ApiModel.swift`, `OwnModel.swift` | The models |
