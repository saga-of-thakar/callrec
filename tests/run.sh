#!/bin/bash
# Tests that need no permissions, no OBS and no microphone. Takes a few seconds.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS  $1"; else echo "FAIL  $1: got $2, want $3"; fails=$((fails+1)); fi; }
FF="ffmpeg -nostdin -v error -y"
swiftc Sources/calltape/Core.swift tests/core/main.swift -o "$T/core" & a=$!
swiftc Sources/helpers/picturecheck.swift -o "$T/pc" & b=$!
PREFIX="$T/p" ./install.sh >"$T/install.log" 2>&1 & c=$!
wait $a || { echo "FAIL  core does not build"; exit 1; }
wait $b || { echo "FAIL  picturecheck does not build"; exit 1; }
wait $c; ok "installs without admin rights" $? 0

"$T/core" || fails=$((fails+1))

# Picture check: finds the badge, reports a wallpaper-only picture, and says when it has no frames.
scan() { $FF -f lavfi -i "color=c=0x336699:s=480x300:r=2:d=2$1" -pix_fmt rgb24 -f rawvideo - | "$T/pc" scan; echo $?; }
ok "badge visible in the video" "$(scan ",drawbox=8:270:19:18:0xFF00FF:fill,drawbox=27:270:19:18:0x00FF00:fill")" 0
ok "wallpaper only is caught" "$(scan "")" 1
ok "one colour alone is not the badge" "$(scan ",drawbox=8:270:38:18:0xFF00FF:fill")" 1
"$T/pc" scan </dev/null; ok "no frames is reported, not passed" $? 2

# No video file: the user is told, not left to think all is well. Stubs stand in for the pop-up and for closing OBS.
mkdir "$T/stub"; cp scripts/check.sh "$T/stub/"
printf '#!/bin/bash\necho "$1" >> "%s/alerts"\n' "$T" > "$T/stub/picturecheck"; printf '#!/bin/bash\n' > "$T/stub/closeobs.sh"; chmod +x "$T/stub/"*
printf '#!/bin/bash\nexit 1\n' > "$T/stub/pgrep"; chmod +x "$T/stub/pgrep"
sleep 4 & PATH="$T/stub:$PATH" CALLTAPE_TEST_TRIES=1 "$T/stub/check.sh" $! > "$T/out"
ok "a missing video file gives a warning" "$(grep -c 'PICTURE NOT CHECKED' "$T/out")$(grep -c alert "$T/alerts")" 11

# Mix: 4 s of system tone, and a very quiet 3 s mic that started 2 s later.
$FF -f lavfi -i "sine=f=440:d=4:r=48000" -af volume=-10dB "$T/sys.wav"
$FF -f lavfi -i "sine=f=300:d=3:r=48000,volume='if(lt(mod(t,0.6),0.4),0.05,0.0005)':eval=frame" "$T/mic.wav"
mix() { $FF -i "$T/sys.wav" -i "$T/mic.wav" -filter_complex "$("$T/core" filter 2000 "$1")" -map "[a]" "$T/$1.wav"; }
vol() { ffmpeg -nostdin -hide_banner -ss 4.2 -i "$T/$1.wav" -af volumedetect -f null - 2>&1 | sed -n 's/.*max_volume: \(-*[0-9]*\).*/\1/p'; }
mix level; mix raw
len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$T/level.wav" | cut -c1)
ok "late mic is lined up and nothing is cut" "$len" 5
q=$(vol raw); l=$(vol level); echo "      quiet mic: $q dB, after voice boost: $l dB"
ok "voice boost lifts a quiet mic by 6 dB or more" "$([ -n "$q" ] && [ -n "$l" ] && [ $((l-q)) -ge 6 ] && echo yes || echo no)" yes

# Transcribing: the parts around the model. The model itself is not run here.
mkdir -p "$T/rec/Audio/raw"; touch -t 202601010101 "$T/rec/Audio/old, 1 min.m4a"; touch "$T/rec/Audio/new call, 2 min.m4a"; sleep 1; touch "$T/rec/Audio/raw/part.m4a"
ok "transcribe picks the latest recording, not a raw track" "$(CALLTAPE_DIR="$T/rec" CALLTAPE_TEST_DRY=1 "$T/p/bin/calltape" transcribe | sed 's/.*Audio.//')" "new call, 2 min.m4a"
"$T/p/bin/calltape" transcribe /no/such/file >/dev/null; ok "transcribe refuses a missing file" $? 1
python3 tests/test_transcribe.py 2>"$T/py.log"; ok "transcript text and cutting tests" $? 0

"$T/p/bin/calltape" list >/dev/null; ok "installed command runs" $? 0
"$T/p/bin/calltape" nonsense >/dev/null; ok "bad command is refused" $? 1
for s in scripts/*.sh install.sh; do bash -n "$s" || fails=$((fails+1)); done
[ $fails = 0 ] && echo "all passed" || { echo "$fails FAILED"; exit 1; }
