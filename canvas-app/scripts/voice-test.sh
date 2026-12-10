#!/bin/sh
# Checks the voice path end to end on this Mac: spoken audio → Transcriber → Done → transcript.
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fmt="--file-format=WAVE --data-format=LEF32@48000"
say -o "$tmp/ramble.wav" $fmt "This week I need to finish the lab report for bio two oh one by Friday, and I have a chemistry exam next Tuesday. I also need to buy groceries this weekend."
say -o "$tmp/silent.wav" $fmt "[[slnc 4000]]"
say -o "$tmp/late.wav" $fmt "[[slnc 2000]] It's for chemistry one oh two."
swiftc -parse-as-library -swift-version 5 -D DEBUG -O scripts/voice-test.swift ios/CanvasApp/Privacy/Transcriber.swift -o "$tmp/voice-test"
"$tmp/voice-test" "$tmp"
