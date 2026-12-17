#!/bin/bash
# Build CLMic.dylib: hooks the voice-call mic input inside mediaserverd. Same SDK and toolchain as ../build.sh.
set -euo pipefail
cd "$(dirname "$0")"
SDK="${SDK:-$HOME/sdks/iPhoneOS15.6.sdk}"
OUT="${OUT:-../../build-clmic}"
mkdir -p "$OUT"
clang -target arm64-apple-ios15.0 -isysroot "$SDK" -fuse-ld=lld -Wall -Wextra -Wno-unused-parameter \
  -dynamiclib CLMic.c -o "$OUT/CLMic.dylib" \
  -install_name /var/jb/usr/lib/TweakInject/CLMic.dylib
cp CLMic.plist "$OUT/CLMic.plist"
echo "Built into $OUT. Sign on the phone with: ldid -S <file>"
