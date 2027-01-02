# Teach it once

Tell riftdrive one thing. Start a new task. Does it still know? It takes about 15 minutes once riftdrive is [installed](INSTALL.md) with an AI model. No code, no microphone needed.

**We want the misses as much as the hits.**

## Before you start
- Choose *Use This Mac > Chat Only*. Then riftdrive only answers: it does not click, type or read your apps.
- **Make a preference up.** What you type goes to the AI you chose, and a saved memory goes along with later requests until you delete it or turn off *Memory > Send Along With Requests*.
- With an API key, the AI company charges for each request. The test needs a handful.

## Pick a pair, or invent one
We have not tried these, so we do not know how they turn out.

| Teach it | Ask before and after |
|---|---|
| Remember that I like answers as a numbered list | How do I repot a plant? |
| Remember that I prefer trains to planes | How could I travel from Paris to Lyon? |
| Remember that my favorite color is green | Suggest a color for a new notebook |

## The test
1. **Ask the question** and note the answer in a few words.
2. **Teach it:** type "Remember that ...". It should answer "I will remember: ...".
3. **Start fresh:** choose *New Task* in the riftdrive menu.
4. **Ask the same question again,** word for word. Do not mention the preference.
5. **Judge it:** *used*, *partly*, *not used*, or *could not tell*. If the first answer already fitted the preference, that is *could not tell*.
6. **Optional:** quit riftdrive, open it again and repeat step 4.
7. **Clean up:** type "Forget that ..." with the same words, and check under *Memory* that it is gone.

Please report your first try, not the best of several. If you tried more often, tell us how many.

**[Report your result](https://github.com/ivanontech/riftdrive/issues/new?template=teach-it-once.yml)**. The form asks for the result, the version and the model, and whether you want credit.

## Results
From reports on GitHub, counted by hand. Every complete report counts, whatever the result.

| | Used | Partly | Not used | Could not tell |
|---|---|---|---|---|
| Community reports | 0 | 0 | 0 | 0 |

Last counted: January 2, 2027.

**Our own example is not in the table.** In one recorded run with riftdrive 0.23.10 and a small local model, "What high-protein dinner should I cook tonight?" got salmon. After "Remember that I'm vegetarian" and a new task, the same question got stuffed peppers with quinoa and black beans. We chose that question after earlier runs with a vaguer one did not show a clear difference, so it is an example and not a measurement.

A few reports say what happened to those people. They are not a success rate.
