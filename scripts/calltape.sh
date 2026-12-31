#!/bin/bash
# Entry point. "calltape video" always starts a fresh OBS, because an OBS left open
# for a day or more recorded only the desktop wallpaper. check.sh then tests that
# windows are in the picture, and closes OBS afterwards.
D="$(cd "$(dirname "$0")/../libexec/calltape" && pwd)" || exit 1
if [ "$1" = "video" ]; then
  pid=$(pgrep -x OBS | head -1)
  [ -n "$pid" ] && echo "Restarting OBS so the screen is captured correctly..."
  "$D/closeobs.sh" "${pid:-0}"
  case $? in
    1) echo "OBS did not close. Quit OBS by hand, then run calltape video again."; exit 1 ;;
    3) echo "OBS is already recording. Stop that recording first."; exit 1 ;;
  esac
  "$D/check.sh" $$ &
fi
if [ "$1" = "transcribe" ]; then shift; exec "$D/transcribe.sh" "$@"; fi
exec "$D/calltape-bin" "$@"
