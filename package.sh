#!/bin/zsh
# Builds Swordsor and packages it for friends:
#   Swordsor.dmg  - drag-to-Applications disk image (AirDrop / USB / Messages)
#   Swordsor.zip  - plain zip of the app
# Easiest install of all needs neither file: ⚔️ menu → "Invite a Friend" (one Terminal line on their Mac).
set -e
cd "$(dirname "$0")"
./build.sh
OUT=build.nosync
STAGE=$(mktemp -d)/Swordsor   # outside iCloud, which tags folders with Finder metadata
rm -f Swordsor.dmg Swordsor.zip
mkdir -p $STAGE
ditto --norsrc --noextattr --noacl $OUT/Swordsor.app $STAGE/Swordsor.app
ln -s /Applications $STAGE/Applications
cat > "$STAGE/READ ME FIRST.txt" <<'TXT'
⚔️  SWORDSOR — cursor sword fighting across two Macs

1. Drag Swordsor onto the Applications folder.
2. Open Swordsor from Applications. Look for ⚔️ in the menu bar.

If macOS says Swordsor "can't be opened" or is from an unidentified developer
(it isn't from the App Store), do this once:
   • macOS 15 or newer: System Settings → Privacy & Security → scroll down →
     "Swordsor was blocked…" → Open Anyway → enter your password.
   • macOS 14 or older: right-click Swordsor in Applications → Open → Open.

Even easier: skip this disk image. On your friend's Mac, click ⚔️ →
"Invite a Friend", then type the one line it shows into Terminal on YOUR Mac.
No warnings at all that way.

When macOS asks to find devices on your local network, click Allow.
TXT
hdiutil create -quiet -volname "Swordsor" -srcfolder $STAGE -ov -format UDZO -fs HFS+ Swordsor.dmg
ditto -c -k --norsrc --noextattr --noacl --keepParent $OUT/Swordsor.app Swordsor.zip
rm -rf $STAGE
ls -lh Swordsor.dmg Swordsor.zip
