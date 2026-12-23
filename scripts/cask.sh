#!/bin/bash
# Prints the Homebrew cask for one release, from packaging/keynod.rb.in. scripts/release.sh runs
# it on the DMG it just made, so a release and its cask can't drift apart. See docs/RELEASING.md.
#
# Usage: scripts/cask.sh <version> <sha256 of the DMG> <bundle id>
set -euo pipefail

die() { echo "cask: $*" >&2; exit 1; }
[ "$#" -eq 3 ] || die "usage: scripts/cask.sh <version> <sha256 of the DMG> <bundle id>"
[[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "\"$1\" isn't a version like 1.2.3"
[[ "$2" =~ ^[0-9a-f]{64}$ ]] || die "\"$2\" isn't a SHA-256"
[[ "$3" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "\"$3\" isn't a bundle id"

sed -e "s/@VERSION@/$1/g" -e "s/@SHA256@/$2/g" -e "s/@BUNDLE_ID@/$3/g" \
  "$(cd "$(dirname "$0")/.." && pwd)/packaging/keynod.rb.in"
