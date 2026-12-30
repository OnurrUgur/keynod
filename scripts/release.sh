#!/bin/bash
# Builds a Keynod release on the maintainer's Mac: a clean clone of a v* tag that is on main,
# signed with Developer ID, notarized and stapled, in a signed and notarized DMG.
#
# The signing certificate and the notarization key are never stored in GitHub or CI. They come
# from a secret manager that asks for Touch ID each time, and exist on disk only while this
# script runs. See docs/RELEASING.md for the exact command.
#
# Usage: scripts/release.sh <tag> [--upload]
#   --upload  attach the files to a draft GitHub release for the tag (never publishes)
#
# When the tag holds verqod.json (public choices, no secret), the app gets Verqod's update helper
# and the release also holds the archive that installed copies download.
#
# Needs in the environment (names only; values come from the secret manager):
#   DEVELOPER_ID_P12            path to the Developer ID Application .p12
#   DEVELOPER_ID_P12_PASSWORD   its password
#   DEVELOPER_ID_PROFILE        path to the Developer ID provisioning profile for <prefix>.app
#   ASC_KEY_PATH                path to the App Store Connect API key (.p8) used by notarytool
#   ASC_API_KEY_ID, ASC_API_ISSUER_ID, KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX
#   DEVELOPER_ID_HELPER_PROFILE path to the profile for the update helper, only with verqod.json
set -euo pipefail

die() { echo "release: $*" >&2; exit 1; }
step() { echo "==> $*"; }
# Build/source/packaging tools do not need the secret-manager's credential
# variables. The user explicitly trusts reviewed source for the signing run;
# scrubbing these variables reduces accidental inheritance, not same-UID attacks.
without_signing_inputs() {
  /usr/bin/env -u DEVELOPER_ID_P12 -u DEVELOPER_ID_P12_PASSWORD \
    -u DEVELOPER_ID_PROFILE -u DEVELOPER_ID_HELPER_PROFILE \
    -u ASC_KEY_PATH -u ASC_API_KEY_ID -u ASC_API_ISSUER_ID "$@"
}
without_developer_id_inputs() {
  /usr/bin/env -u DEVELOPER_ID_P12 -u DEVELOPER_ID_P12_PASSWORD \
    -u DEVELOPER_ID_PROFILE -u DEVELOPER_ID_HELPER_PROFILE "$@"
}

tag="${1:-}"
upload=false
[ -n "$tag" ] || die "usage: scripts/release.sh <tag> [--upload]"
[ "$#" -le 2 ] || die "unexpected options"
case "${2:-}" in
  --upload) upload=true ;;
  "") ;;
  *) die "unknown release option" ;;
esac
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "release tags look like v1.2.3 (or v1.2.3-beta.1)"
version="${tag#v}"
root="$(cd "$(dirname "$0")/.." && pwd)"
# The current private preview is not a publishable dependency. Refuse before
# accessing any signing inputs. Validate the exact lock in the cloned tag below.
without_signing_inputs python3 - "$root" <<'LOCK'
import pathlib,runpy,sys
base=pathlib.Path(sys.argv[1])
m=runpy.run_path(str(base/"scripts/resolve-verqod.py"))
if m["load_lock"](base/"scripts/verqod-source.lock.json")["mode"]!="public":
    raise SystemExit("release blocked: public Verqod source pin missing")
LOCK

missing=()
for name in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD DEVELOPER_ID_PROFILE ASC_KEY_PATH \
            ASC_API_KEY_ID ASC_API_ISSUER_ID KEYNOD_TEAM_ID KEYNOD_BUNDLE_PREFIX; do
  [ -n "${!name:-}" ] || missing+=("$name")
done
[ "${#missing[@]}" -eq 0 ] || die "missing ${missing[*]} (see docs/RELEASING.md)"
[[ "$KEYNOD_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "KEYNOD_TEAM_ID must be a 10-character Team ID"
[[ "$KEYNOD_BUNDLE_PREFIX" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "KEYNOD_BUNDLE_PREFIX must be a reverse-DNS prefix"
for tool in git xcodebuild xcodegen gh jq python3; do command -v "$tool" > /dev/null || die "$tool is not installed"; done

origin="$(without_signing_inputs git -C "$root" remote get-url origin)"
case "$origin" in
  https://github.com/OnurrUgur/keynod|https://github.com/OnurrUgur/keynod.git|git@github.com:OnurrUgur/keynod.git|git@github.com:OnurrUgur/keynod) ;;
  *) die "release origin is not the official Keynod repository" ;;
esac
out="$root/build/release"

# --- The source: exactly the public tag, and only if it is on main -----------------------------
step "Checking $tag on $origin"
without_signing_inputs git -C "$root" fetch --quiet origin main
remote_tag="$(without_signing_inputs git ls-remote --tags "$origin" "refs/tags/$tag^{}" | cut -f1)"
[ -n "$remote_tag" ] || remote_tag="$(without_signing_inputs git ls-remote --tags "$origin" "refs/tags/$tag" | cut -f1)"
[ -n "$remote_tag" ] || die "$tag isn't on $origin; push the tag first"
without_signing_inputs git -C "$root" cat-file -e "$remote_tag^{commit}" 2> /dev/null || without_signing_inputs git -C "$root" fetch --quiet origin "refs/tags/$tag:refs/tags/$tag"
without_signing_inputs git -C "$root" merge-base --is-ancestor "$remote_tag" origin/main || die "$tag ($remote_tag) isn't on main"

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
without_signing_inputs git clone --quiet --depth 1 --branch "$tag" "$origin" "$work/src"
src="$work/src"
[ "$(without_signing_inputs git -C "$src" rev-parse HEAD)" = "$remote_tag" ] || die "the clone of $tag isn't commit $remote_tag"
project_version="$(sed -n 's/^ *CFBundleShortVersionString: *"\([^"]*\)".*/\1/p' "$src/project.yml" | sed -n 1p)"
[ "$project_version" = "$version" ] || die "$tag, but project.yml says $project_version; bump project.yml first"

# Materialize the exact reviewed public dependency; never read the caller's sibling
# checkout or use an unpinned SwiftPM version, package cache, or working tree.
without_signing_inputs python3 "$src/scripts/resolve-verqod.py" --locked --release --destination "$work/Verqod"

# Everything that generates code runs before the certificate is in a keychain.
step "Generating the Xcode project"
cat > "$src/Local.xcconfig" <<EOF
KEYNOD_TEAM_ID = $KEYNOD_TEAM_ID
KEYNOD_BUNDLE_PREFIX = $KEYNOD_BUNDLE_PREFIX
KEYNOD_ICLOUD_CONTAINER =
KEYNOD_ENTITLEMENTS = Keynod/KeynodMac.entitlements
EOF
without_signing_inputs make -C "$src" project > /dev/null
without_signing_inputs xcodebuild -version | sed -n 1p # head would close the pipe early, which pipefail turns into a stop
build="$work/build"
updater=false
if [ -f "$src/verqod.json" ]; then
  updater=true
  [ -n "${DEVELOPER_ID_HELPER_PROFILE:-}" ] || die "missing DEVELOPER_ID_HELPER_PROFILE (see docs/RELEASING.md)"
  [ "$(jq -r .teamID "$src/verqod.json")" = "$KEYNOD_TEAM_ID" ] || die "verqod.json is for another team"
  [ "$(jq -r .helperIdentifier "$src/verqod.json")" = "$KEYNOD_BUNDLE_PREFIX.verqod.helper" ] || die "verqod.json names another update helper"
  asset_prefix="$(jq -r .assetPrefix "$src/verqod.json")"
  [[ "$asset_prefix" =~ ^[A-Za-z0-9-]+$ ]] || die "assetPrefix in verqod.json may hold only letters, digits and dashes"
  step "Building the update tools before loading the signing identity"
  verqod_build=(swift build -c release --arch arm64 --arch x86_64 --package-path "$work/Verqod" --scratch-path "$build/verqod")
  without_signing_inputs "${verqod_build[@]}" > /dev/null
  verqod="$(without_signing_inputs "${verqod_build[@]}" --show-bin-path)/verqod"
fi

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
  | awk -v team="($KEYNOD_TEAM_ID)\"" '!found && /"Developer ID Application: / && index($0, team) { print $2; found = 1 }')"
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
without_signing_inputs xcodebuild -project "$src/Keynod.xcodeproj" -scheme Keynod -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$build/dd" -archivePath "$build/Keynod.xcarchive" \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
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
without_signing_inputs xcodebuild -exportArchive -archivePath "$build/Keynod.xcarchive" -exportPath "$build/export" \
  -exportOptionsPlist "$build/ExportOptions.plist" > /dev/null
app="$build/export/Keynod.app"

step "Checking the signature and entitlements"
# check_signature <bundle> <application identifier>: Developer ID, team, runtime, timestamp, own keychain group.
check_signature() {
  local details rights="$work/rights.plist"
  codesign --verify --strict --deep "$1"
  details="$(codesign -dv --verbose=4 "$1" 2>&1)"
  grep -q "^Authority=Developer ID Application: .*($KEYNOD_TEAM_ID)$" <<< "$details" || die "$1 is not signed with Developer ID for $KEYNOD_TEAM_ID"
  grep -q "^TeamIdentifier=$KEYNOD_TEAM_ID$" <<< "$details" || die "$1 has the wrong TeamIdentifier"
  grep -Eq "^CodeDirectory .*flags=.*runtime" <<< "$details" || die "hardened runtime is off in $1"
  grep -q "^Timestamp=" <<< "$details" || die "no secure timestamp in $1"
  [ -f "$1/Contents/embedded.provisionprofile" ] || die "no embedded provisioning profile in $1"
  codesign -d --entitlements - --xml "$1" > "$rights" 2> /dev/null
  entitlement() { /usr/libexec/PlistBuddy -c "Print :$1" "$rights" 2> /dev/null; }
  [ "$(entitlement com.apple.application-identifier)" = "$2" ] || die "the application identifier of $1 isn't $2"
  [ "$(entitlement keychain-access-groups:0)" = "$2" ] || die "the keychain group of $1 isn't $2"
  if entitlement keychain-access-groups:1 > /dev/null; then die "$1 has more than its own keychain group"; fi
  if entitlement com.apple.security.get-task-allow > /dev/null; then die "$1 is debuggable (get-task-allow)"; fi
  if entitlement com.apple.developer.icloud-services > /dev/null; then die "the Mac-only release must not carry iCloud entitlements"; fi
  grep "^Authority=Developer ID Application" <<< "$details"
}
check_signature "$app" "$expected"
codesign -d --entitlements - --xml "$app" > "$work/entitlements.plist" 2> /dev/null
actual_archs="$(/usr/bin/lipo -archs "$app/Contents/MacOS/Keynod")"
[[ "$actual_archs" == *arm64* && "$actual_archs" == *x86_64* ]] || die "the app must run on Apple silicon and Intel"
if $updater; then
  step "Adding the update helper"
  # Signs the helper with its own profile and keychain group, pins it in the app,
  # signs the app again with the same entitlements and checks the result.
  mkdir -p "$build/sealed"
  without_signing_inputs "$verqod" seal "$app" --plan "$src/verqod.json" --identity "$identity" --keychain "$keychain" \
    --helper-profile "$DEVELOPER_ID_HELPER_PROFILE" --output "$build/sealed"
  app="$build/sealed/Keynod.app"
  # This is the app that ships, so it is checked again, and its helper too.
  check_signature "$app" "$expected"
  check_signature "$app/Contents/Helpers/VerqodHelper.app" "$KEYNOD_TEAM_ID.$KEYNOD_BUNDLE_PREFIX.verqod.helper"
  codesign -d --entitlements - --xml "$app" > "$work/sealed-entitlements.plist" 2> /dev/null
  cmp -s <(plutil -convert xml1 -o - "$work/entitlements.plist") <(plutil -convert xml1 -o - "$work/sealed-entitlements.plist") \
    || die "the entitlements changed while the update helper was added"
fi

step "Notarizing the app"
ditto -c -k --keepParent "$app" "$build/Keynod.zip"
without_developer_id_inputs "$src/scripts/notarize.sh" "$build/Keynod.zip" "$app"
/usr/bin/syspolicy_check distribution "$app"
/usr/sbin/spctl --assess --type execute "$app"
dmg_name="Keynod-$version.dmg"

step "Building, signing and notarizing the DMG"
dmg="$build/$dmg_name"
mkdir -p "$build/dmg"
ditto "$app" "$build/dmg/Keynod.app"
ln -s /Applications "$build/dmg/Applications"
hdiutil create -quiet -volname "Keynod $version" -srcfolder "$build/dmg" -fs HFS+ -format UDZO -ov "$dmg"
codesign --sign "$identity" --keychain "$keychain" --timestamp "$dmg"
without_developer_id_inputs "$src/scripts/notarize.sh" "$dmg" "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"

mkdir -p "$out"
cp "$dmg" "$out/"
(cd "$out" && shasum -a 256 "$dmg_name" > "$dmg_name.sha256")
step "Built $out/$dmg_name"
cat "$out/$dmg_name.sha256"
files=("$out/$dmg_name" "$out/$dmg_name.sha256")
if $updater; then
  # The archive holds the same signed and notarized app as the DMG. pack unpacks and checks it.
  archive="$out/$asset_prefix$version.aar"
  rm -f "$archive"
  without_signing_inputs "$verqod" pack "$app" --output "$out"
  [ -f "$archive" ] || die "verqod pack wrote no archive"
  (cd "$out" && shasum -a 256 "$asset_prefix$version.aar" > "$asset_prefix$version.aar.sha256")
  files+=("$archive" "$archive.sha256")
  echo "Installed copies see this version only after its manifest is signed and uploaded: docs/RELEASING.md, \"The update feed\"."
fi

# --- Draft release (never published here) -------------------------------------------------------
if $upload; then
  step "Attaching to the draft release $tag"
  repo="$(without_signing_inputs gh repo view "$origin" --json nameWithOwner --jq .nameWithOwner)"
  [ "$repo" = "OnurrUgur/keynod" ] || die "unexpected draft destination"
  if draft="$(without_signing_inputs gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft 2> /dev/null)"; then
    [ "$draft" = true ] || die "release $tag is published; its files aren't replaced. Make a new version tag."
    without_signing_inputs gh release upload "$tag" "${files[@]}" --repo "$repo" --clobber
  else
    sed -e "s/@VERSION@/$version/g" -e "s|@REPO@|$repo|g" "$src/docs/release-notes.md" > "$work/notes.md"
    without_signing_inputs gh release create "$tag" "${files[@]}" --repo "$repo" --draft --verify-tag \
      --title "Keynod $version" --notes-file "$work/notes.md" --generate-notes
  fi
  echo "Draft ready: read it on GitHub, then publish it there."
fi
