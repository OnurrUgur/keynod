#!/bin/sh
# Claude Code hook for the Keynod plugin: runs `keynod hook <permission|stop|question>`,
# which reads Claude's JSON on stdin and asks your paired iPhone while Remote Mode is on.
#
# Exits quietly (no output, status 0, so Claude Code carries on as usual) when:
# - `keynod` isn't installed (this plugin bundles no binary and makes no network calls);
# - `keynod hooks install` already put the same hook in ~/.claude/settings.json, which
#   then handles the event, so the iPhone isn't asked twice.
# `keynod hook` itself stays quiet when Remote Mode is off, Keynod isn't running, or
# KEYNOD_HOOKS_OFF=1 is set.

event="$1"
case "$event" in
  permission | stop | question) ;;
  *) exit 0 ;;
esac

# The installer writes `"<path>/keynod hook <event>"` (the path in single quotes when it
# has spaces); Keynod's own check (ClaudeHooks.isOurs) accepts the same commands.
settings="$HOME/.claude/settings.json"
if [ -f "$settings" ] && grep -Eq "keynod'? hook $event\"" "$settings"; then
  exit 0
fi

# Where `make link` puts it first, then whatever `keynod` the PATH finds (e.g. Homebrew).
keynod="$HOME/.local/bin/keynod"
if [ ! -x "$keynod" ]; then
  keynod=$(command -v keynod 2>/dev/null) || exit 0
  [ -x "$keynod" ] || exit 0
fi

exec "$keynod" hook "$event"
