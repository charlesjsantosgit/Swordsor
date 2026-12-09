#!/bin/zsh
# Builds Swordsor.app into build.nosync/ (kept out of iCloud so it never gets evicted).
# FAST=1 ./build.sh  -> Apple-silicon-only build (quicker while iterating)
set -e
cd "$(dirname "$0")"
OUT=build.nosync
APP=$OUT/Swordsor.app
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
swiftc -O -swift-version 5 -target arm64-apple-macos11.0 -o $OUT/Swordsor-arm64 Sources/*.swift
if [ -n "$FAST" ]; then
  cp $OUT/Swordsor-arm64 $APP/Contents/MacOS/Swordsor
else
  swiftc -O -swift-version 5 -target x86_64-apple-macos13.0 -o $OUT/Swordsor-x86_64 Sources/*.swift
  lipo -create $OUT/Swordsor-arm64 $OUT/Swordsor-x86_64 -output $APP/Contents/MacOS/Swordsor
fi
cp Info.plist $APP/Contents/Info.plist
VERSION=$(cat VERSION)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" $APP/Contents/Info.plist
rm -rf $APP/Contents/Resources/Sounds && ditto --norsrc --noextattr Sounds $APP/Contents/Resources/Sounds
[ -f $OUT/AppIcon.icns ] && cp $OUT/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
# Sign in a temp folder: iCloud keeps tagging folders under ~/Documents with Finder info, which codesign rejects.
SIGN=$(mktemp -d)/Swordsor.app
ditto --norsrc --noextattr --noacl $APP $SIGN
codesign --force --deep --sign - $SIGN
codesign --verify --deep --strict $SIGN
rm -rf $APP && ditto --norsrc --noextattr --noacl $SIGN $APP && rm -rf "$(dirname $SIGN)"
echo "built $APP"
