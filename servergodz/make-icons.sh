#!/usr/bin/env bash
# Regenerate every ServerGodz Support icon from the ServerGodz brand kit.
# Usage: servergodz/make-icons.sh [path-to-servergodz-brand]
# Needs ImageMagick 7 (magick) and rsvg-convert.
set -euo pipefail
cd "$(dirname "$0")/.."
BRAND="${1:-$HOME/Claude Projects/servergodz-brand}"
APP="$BRAND/app-icons/icon-any-1024.png"          # square, black background
MARK="$BRAND/svg/servergodz-mark-gold.svg"         # transparent gold mark
WHITE="$BRAND/svg/servergodz-mark-white.svg"       # transparent white mark
LOCKUP="$BRAND/png/servergodz-lockup-horizontal-gold-1024.png"
BG="#0b0b0b"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
rsvg-convert -w 1024 -h 1024 -a "$MARK" -o "$T/mark.png"
rsvg-convert -w 1024 -h 1024 -a "$WHITE" -o "$T/white.png"
sq() { magick "$1" -background none -gravity center -extent "%[fx:max(w,h)]x%[fx:max(w,h)]" "$2"; }
sq "$T/mark.png" "$T/mark-sq.png"; sq "$T/white.png" "$T/white-sq.png"
rz() { magick "$1" -filter Lanczos -resize "$2x$2" -strip "$3"; }

# Desktop (Windows/Linux)
rz "$APP" 32 res/32x32.png; rz "$APP" 64 res/64x64.png
rz "$APP" 128 res/128x128.png; rz "$APP" 256 res/128x128@2x.png
rz "$APP" 512 res/icon.png; rz "$APP" 1024 res/mac-icon.png
magick "$APP" -define icon:auto-resize=256,128,64,48,32,16 res/icon.ico
magick "$T/mark-sq.png" -define icon:auto-resize=32,16 res/tray-icon.ico
cp res/icon.ico flutter/windows/runner/resources/app_icon.ico
cp "$BRAND/app-icons/icon-any.svg" res/scalable.svg

# In-app
rz "$APP" 512 flutter/assets/icon.png
magick "$LOCKUP" -trim +repage -resize 600x120 -strip flutter/assets/logo.png

# Android launcher (legacy square/round + adaptive foreground with safe-zone padding)
declare -A L=([mdpi]=48 [hdpi]=72 [xhdpi]=96 [xxhdpi]=144 [xxxhdpi]=192)
for d in "${!L[@]}"; do
  r=flutter/android/app/src/main/res/mipmap-$d; s=${L[$d]}; fg=$((s*108/48)); st=$((s/2))
  rz "$APP" "$s" "$r/ic_launcher.png"
  magick "$APP" -resize "${s}x${s}" \( -size "${s}x${s}" xc:none -fill white -draw "circle $((s/2)),$((s/2)) $((s/2)),0" \) \
    -compose CopyOpacity -composite -strip "$r/ic_launcher_round.png"
  inner=$((fg*60/100))
  magick "$T/mark-sq.png" -resize "${inner}x${inner}" -background none -gravity center -extent "${fg}x${fg}" -strip "$r/ic_launcher_foreground.png"
  magick "$T/white-sq.png" -resize "${st}x${st}" -strip "$r/ic_stat_logo.png"
done
sed -i "s|<color name=\"ic_launcher_background\">.*</color>|<color name=\"ic_launcher_background\">$BG</color>|" \
  flutter/android/app/src/main/res/values/ic_launcher_background.xml
echo "icons regenerated"
