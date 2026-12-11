#!/bin/bash
# Cross-compile clsms, clcall and the CLSMS tweak for arm64 iOS 15 on Debian/Ubuntu.
# Needs: clang, lld (ld64.lld), git. SDK comes from the public theos/sdks repository.
set -euo pipefail
cd "$(dirname "$0")/src"
SDK="${SDK:-$HOME/sdks/iPhoneOS15.6.sdk}"
if [ ! -d "$SDK" ]; then
  git clone --depth 1 --filter=blob:none --sparse https://github.com/theos/sdks.git "$(dirname "$SDK")"
  git -C "$(dirname "$SDK")" sparse-checkout set "$(basename "$SDK")"
fi
COMMON="-target arm64-apple-ios15.0 -isysroot $SDK -fobjc-arc -fuse-ld=lld -Wno-unused-command-line-argument"
OUT="${OUT:-../build}"
mkdir -p "$OUT"
clang $COMMON main.m   -o "$OUT/clsms"  -framework Foundation -framework CoreFoundation
clang $COMMON clcall.m -o "$OUT/clcall" -framework Foundation -framework CoreFoundation
clang $COMMON -dynamiclib tweak.m -o "$OUT/CLSMS.dylib" \
  -framework Foundation -framework CoreFoundation \
  -F "$SDK/System/Library/PrivateFrameworks" -framework CoreTelephony \
  -install_name /var/jb/usr/lib/TweakInject/CLSMS.dylib
cp CLSMS.plist "$OUT/CLSMS.plist"
echo "Built into $OUT. Sign on the phone with: ldid -S <file>"
