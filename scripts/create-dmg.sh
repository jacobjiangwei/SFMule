#!/bin/bash
set -euo pipefail
umask 022

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="${1:?Usage: create-dmg.sh STAGE_DIRECTORY OUTPUT_DMG}"
output_dmg="${2:?Usage: create-dmg.sh STAGE_DIRECTORY OUTPUT_DMG}"
app="$stage/SFMule.app"
if [[ ! -d "$app" ]]; then
  echo "Expected SFMule.app inside stage directory: $stage" >&2
  exit 1
fi

mkdir -p "$(dirname "$output_dmg")"
rm -f "$output_dmg"

temp="$(mktemp -d "${TMPDIR:-/tmp/}sfmule-dmg.XXXXXX")"
mountpoint="$temp/mount"
rw_dmg="$temp/SFMule-rw.dmg"
mounted=false
detach_volume() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if hdiutil detach "$mountpoint" -quiet 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  hdiutil detach "$mountpoint" -force -quiet
}
cleanup() {
  local result=$?
  if "$mounted"; then
    detach_volume || result=1
  fi
  rm -rf "$temp" || result=1
  exit "$result"
}
trap cleanup EXIT

mkdir -p "$mountpoint" "$temp/bg"

# Use pre-rendered Retina backgrounds when present, or render on demand.
bg1="$root/scripts/dmg/background.png"
bg2="$root/scripts/dmg/background@2x.png"
if [[ ! -f "$bg1" || ! -f "$bg2" ]]; then
  swift "$root/scripts/dmg/render-background.swift" "$temp/bg"
  bg1="$temp/bg/background.png"
  bg2="$temp/bg/background@2x.png"
fi
tiffutil -cathidpicheck "$bg1" "$bg2" -out "$temp/background.tiff" >/dev/null

# Calculate generous HFS+ image capacity (app size + 48 MB headroom).
app_mb="$(du -sm "$app" | awk '{print $1}')"
size_mb=$((app_mb + 48))

hdiutil create -quiet -type UDIF -fs HFS+ -fsargs "-c c=64,a=16,e=16" \
  -volname SFMule -size "${size_mb}m" "$rw_dmg"

hdiutil attach "$rw_dmg" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$mountpoint" -quiet
mounted=true

ditto "$app" "$mountpoint/SFMule.app"
ln -s /Applications "$mountpoint/Applications"

mkdir -p "$mountpoint/.background"
cp "$temp/background.tiff" "$mountpoint/.background/background.tiff"
xcrun SetFile -a V "$mountpoint/.background"

if [[ -f "$mountpoint/SFMule.app/Contents/Resources/AppIcon.icns" ]]; then
  cp "$mountpoint/SFMule.app/Contents/Resources/AppIcon.icns" "$mountpoint/.VolumeIcon.icns"
  xcrun SetFile -a C "$mountpoint"
  xcrun SetFile -a V "$mountpoint/.VolumeIcon.icns"
fi

touch "$mountpoint/.metadata_never_index"
xcrun SetFile -a V "$mountpoint/.metadata_never_index"
rm -rf "$mountpoint/.fseventsd" "$mountpoint/.Trashes"

/usr/bin/python3 "$root/scripts/dmg/write-dsstore.py" \
  --mount "$mountpoint" \
  --volume-name SFMule \
  --background ".background/background.tiff"

sync
detach_volume
mounted=false

hdiutil convert -quiet "$rw_dmg" -format UDZO -imagekey zlib-level=9 -o "$output_dmg"
