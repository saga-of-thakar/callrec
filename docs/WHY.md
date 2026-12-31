# Why I built calltape, and the business case

## The problem

My work runs on calls: customers, partners, my own team. The decisions, numbers and promises are spoken, and most are never written down. Notes catch some of it, and taking notes means listening less.

A recording fixes that, but only if it is easy to start, works on any calling app, and can be trusted. The usual options each had a catch:

| Option | The catch |
|---|---|
| The meeting app's own recorder | Often needs the host's permission or a paid plan. Every app is different, and it does not cover a call made elsewhere. |
| A meeting bot that joins | An extra participant in a customer conversation. The audio goes to another vendor. |
| A virtual audio driver | A system-level install, which often needs admin rights. |
| A phone on the desk | Poor sound, and nothing at all if you use earphones. |

I wanted one command that works for any app, needs no admin rights, and keeps the file on my own machine.

## What it changes

**1. You can listen.** One person can run the call and still have a full record.

**2. The details survive.** The exact number, the exact objection and who promised what are in the file, not in someone's memory.

**3. It feeds everything after the call.** This is the largest gain. A recording becomes a transcript, which `calltape transcribe` does on the same Mac. A transcript becomes a summary, action items, a CRM entry and a follow-up draft. My [meeting wrap-up agent](https://github.com/saga-of-thakar/claude-agent-skills/tree/main/meeting-wrap-up) does that last part. No recording means nothing for the agent to work on.

**4. Video keeps what sound loses.** In a demo or a process walkthrough, people say "this one here" and point. The screen is the information.

## Who gains

| Team | Use |
|---|---|
| Sales and customer success | Accurate follow-ups and clean handovers |
| Product and implementation | Requirements in the customer's own words, with the screen they were looking at |
| Hiring and training | Review a real call instead of describing one |
| Founders and operators | One person covers more calls without losing the detail |

## Work out the value for your team

I have not measured the saving, so here is the sum rather than a claim:

```
hours saved per week = people x calls per person per week x minutes of write-up saved per call / 60
```

**An example with made-up inputs:** 10 people, 8 calls each per week and 10 minutes saved per call gives about 13 hours a week. Put in your own numbers.

The sum leaves out the harder value: a missed commitment, or a requirement built wrong because it was remembered wrong. One of those can cost more than the hours.

**The cost side:** the software is free and there is no fee per user. The real costs are setup on each Mac, disk space, and a clear rule on consent and on how long recordings are kept.

## Decisions I made

- **Local first.** calltape uploads nothing. Transcription runs on the Mac too, so a customer call does not have to go to another vendor to become text.
- **Use what is already trusted.** For video, calltape drives OBS instead of writing a new screen recorder. OBS is mature, and it was the part I could reuse.
- **Hinglish as it is spoken.** My calls mix Hindi and English. A transcript that translates them loses the exact words, so I chose a model that keeps them.
- **Two tracks, mixed later.** Recording both sides apart lets a quiet mic be fixed without touching the other side.
- **Check the result, not the process.** After three recordings with no picture, calltape looks inside the video file itself. "No error" was not proof.
- **No admin rights, by design.** It uses the normal macOS permission prompts and does not go around them. If your company manages your Mac, ask before you install.

## When not to use it

- When the people on the call have not agreed to be recorded.
- When your company requires an approved recorder, or central storage and retention.
- When you need live captions, or a shared team library. calltape makes files. It does not manage them.
