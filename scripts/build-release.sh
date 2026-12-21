#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:?Usage: build-release.sh OUTPUT_DIRECTORY}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"

xcodebuild -project "$root/apps/macos/SFMule/SFMule.xcodeproj" -scheme SFMule \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$output/DerivedData" -clonedSourcePackagesDirPath "$output/packages" \
  -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build -quiet

stage="$output/stage"
mkdir -p "$stage/Licenses"
ditto "$output/DerivedData/Build/Products/Release/SFMule.app" "$stage/SFMule.app"
cp "$root/LICENSE" "$stage/Licenses/SFMule.txt"
cp "$output/packages/checkouts/MermaidKit/LICENSE" "$stage/Licenses/MermaidKit.txt"
cp "$output/packages/checkouts/Yams/LICENSE" "$stage/Licenses/Yams.txt"
