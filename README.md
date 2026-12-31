# calltape

Record a call on your Mac, then turn it into text. **Audio** (both sides) or **video** (screen plus both sides), and a transcript that handles Hindi and English mixed in one sentence. No audio driver, no admin rights, no meeting bot, no cloud.

```sh
calltape audio "design review"    # system sound + mic            -> .m4a
calltape video "design review"    # screen + system sound + mic   -> .mp4
calltape transcribe             # the latest recording         -> transcript.md
```

Press Ctrl+C to stop. The file is named for you: `design review, 4 Dec 2026, 42 min 15 sec.m4a`.

Why it exists, and what it is worth to a team that runs on calls: **[docs/WHY.md](docs/WHY.md)**

> **Tell people you are recording, and get their consent.** Many places require it by law, and your company may have its own rules. calltape does not announce itself to the other side.

## What it does

| | `calltape audio` | `calltape video` |
|---|---|---|
| Records | Everything you hear, and your mic | The same, and your screen |
| How | Core Audio process tap, built into macOS | Drives OBS over its local websocket |
| Output | One mixed `.m4a`, plus separate tracks in `raw/` | One `.mp4`, up to 1920 wide |
| macOS asks for | System Audio Recording, Microphone | Screen Recording and Microphone (for OBS) |

- **Same result with earphones, AirPods or speakers.** Sound is taken digitally from macOS, not picked up from the room.
- **Survives device changes.** The code handles plugging in earphones mid-call: it restarts the mic and converts the new sound format.
- **Lifts a quiet mic.** Your voice and the other side are recorded apart, then your side is cleaned and raised before mixing. `--no-level` turns this off.
- **Saves when things go wrong.** Closing the Terminal window saves the recording. After a crash, the next `calltape audio` recovers the unfinished file.
- **Never overwrites a recording.**

## Transcribe: made for Hinglish

```sh
calltape transcribe                          # the latest recording
calltape transcribe "call.m4a"               # any audio or video file
```

Many calls in India switch between Hindi and English inside one sentence. The general speech models I tried either translated the Hindi or mixed two scripts. calltape uses [Whisper-Hindi2Hinglish-Apex](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Apex), an open model that writes Hindi in Roman letters, the way people type it.

A real output, from a computer-voice test clip:

```
[00:00:00] Namaste, aaj ki meeting mein ham project ki delivery date ke baare mein
baat karenge. Client ko agle haphte tak demo chaahie. ...
```

What I compared, on one real call of 8 min 18 s, on an M1 Pro:

| Method | Time | Result |
|---|---|---|
| Whisper in Python, on the CPU | about 12 min | Translated the Hindi into English |
| whisper.cpp on the GPU | 1 min 33 s | Mixed scripts, and misheard numbers |
| Apex, the whole call in one pass | 2 min 54 s | No times, and a repeating loop at the end |
| **Apex, cut at pauses** (used here) | **1 min 20 s** | Times on every piece. Weaker on the first words of a piece. |

This is one call, so treat it as why I chose it, not as a benchmark.

- **It runs on your Mac.** The first run downloads the model (about 1.6 GB) and its Python packages. The recording is never uploaded.
- **Your own words.** Put names and terms in `~/.config/calltape/terms.txt`, one per line, as `heard = right`.
- **It never overwrites a transcript.** The untouched model output stays in `raw/`, so you can check the clean-up.
- **It does not label speakers, and it can mishear numbers.** Check every figure against the recording.

It needs [uv](https://docs.astral.sh/uv/) and ffmpeg: `brew install uv ffmpeg`.

## Install

You need macOS 14.2 or later for the audio tap, the Xcode command line tools, and ffmpeg. Video also needs [OBS](https://obsproject.com) in `/Applications` or `~/Applications`. I have only run it on macOS 27.

```sh
xcode-select --install          # if you do not have swiftc
brew install ffmpeg
git clone https://github.com/saga-of-thakar/calltape && cd calltape
./install.sh                    # builds, then installs into ~/.local
```

macOS asks for permission the first time. Recordings go to `~/Movies/calltape`. Set `CALLTAPE_DIR`, or use `-o DIR`, to change that. Run `calltape` alone to see every option.

## The bug that shaped it: perfect sound, no picture

Three video recordings came out with clear sound and nothing on screen but my desktop wallpaper. Nothing had reported an error.

The permission was fine. So was the setting that hides OBS from its own capture. The common factor was that OBS had been open for a day or more each time. Recordings from a fresh OBS were good.

I do not know why OBS does this. So I made two changes:

1. **Avoid it.** `calltape video` always starts a fresh OBS.
2. **Prove it, every time.** A small magenta and green badge shows on screen for 4 seconds at the start. calltape then reads the video file that is being written and looks for the badge. If it is missing, you get a red warning while there is still time to restart.

The second change matters more. A recorder that fails silently is worse than none, because you stop taking notes.

## How it works

```
calltape audio   Core Audio tap ──┐
                microphone ──────┴─> two temporary files ─> ffmpeg: align, clean, mix ─> .m4a

calltape video   calltape.sh ─> fresh OBS ─> records screen, system track, mic track
                check.sh   ─> badge on screen ─> is it in the file? ─> OK, or red warning
                                                       ffmpeg: mix the two tracks ─> .mp4
```

- `Sources/calltape/Core.swift`: names, folders and the mixing recipe. No permissions needed, so it is testable.
- `Sources/calltape/main.swift`: the audio recorder and the OBS controller.
- `scripts/calltape.sh`, `check.sh`, `closeobs.sh`: the fresh start of OBS and the picture check.
- `scripts/transcribe.py`: cuts at pauses, runs the model, collapses repeats, applies your terms.

## Tests

```sh
tests/run.sh     # under a minute; no permissions, OBS or microphone needed
```

They cover file names, folders, the installer, the picture check (badge found, wallpaper caught, empty video reported) the mix (a late mic lines up, a quiet mic is raised), and the transcript steps around the model (cuts, repeats, terms). They do not run the speech model or cover live capture, which needs macOS permissions. Check that by hand after a change: play something, then run `calltape audio test`.

## Limits

- The picture check runs near the start of a recording. It does not watch the rest of the call.
- It records **everything** your Mac plays, including notifications and music.
- With speakers, the mic also hears the other side, so you may hear an echo. Use earphones.
- `calltape video` closes OBS before and after each recording. It refuses if OBS is already recording, but it does not check for a live stream.
- Voice boost can raise room noise.
- I use the video recorder on real calls, but this repackaged version has not yet had a full video recording test.
- Changing earphones in the middle of a call is handled in code but not yet tested on a real call.

## How it was built

I am an operator, not a career developer. Claude Code wrote the Swift. I set the problem and the constraints, used it on real calls, and found the failures.

This project was called `callrec` until it learned to transcribe.

MIT licence. calltape controls OBS but does not include it. The speech model is a separate download with its own licence.
