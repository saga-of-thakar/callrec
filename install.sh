#!/bin/bash
# Build calltape and install it for this user. No admin rights.
#   ./install.sh                 into ~/.local
#   PREFIX=/some/dir ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
PREFIX="${PREFIX:-$HOME/.local}"
command -v swiftc >/dev/null || { echo "swiftc not found. Run: xcode-select --install"; exit 1; }
command -v ffmpeg >/dev/null || echo "Note: ffmpeg not found. calltape needs it to mix the tracks (brew install ffmpeg)."
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
swiftc -O Sources/calltape/*.swift -o "$B/calltape-bin" & a=$!
swiftc -O Sources/helpers/picturecheck.swift -o "$B/picturecheck" & b=$!
swiftc -O Sources/helpers/quitobs.swift -o "$B/quitobs" & c=$!
wait $a; wait $b; wait $c
mkdir -p "$PREFIX/bin" "$PREFIX/libexec/calltape"
install -m 755 "$B/calltape-bin" "$B/picturecheck" "$B/quitobs" scripts/check.sh scripts/closeobs.sh scripts/transcribe.sh "$PREFIX/libexec/calltape/"
install -m 644 scripts/transcribe.py scripts/transcribe.py.lock "$PREFIX/libexec/calltape/"
install -m 755 scripts/calltape.sh "$PREFIX/bin/calltape"
echo "Installed: $PREFIX/bin/calltape"
case ":$PATH:" in *":$PREFIX/bin:"*) ;; *) echo "Add $PREFIX/bin to your PATH to run it as: calltape" ;; esac
