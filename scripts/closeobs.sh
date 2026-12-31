#!/bin/bash
# closeobs.sh PID : close that OBS and clear its "still running" marker, so that
# OBS does not show "did not shut down properly" next time.
# Exit 0 closed, 1 could not close, 3 it is recording (left alone).
D="$(cd "$(dirname "$0")" && pwd)"; O="$HOME/Library/Application Support/obs-studio"; pid=$1
is_obs() { [ "$(ps -o comm= -p "$pid" 2>/dev/null | sed 's|.*/||')" = "OBS" ]; }
if is_obs; then
  lsof -a -p "$pid" -d '^txt' -Fn 2>/dev/null | grep -qiE '\.(mp4|mov|mkv|flv|ts)$' && exit 3
  if ! "$D/quitobs"; then
    # stuck on its start-up dialog: nothing is loaded yet, so a forced close is safe
    lsof -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null | grep -q LISTEN && exit 1
    is_obs && kill -KILL "$pid"; sleep 1; is_obs && exit 1
  fi
fi
pgrep -x OBS >/dev/null || find "$O/.sentinel" -name 'run_*' -type f -empty -delete 2>/dev/null
exit 0
