#!/bin/bash
# Builds riftdrive.app into ./build. Nothing is downloaded, started or installed.
# release.sh of the owner uses this same script, then signs the result.
#   --no-sign   leaves out the local signature. For checking that it compiles; Apple silicon does not start such an app
set -euo pipefail; umask 077; cd "$(dirname "$0")"; sign=yes
for a in "$@"; do case $a in --no-sign) sign=no;; *) sed -n 2,4p "$0"; exit 2;; esac; done
[ "$(uname -m)" = arm64 ] || { echo "needs a Mac with Apple silicon"; exit 1; }
out=$PWD/build; [ ! -e "$out" ] || { echo "build exists. Move or delete it first."; exit 1; }
app=$out/riftdrive.app; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"; cd Sources
plutil -lint -s Info.plist; cp Info.plist "$app/Contents/"; cp AppIcon.icns "$app/Contents/Resources/"
# An ID of its own, so your build never touches the data or permissions of the released app
plutil -replace CFBundleIdentifier -string local.riftdrive.source "$app/Contents/Info.plist"; plutil -replace CFBundleGetInfoString -string "Built from source" "$app/Contents/Info.plist"
for f in Client Queue MenuGuide; do xcrun clang++ -std=c++17 -Wall -Wextra -Werror -fobjc-arc -fblocks -fno-modules -mmacosx-version-min=26.0 -arch arm64 -c $f.mm -o "$out/$f.o"; done
xcrun swiftc -j 1 -swift-version 5 -warnings-as-errors -parse-as-library -import-objc-header Bridge.h -target arm64-apple-macosx26.0 -module-cache-path "$out/modules" $(cat ../sources.txt) "$out"/*.o -lc++ -framework Cocoa -framework AVFoundation -framework AVFAudio -framework Speech -framework ScreenCaptureKit -framework VideoToolbox -framework CoreMedia -framework Vision -framework Carbon -framework ApplicationServices -framework Security -framework Network -Xlinker -no_adhoc_codesign -o "$app/Contents/MacOS/Clearframe"
rm -rf "$out"/*.o "$out/modules"
if [ $sign = yes ]; then codesign --force --sign - --options runtime --entitlements ../riftdrive.entitlements "$app"; codesign --verify --strict "$app"; fi
echo "built $app"
