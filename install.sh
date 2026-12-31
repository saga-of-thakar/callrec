#!/bin/bash
# Build callrec and install it for this user. No admin rights.
#   ./install.sh                 into ~/.local
#   PREFIX=/some/dir ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
PREFIX="${PREFIX:-$HOME/.local}"
command -v swiftc >/dev/null || { echo "swiftc not found. Run: xcode-select --install"; exit 1; }
command -v ffmpeg >/dev/null || echo "Note: ffmpeg not found. callrec needs it to mix the tracks (brew install ffmpeg)."
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
swiftc -O Sources/callrec/*.swift -o "$B/callrec-bin" & a=$!
swiftc -O Sources/helpers/picturecheck.swift -o "$B/picturecheck" & b=$!
swiftc -O Sources/helpers/quitobs.swift -o "$B/quitobs" & c=$!
wait $a; wait $b; wait $c
mkdir -p "$PREFIX/bin" "$PREFIX/libexec/callrec"
install -m 755 "$B/callrec-bin" "$B/picturecheck" "$B/quitobs" scripts/check.sh scripts/closeobs.sh "$PREFIX/libexec/callrec/"
install -m 755 scripts/callrec.sh "$PREFIX/bin/callrec"
echo "Installed: $PREFIX/bin/callrec"
case ":$PATH:" in *":$PREFIX/bin:"*) ;; *) echo "Add $PREFIX/bin to your PATH to run it as: callrec" ;; esac
