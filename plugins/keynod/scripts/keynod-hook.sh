#!/bin/sh
# Agent hook for the Keynod plugin (Claude Code; Codex and Copilot CLI run it too): runs `keynod hook <permission|stop|question>`,
# which reads the agent's JSON on stdin and asks your paired iPhone while Remote Mode is on.
#
# Exits quietly (no output, status 0, so the agent carries on as usual) when:
# - `keynod` isn't installed (this plugin bundles no binary and makes no network calls);
# - `keynod hooks install` already put the same hook in ~/.claude/settings.json, which
#   then handles the event, so the iPhone isn't asked twice (not in Codex, which doesn't
#   read that file).
# `keynod hook` itself stays quiet when Remote Mode is off, Keynod isn't running, or
# KEYNOD_HOOKS_OFF=1 is set.

event="$1"
case "$event" in
  permission | stop | question) ;;
  *) exit 0 ;;
esac

# Codex sets PLUGIN_ROOT for a plugin's hooks, next to the CLAUDE_PLUGIN_ROOT that Claude Code
# sets. The iPhone's card then says "Codex" (`keynod` accepts only names it knows).
codex=
if [ -n "${PLUGIN_ROOT:-}" ] && [ "$PLUGIN_ROOT" = "${CLAUDE_PLUGIN_ROOT:-}" ]; then
  codex=1
  KEYNOD_HOOK_AGENT=codex
  export KEYNOD_HOOK_AGENT
fi

# The installer writes `"<path>/keynod hook <event>"` (the path in single quotes when it
# has spaces); Keynod's own check (ClaudeHooks.isOurs) accepts the same commands.
settings="$HOME/.claude/settings.json"
if [ -z "$codex" ] && [ -f "$settings" ] && grep -Eq "keynod'? hook $event\"" "$settings"; then
  exit 0
fi

# Where `make link` puts it first, then whatever `keynod` the PATH finds (e.g. Homebrew).
keynod="$HOME/.local/bin/keynod"
if [ ! -x "$keynod" ]; then
  keynod=$(command -v keynod 2>/dev/null) || exit 0
  [ -x "$keynod" ] || exit 0
fi

exec "$keynod" hook "$event"
