#!/bin/bash
# Runs beside "calltape video": proves that windows are visible in the
# recording, then closes OBS when calltape has finished.
D="$(cd "$(dirname "$0")" && pwd)"; FF=$(command -v ffmpeg || echo /opt/homebrew/bin/ffmpeg)
trap "" HUP INT  # keep going after Ctrl+C or a closed Terminal window, to close OBS
parent=$1; f=""; obs=""
picture() {
for _ in $(seq 1 "${CALLTAPE_TEST_TRIES:-90}"); do
  kill -0 "$parent" 2>/dev/null || return
  p=$(pgrep -x OBS | head -1); [ -n "$p" ] && obs=$p
  [ -n "$p" ] && f=$(lsof -a -p "$p" -Fn 2>/dev/null | sed -n 's/^n//p' | grep -iE '\.(mp4|mov|mkv)$' | head -1)
  [ -n "$f" ] && break; sleep 1
done
if [ -z "$f" ]; then
  kill -0 "$parent" 2>/dev/null || return
  printf '\r\n\aPICTURE NOT CHECKED: calltape could not find the video file. Look at OBS to see if it is recording.\r\n'
  "$D/picturecheck" alert "calltape: could not find the video file, so the picture is NOT checked. Look at OBS to see if it is recording."
  return
fi
sleep 2
[ -n "$CALLTAPE_TEST_NO_BADGE" ] || "$D/picturecheck" marker 4
sleep 5
kill -0 "$parent" 2>/dev/null || return
"$FF" -v quiet -nostdin -i "$f" -t 60 -an -vf "fps=2,scale=480:300" -pix_fmt rgb24 -f rawvideo - 2>/dev/null | "$D/picturecheck" scan
r=${PIPESTATUS[1]}
kill -0 "$parent" 2>/dev/null || return
case $r in
  0) printf '\r\nPicture check: OK, windows are being recorded.\r\n' ;;
  1) printf '\r\n\aPICTURE CHECK FAILED: your windows are not in the video. Press Ctrl+C and run calltape video again.\r\n'
     "$D/picturecheck" alert "calltape: your windows are NOT in the video. Press Ctrl+C in Terminal, then run calltape video again." ;;
  *) printf '\r\nPicture check: could not read the video yet, so the picture is not checked.\r\n' ;;
esac
}
picture
while kill -0 "$parent" 2>/dev/null; do sleep 1; done
[ -n "$obs" ] && "$D/closeobs.sh" "$obs"
