#!/bin/bash
# Builds a Keynod release on the maintainer's Mac: a clean clone of a v* tag that is on main,
# signed with Developer ID, notarized and stapled, in a signed and notarized DMG.
#
# The signing certificate and the notarization key are never stored in GitHub or CI. They come
# from a secret manager that asks for Touch ID each time, and exist on disk only while this
# script runs. See docs/RELEASING.md for the exact command.
#
# Usage: scripts/release.sh <tag> [--upload]
#   --upload  attach the DMG and its SHA-256 to a draft GitHub release for the tag (never publishes)
#
# Needs in the environment (names only; values come from the secret manager):
#   DEVELOPER_ID_P12            path to the Developer ID Application .p12
#   DEVELOPER_ID_P12_PASSWORD   its password
#   DEVELOPER_ID_PROFILE        path to the Developer ID provisioning profile for <prefix>.app
#   ASC_KEY_PATH                path to the App Store Connect API key (.p8) used by notarytool
#   ASC_API_KEY_ID, ASC_API_ISSUER_ID, KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX
set -euo pipefail

die() { echo "release: $*" >&2; exit 1; }
step() { echo "==> $*"; }

tag="${1:-}"
upload=false
[ "${2:-}" = "--upload" ] && upload=true
[ -n "$tag" ] || die "usage: scripts/release.sh <tag> [--upload]"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "release tags look like v1.2.3 (or v1.2.3-beta.1)"
version="${tag#v}"

missing=()
for name in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD DEVELOPER_ID_PROFILE ASC_KEY_PATH \
            ASC_API_KEY_ID ASC_API_ISSUER_ID KEYNOD_TEAM_ID KEYNOD_BUNDLE_PREFIX; do
  [ -n "${!name:-}" ] || missing+=("$name")
done
[ "${#missing[@]}" -eq 0 ] || die "missing ${missing[*]} (see docs/RELEASING.md)"
[[ "$KEYNOD_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "KEYNOD_TEAM_ID must be a 10-character Team ID"
[[ "$KEYNOD_BUNDLE_PREFIX" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "KEYNOD_BUNDLE_PREFIX must be a reverse-DNS prefix"
for tool in git xcodebuild xcodegen gh jq; do command -v "$tool" > /dev/null || die "$tool is not installed"; done

root="$(cd "$(dirname "$0")/.." && pwd)"
origin="$(git -C "$root" remote get-url origin)"
out="$root/build/release"

# --- The source: exactly the public tag, and only if it is on main -----------------------------
step "Checking $tag on $origin"
git -C "$root" fetch --quiet origin main
remote_tag="$(git ls-remote --tags "$origin" "refs/tags/$tag^{}" | cut -f1)"
[ -n "$remote_tag" ] || remote_tag="$(git ls-remote --tags "$origin" "refs/tags/$tag" | cut -f1)"
[ -n "$remote_tag" ] || die "$tag isn't on $origin; push the tag first"
git -C "$root" cat-file -e "$remote_tag^{commit}" 2> /dev/null || git -C "$root" fetch --quiet origin "refs/tags/$tag:refs/tags/$tag"
git -C "$root" merge-base --is-ancestor "$remote_tag" origin/main || die "$tag ($remote_tag) isn't on main"

work="$(mktemp -d "${TMPDIR:-/tmp}/keynod-release.XXXXXX")"
chmod 700 "$work"
keychain="$work/signing.keychain-db"
added_profiles=()
old_keychains=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"; line="${line#\"}"; line="${line%\"}"
  [ -n "$line" ] && old_keychains+=("$line")
done < <(security list-keychains -d user)

cleanup() {
  status=$?
  security list-keychains -d user -s "${old_keychains[@]}" 2> /dev/null || true
  [ -f "$keychain" ] && security delete-keychain "$keychain" 2> /dev/null || true
  for profile in "${added_profiles[@]+"${added_profiles[@]}"}"; do rm -f "$profile"; done
  rm -rf "$work"
  [ "$status" -eq 0 ] || echo "release: stopped; the temporary keychain, profile and clone were removed" >&2
}
trap cleanup EXIT

step "Cloning $tag"
git clone --quiet --depth 1 --branch "$tag" "$origin" "$work/src"
src="$work/src"
[ "$(git -C "$src" rev-parse HEAD)" = "$remote_tag" ] || die "the clone of $tag isn't commit $remote_tag"
project_version="$(sed -n 's/^ *CFBundleShortVersionString: *"\([^"]*\)".*/\1/p' "$src/project.yml" | head -1)"
[ "$project_version" = "$version" ] || die "$tag, but project.yml says $project_version; bump project.yml first"

# Everything that generates code runs before the certificate is in a keychain.
step "Generating the Xcode project"
cat > "$src/Local.xcconfig" <<EOF
KEYNOD_TEAM_ID = $KEYNOD_TEAM_ID
KEYNOD_BUNDLE_PREFIX = $KEYNOD_BUNDLE_PREFIX
KEYNOD_ICLOUD_CONTAINER =
KEYNOD_ENTITLEMENTS = Keynod/KeynodMac.entitlements
EOF
make -C "$src" project > /dev/null
xcodebuild -version | head -1

# --- Signing identity and profile, only for this run --------------------------------------------
step "Loading the Developer ID certificate into a temporary keychain"
keychain_password="$(openssl rand -hex 24)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$DEVELOPER_ID_P12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security > /dev/null || die "the .p12 didn't open with its password"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" "${old_keychains[@]}"
identity="$(security find-identity -v -p codesigning "$keychain" \
  | awk -v team="($KEYNOD_TEAM_ID)\"" '/"Developer ID Application: / && index($0, team) { print $2; exit }')"
[ -n "$identity" ] || die "the .p12 holds no valid Developer ID Application identity for $KEYNOD_TEAM_ID"

security cms -D -i "$DEVELOPER_ID_PROFILE" > "$work/profile.plist" 2> /dev/null || die "DEVELOPER_ID_PROFILE isn't a provisioning profile"
read_profile() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/profile.plist" 2> /dev/null || true; }
uuid="$(read_profile UUID)"
expected="$KEYNOD_TEAM_ID.$KEYNOD_BUNDLE_PREFIX.app"
[ "$(read_profile Entitlements:com.apple.application-identifier)" = "$expected" ] || die "the profile isn't for $expected"
[ "$(read_profile ProvisionsAllDevices)" = true ] || die "the profile isn't a Developer ID profile"
for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  mkdir -p "$dir"
  if [ ! -e "$dir/$uuid.provisionprofile" ]; then
    cp "$DEVELOPER_ID_PROFILE" "$dir/$uuid.provisionprofile"
    added_profiles+=("$dir/$uuid.provisionprofile")
  fi
done

# --- Build, check, notarize ---------------------------------------------------------------------
step "Archiving and exporting"
build="$work/build"
xcodebuild -project "$src/Keynod.xcodeproj" -scheme Keynod -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$build/dd" -archivePath "$build/Keynod.xcarchive" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$KEYNOD_TEAM_ID" \
  PROVISIONING_PROFILE_SPECIFIER="$uuid" OTHER_CODE_SIGN_FLAGS="--keychain $keychain --timestamp" \
  -quiet archive
cat > "$build/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>$KEYNOD_TEAM_ID</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>provisioningProfiles</key>
  <dict><key>$KEYNOD_BUNDLE_PREFIX.app</key><string>$uuid</string></dict>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$build/Keynod.xcarchive" -exportPath "$build/export" \
  -exportOptionsPlist "$build/ExportOptions.plist" > /dev/null
app="$build/export/Keynod.app"

step "Checking the signature and entitlements"
codesign --verify --strict --deep "$app"
details="$(codesign -dv --verbose=4 "$app" 2>&1)"
grep -q "^Authority=Developer ID Application: .*($KEYNOD_TEAM_ID)$" <<< "$details" || die "not signed with Developer ID for $KEYNOD_TEAM_ID"
grep -q "^TeamIdentifier=$KEYNOD_TEAM_ID$" <<< "$details" || die "wrong TeamIdentifier"
grep -Eq "^CodeDirectory .*flags=.*runtime" <<< "$details" || die "hardened runtime is off"
grep -q "^Timestamp=" <<< "$details" || die "no secure timestamp"
[ -f "$app/Contents/embedded.provisionprofile" ] || die "no embedded provisioning profile"
codesign -d --entitlements - --xml "$app" > "$work/entitlements.plist" 2> /dev/null
entitlement() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/entitlements.plist" 2> /dev/null; }
[ "$(entitlement com.apple.application-identifier)" = "$expected" ] || die "application-identifier isn't $expected"
[ "$(entitlement keychain-access-groups:0)" = "$expected" ] || die "keychain-access-groups doesn't hold $expected"
if entitlement com.apple.security.get-task-allow > /dev/null; then die "the app is debuggable (get-task-allow)"; fi
if entitlement com.apple.developer.icloud-services > /dev/null; then die "the Mac-only release must not carry iCloud entitlements"; fi
grep "^Authority=Developer ID Application" <<< "$details"

step "Notarizing the app"
ditto -c -k --keepParent "$app" "$build/Keynod.zip"
"$src/scripts/notarize.sh" "$build/Keynod.zip" "$app"
spctl --assess --type execute "$app"

step "Building, signing and notarizing the DMG"
dmg="$build/Keynod-$version.dmg"
mkdir -p "$build/dmg"
ditto "$app" "$build/dmg/Keynod.app"
ln -s /Applications "$build/dmg/Applications"
hdiutil create -quiet -volname "Keynod $version" -srcfolder "$build/dmg" -fs HFS+ -format UDZO -ov "$dmg"
codesign --sign "$identity" --keychain "$keychain" --timestamp "$dmg"
"$src/scripts/notarize.sh" "$dmg" "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"

mkdir -p "$out"
cp "$dmg" "$out/"
(cd "$out" && shasum -a 256 "Keynod-$version.dmg" > "Keynod-$version.dmg.sha256")
step "Built $out/Keynod-$version.dmg"
cat "$out/Keynod-$version.dmg.sha256"
"$src/scripts/cask.sh" "$version" "$(cut -d' ' -f1 "$out/Keynod-$version.dmg.sha256")" "$KEYNOD_BUNDLE_PREFIX.app" > "$out/keynod.rb"
step "Homebrew cask for this DMG: $out/keynod.rb"
cat "$out/keynod.rb"

# --- Draft release (never published here) -------------------------------------------------------
if $upload; then
  step "Attaching to the draft release $tag"
  repo="$(gh repo view "$origin" --json nameWithOwner --jq .nameWithOwner)"
  files=("$out/Keynod-$version.dmg" "$out/Keynod-$version.dmg.sha256")
  if draft="$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft 2> /dev/null)"; then
    [ "$draft" = true ] || die "release $tag is published; its files aren't replaced. Make a new version tag."
    gh release upload "$tag" "${files[@]}" --repo "$repo" --clobber
  else
    sed -e "s/@VERSION@/$version/g" -e "s|@REPO@|$repo|g" "$src/docs/release-notes.md" > "$work/notes.md"
    gh release create "$tag" "${files[@]}" --repo "$repo" --draft --verify-tag \
      --title "Keynod $version" --notes-file "$work/notes.md" --generate-notes
  fi
  echo "Draft ready: read it on GitHub, then publish it there. After that, copy $out/keynod.rb"
  echo "to Casks/keynod.rb in the homebrew-keynod tap (docs/RELEASING.md)."
fi
