#!/bin/bash
# calltape transcribe [FILE | last] [OUTPUT DIR]: turn a recording into text on this Mac.
D="$(cd "$(dirname "$0")" && pwd)"; f="${1:-last}"
if [ "$f" = "last" ]; then
  dir="${CALLTAPE_DIR:-$HOME/Movies/calltape}"
  f=$(find "$dir" -type f \( -name '*.m4a' -o -name '*.mp4' \) -not -path '*/raw/*' -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null | head -1)
  [ -n "$f" ] || { echo "No recordings in $dir. Give a file: calltape transcribe FILE"; exit 1; }
fi
[ -f "$f" ] || { echo "No such file: $f"; exit 1; }
[ -n "$CALLTAPE_TEST_DRY" ] && { echo "$f"; exit 0; }
for t in uv ffmpeg; do command -v $t >/dev/null || { echo "$t not found. Run: brew install $t"; exit 1; }; done
echo "Transcribing: $f"
if [ -n "$2" ]; then exec uv run -q --script "$D/transcribe.py" "$f" "$2"; else exec uv run -q --script "$D/transcribe.py" "$f"; fi
