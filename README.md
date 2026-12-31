# callrec

Record a call on your Mac from the Terminal: **audio** (both sides) or **video** (screen plus both sides). No audio driver, no admin rights, no meeting bot, no cloud.

```sh
callrec audio "design review"    # system sound + mic            -> .m4a
callrec video "design review"    # screen + system sound + mic   -> .mp4
```

Press Ctrl+C to stop. The file is named for you: `design review, 4 Dec 2026, 42 min 15 sec.m4a`.

Why it exists, and what it is worth to a team that runs on calls: **[docs/WHY.md](docs/WHY.md)**

> **Tell people you are recording, and get their consent.** Many places require it by law, and your company may have its own rules. callrec does not announce itself to the other side.

## What it does

| | `callrec audio` | `callrec video` |
|---|---|---|
| Records | Everything you hear, and your mic | The same, and your screen |
| How | Core Audio process tap, built into macOS | Drives OBS over its local websocket |
| Output | One mixed `.m4a`, plus separate tracks in `raw/` | One `.mp4`, up to 1920 wide |
| macOS asks for | System Audio Recording, Microphone | Screen Recording and Microphone (for OBS) |

- **Same result with earphones, AirPods or speakers.** Sound is taken digitally from macOS, not picked up from the room.
- **Survives device changes.** The code handles plugging in earphones mid-call: it restarts the mic and converts the new sound format.
- **Lifts a quiet mic.** Your voice and the other side are recorded apart, then your side is cleaned and raised before mixing. `--no-level` turns this off.
- **Saves when things go wrong.** Closing the Terminal window saves the recording. After a crash, the next `callrec audio` recovers the unfinished file.
- **Never overwrites a recording.**

## Install

You need macOS 14.2 or later for the audio tap, the Xcode command line tools, and ffmpeg. Video also needs [OBS](https://obsproject.com) in `/Applications` or `~/Applications`. I have only run it on macOS 27.

```sh
xcode-select --install          # if you do not have swiftc
brew install ffmpeg
git clone https://github.com/saga-of-thakar/callrec && cd callrec
./install.sh                    # builds, then installs into ~/.local
```

macOS asks for permission the first time. Recordings go to `~/Movies/callrec`. Set `CALLREC_DIR`, or use `-o DIR`, to change that. Run `callrec` alone to see every option.

## The bug that shaped it: perfect sound, no picture

Three video recordings came out with clear sound and nothing on screen but my desktop wallpaper. Nothing had reported an error.

The permission was fine. So was the setting that hides OBS from its own capture. The common factor was that OBS had been open for a day or more each time. Recordings from a fresh OBS were good.

I do not know why OBS does this. So I made two changes:

1. **Avoid it.** `callrec video` always starts a fresh OBS.
2. **Prove it, every time.** A small magenta and green badge shows on screen for 4 seconds at the start. callrec then reads the video file that is being written and looks for the badge. If it is missing, you get a red warning while there is still time to restart.

The second change matters more. A recorder that fails silently is worse than none, because you stop taking notes.

## How it works

```
callrec audio   Core Audio tap ──┐
                microphone ──────┴─> two temporary files ─> ffmpeg: align, clean, mix ─> .m4a

callrec video   callrec.sh ─> fresh OBS ─> records screen, system track, mic track
                check.sh   ─> badge on screen ─> is it in the file? ─> OK, or red warning
                                                       ffmpeg: mix the two tracks ─> .mp4
```

- `Sources/callrec/Core.swift`: names, folders and the mixing recipe. No permissions needed, so it is testable.
- `Sources/callrec/main.swift`: the audio recorder and the OBS controller.
- `scripts/`: the fresh start of OBS and the picture check.

## Tests

```sh
tests/run.sh     # about 15 seconds; no permissions, OBS or microphone needed
```

They cover file names, folders, the installer, the picture check (badge found, wallpaper caught, empty video reported) and the mix (a late mic lines up, a quiet mic is raised). They do not cover live capture, which needs macOS permissions. Check that by hand after a change: play something, then run `callrec audio test`.

## Limits

- The picture check runs near the start of a recording. It does not watch the rest of the call.
- It records **everything** your Mac plays, including notifications and music.
- With speakers, the mic also hears the other side, so you may hear an echo. Use earphones.
- `callrec video` closes OBS before and after each recording. It refuses if OBS is already recording, but it does not check for a live stream.
- Voice boost can raise room noise.
- I use the video recorder on real calls, but this repackaged version has not yet had a full video recording test.
- Changing earphones in the middle of a call is handled in code but not yet tested on a real call.

## How it was built

I am an operator, not a career developer. Claude Code wrote the Swift. I set the problem and the constraints, used it on real calls, and found the failures.

MIT licence. callrec controls OBS but does not include it.
