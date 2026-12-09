#!/bin/zsh
# Publishes an update. Every installed Swordsor (1.1+) offers it within a day, or immediately
# when it meets a friend running the newer version.
#   ./release.sh 1.2.0 "Added a rubber chicken"
set -e
cd "$(dirname "$0")"
NEW="${1:?usage: ./release.sh <version> [notes]}"
NOTES="${2:-Sharper swords.}"
[[ "$NEW" =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "version must look like 1.2.3"; exit 1; }
git rev-parse "v$NEW" >/dev/null 2>&1 && { echo "tag v$NEW already exists"; exit 1; }
echo "$NEW" > VERSION
./package.sh
build.nosync/Swordsor.app/Contents/MacOS/Swordsor --selftest | tail -1 | grep -q "ALL GOOD" || { echo "selftest failed; not releasing"; exit 1; }
git add -A
git commit -m "Release $NEW" || true
git tag -a "v$NEW" -m "Swordsor $NEW"
git push origin HEAD
git push origin "v$NEW"
gh release create "v$NEW" Swordsor.zip Swordsor.dmg tools/install.sh --title "Swordsor $NEW" --notes "$NOTES"
echo "==> released Swordsor $NEW"
