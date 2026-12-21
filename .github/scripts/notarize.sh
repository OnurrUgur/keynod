#!/bin/bash
# Submits one file (a .zip of the app, or the .dmg) to Apple's notary service, waits for
# the verdict, prints Apple's log when it isn't "Accepted", and staples the ticket to
# the path given as the second argument (the app or the DMG).
# Needs ASC_KEY_PATH, ASC_API_KEY_ID and ASC_API_ISSUER_ID in the environment.
set -euo pipefail

submit="$1"
staple="$2"
auth=(--key "$ASC_KEY_PATH" --key-id "$ASC_API_KEY_ID" --issuer "$ASC_API_ISSUER_ID")

if ! result=$(xcrun notarytool submit "$submit" "${auth[@]}" --wait --timeout 45m --output-format json); then
  echo "::error title=Notarization failed::notarytool couldn't submit $(basename "$submit"). Check ASC_API_KEY_P8_BASE64, ASC_API_KEY_ID and ASC_API_ISSUER_ID (docs/RELEASING.md)."
  exit 1
fi
id=$(jq -r '.id // empty' <<<"$result")
status=$(jq -r '.status // empty' <<<"$result")
echo "Notarization of $(basename "$submit"): ${status:-unknown} (submission ${id:-unknown})"
if [ "$status" != "Accepted" ]; then
  [ -n "$id" ] && xcrun notarytool log "$id" "${auth[@]}" || true
  echo "::error title=Notarization failed::Apple answered '${status:-nothing}' for $(basename "$submit"); its log is above."
  exit 1
fi

xcrun stapler staple "$staple"
xcrun stapler validate "$staple"
