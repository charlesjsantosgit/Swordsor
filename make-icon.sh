#!/bin/zsh
# Renders the app icon with the game's own drawing code -> build.nosync/AppIcon.icns
set -e
cd "$(dirname "$0")"
OUT=build.nosync; SET=$OUT/AppIcon.iconset
rm -rf $SET; mkdir -p $SET
$OUT/Swordsor-arm64 --icon $OUT/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s $OUT/icon-1024.png --out $SET/icon_${s}x${s}.png >/dev/null
  d=$((s*2)); sips -z $d $d $OUT/icon-1024.png --out $SET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $SET -o $OUT/AppIcon.icns
echo "icon ok"
