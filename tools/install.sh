#!/bin/sh
# Installs (or updates) Swordsor from the latest GitHub release, from anywhere with internet:
#   curl -fsSL https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.sh | sh
# curl downloads don't carry macOS's quarantine flag, so there's no "unidentified developer" block.
set -e
REPO="${SWORDSOR_REPO:-charlesjsantosgit/Swordsor}"
ZIP_URL="${SWORDSOR_ZIP_URL:-https://github.com/$REPO/releases/latest/download/Swordsor.zip}"
say_() { printf '%s\n' "$1"; }
[ "$(uname)" = Darwin ] || { say_ "Swordsor is Mac-only. Sorry, brave warrior."; exit 1; }
OSV=$(sw_vers -productVersion | cut -d. -f1)
if [ "$(uname -m)" = x86_64 ] && [ "$OSV" -lt 13 ] && ! sysctl -n sysctl.proc_translated >/dev/null 2>&1; then
  say_ "Swordsor needs macOS 13 (Ventura) or newer on Intel Macs. This one runs macOS $(sw_vers -productVersion)."; exit 1; fi
if [ "$OSV" -lt 11 ]; then say_ "Swordsor needs macOS 11 or newer."; exit 1; fi
say_ ""; say_ "  ⚔️  Installing Swordsor"; say_ ""
DEST="${SWORDSOR_DEST:-/Applications}"
if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/swordsor.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
say_ "  • Downloading…"
curl -fsSL "$ZIP_URL" -o "$TMP/Swordsor.zip" || { say_ "  ✗ Download failed. Are you online?"; exit 1; }
[ -n "$SWORDSOR_TEST" ] || { pkill -x Swordsor 2>/dev/null && sleep 1 || true; }
rm -rf "$DEST/Swordsor.app"
ditto -x -k "$TMP/Swordsor.zip" "$DEST"
xattr -dr com.apple.quarantine "$DEST/Swordsor.app" 2>/dev/null || true
say_ "  • Installed to $DEST/Swordsor.app"
[ -n "$SWORDSOR_TEST" ] || open "$DEST/Swordsor.app"
say_ ""
say_ "  ✅ Done! Look for ⚔️ in your menu bar. Now tap the link your friend sent."
say_ "     When macOS asks about your local network or incoming connections, click Allow."
say_ ""
