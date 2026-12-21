#!/bin/bash
set -euo pipefail
umask 077

: "${RUNNER_TEMP:?}" "${GITHUB_OUTPUT:?}" "${DEVELOPER_ID_P12_BASE64:?}" "${DEVELOPER_ID_P12_PASSWORD:?}"
: "${ASC_KEY_BASE64:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}"
stage="${1:?Usage: sign-release.sh STAGE_DIRECTORY OUTPUT_DIRECTORY}"
output="${2:?Usage: sign-release.sh STAGE_DIRECTORY OUTPUT_DIRECTORY}"
app="$stage/SFMule.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Release version must use X.Y.Z: $version" >&2
  exit 1
fi

original_keychains="$(security list-keychains -d user)"
keychains=()
while IFS= read -r path; do
  keychains+=("$path")
done < <(printf '%s\n' "$original_keychains" | sed -nE 's/^[[:space:]]*"(.+)"$/\1/p')
temp="$(mktemp -d "$RUNNER_TEMP/sfmule-signing.XXXXXX")"
keychain="$temp/release.keychain-db"
cleanup() {
  local result=$?
  if [[ -f "$keychain" ]]; then
    security delete-keychain "$keychain" || result=1
    security list-keychains -d user -s ${keychains[@]+"${keychains[@]}"} || result=1
  fi
  rm -f "$temp/identity.p12" "$temp/AuthKey.p8" "$temp/notary.json" || result=1
  rmdir "$temp" || result=1
  exit "$result"
}
trap cleanup EXIT

keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -l -u -t 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security list-keychains -d user -s "$keychain" ${keychains[@]+"${keychains[@]}"}
printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$temp/identity.p12"
security import "$temp/identity.p12" -k "$keychain" -f pkcs12 \
  -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain"
rm "$temp/identity.p12"
identity="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application: / { print $2 }')"
if [[ ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo "Expected exactly one valid Developer ID Application identity." >&2
  exit 1
fi

codesign --force --keychain "$keychain" --sign "$identity" --timestamp --options runtime "$app"
codesign --verify --deep --strict --verbose=2 "$app"
mkdir -p "$output"
dmg="$output/SFMule.dmg"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname SFMule -srcfolder "$stage" -format UDZO "$dmg"
codesign --keychain "$keychain" --sign "$identity" --timestamp "$dmg"

printf '%s' "$ASC_KEY_BASE64" | base64 -D > "$temp/AuthKey.p8"
if ! xcrun notarytool submit "$dmg" --key "$temp/AuthKey.p8" \
  --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" \
  --wait --timeout 30m --output-format json > "$temp/notary.json"; then
  echo "Apple notarization did not complete successfully." >&2
  cat "$temp/notary.json" >&2
  exit 1
fi
status="$(/usr/bin/plutil -extract status raw -o - "$temp/notary.json")"
if [[ "$status" != Accepted ]]; then
  echo "Apple notarization was not accepted." >&2
  cat "$temp/notary.json" >&2
  exit 1
fi
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
(cd "$output" && shasum -a 256 SFMule.dmg > SFMule.dmg.sha256)
printf 'tag=v%s\n' "$version" >> "$GITHUB_OUTPUT"
