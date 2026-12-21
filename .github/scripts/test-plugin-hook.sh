#!/bin/sh
# Tests plugins/keynod/scripts/keynod-hook.sh with a fake `keynod` and a throwaway HOME:
# it runs the installed command, stays quiet without one, and defers to hooks that
# `keynod hooks install` already put in ~/.claude/settings.json.
set -u
hook="$(cd "$(dirname "$0")/../.." && pwd)/plugins/keynod/scripts/keynod-hook.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home/.local/bin" "$tmp/home/.claude" "$tmp/path"
failures=0

check() { # name, expected output, event, PATH, stdin
  out=$(printf '%s' "$5" | HOME="$tmp/home" PATH="$4:/usr/bin:/bin" sh "$hook" "$3" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$2" ]; then
    echo "FAIL $1: status $status, output '$out', expected '$2'"
    failures=$((failures + 1))
  else
    echo "ok   $1"
  fi
}

fake() { # path, label
  printf '#!/bin/sh\necho "%s $* $(cat)"\n' "$2" > "$1"
  chmod +x "$1"
}

check "no keynod anywhere: quiet" "" permission /nonexistent '{}'

fake "$tmp/path/keynod" path
check "keynod on PATH" 'path hook question {"q":1}' question "$tmp/path" '{"q":1}'

fake "$tmp/home/.local/bin/keynod" local
check "~/.local/bin/keynod first" 'local hook permission {"a":1}' permission "$tmp/path" '{"a":1}'
check "unknown event: quiet" "" bogus "$tmp/path" '{}'

cat > "$tmp/home/.claude/settings.json" <<'JSON'
{
  "hooks": {
    "PermissionRequest": [{"hooks": [{"command": "/Users/me/.local/bin/keynod hook permission", "timeout": 1900, "type": "command"}]}],
    "Stop": [{"hooks": [{"command": "'/Users/me and you/.local/bin/keynod' hook stop", "timeout": 1900, "type": "command"}]}]
  }
}
JSON
check "settings has the permission hook: quiet" "" permission "$tmp/path" '{}'
check "settings has the stop hook (quoted path): quiet" "" stop "$tmp/path" '{}'
check "settings lacks the question hook: runs" 'local hook question {}' question "$tmp/path" '{}'

[ "$failures" -eq 0 ] || exit 1
