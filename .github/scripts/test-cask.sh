#!/bin/sh
# Tests scripts/cask.sh: the cask it prints is valid Ruby, names this version, checksum and app,
# and links the command as `keynod` (the app checks the name it is called by).
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failures=0
sha=$(printf 'dmg' | shasum -a 256 | cut -d' ' -f1)

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; failures=$((failures + 1)); }

"$root/scripts/cask.sh" 1.2.3 "$sha" com.example.keynod.app > "$tmp/keynod.rb" || bad "renders"
if ruby -c "$tmp/keynod.rb" > /dev/null; then ok "valid Ruby"; else bad "valid Ruby"; fi
if grep -q '@[A-Z_0-9]*@' "$tmp/keynod.rb"; then bad "nothing left to fill in"; else ok "nothing left to fill in"; fi
for line in 'version "1.2.3"' "sha256 \"$sha\"" 'uninstall quit: "com.example.keynod.app"' \
  'binary "#{appdir}/Keynod.app/Contents/MacOS/Keynod", target: "keynod"'; do
  if grep -qF "$line" "$tmp/keynod.rb"; then ok "$line"; else bad "$line"; fi
done

# The cask asks for the macOS the app is built for (Homebrew names versions, project.yml numbers them).
target=$(sed -n 's/^ *macOS: *"\([0-9]*\)\..*/\1/p' "$root/project.yml" | head -1)
if [ "$target" = 14 ] && grep -q 'depends_on macos: :sonoma' "$tmp/keynod.rb"; then ok "macOS version"; else
  bad "macOS version: project.yml says macOS $target; update packaging/keynod.rb.in and this check together"
fi

refuses() { # name, then the arguments
  name="$1"; shift
  if "$root/scripts/cask.sh" "$@" > /dev/null 2>&1; then bad "refuses $name"; else ok "refuses $name"; fi
}
refuses "a tag instead of a version" v1.2.3 "$sha" com.example.keynod.app
refuses "a short checksum" 1.2.3 abc com.example.keynod.app
refuses "a bundle id that isn't one" 1.2.3 "$sha" 'x"; system "true'
refuses "a missing argument" 1.2.3 "$sha"

[ "$failures" -eq 0 ] || exit 1
