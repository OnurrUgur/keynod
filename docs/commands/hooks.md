# `keynod hooks`

Installs the Claude Code hooks that send its permission prompts, questions (`AskUserQuestion`), plan approvals (`ExitPlanMode`) and finished turns that end with a question to your paired iPhone while **Remote Mode** is on. They stay quiet while it's off.

```bash
keynod hooks install     # adds Keynod's entries to ~/.claude/settings.json (or Keynod Settings → Claude Code Hooks → Install)
keynod hooks status      # installed, partly installed, or not installed
keynod hooks uninstall   # removes only Keynod's entries
```

- `install` and `uninstall` keep a timestamped backup of `~/.claude/settings.json` and leave every other entry alone.
- `install` writes the full path of your `keynod`: `~/.local/bin/keynod` (`make install`, `make link` or the DMG steps), the one on your `PATH`, or one in `/opt/homebrew/bin` or `/usr/local/bin`. Only a link that leads to this Keynod.app counts; another program called `keynod` is never written.
- Moved from one way of installing to another? If the old path is gone, `status` says "partly installed", and `install` points the hooks at the new one.
- The [Claude Code plugin](../../README.md#claude-code) installs the same hooks without editing your settings. When both are present, the settings-file hooks handle the events and the plugin's copies stay quiet. `keynod hooks status` reports only the settings file.

What the hooks do, and when they stay silent: README, [Claude Code hooks and Remote Mode](../../README.md#claude-code-hooks-and-remote-mode).

`keynod hook permission|stop|question` is what Claude Code (and Codex, through the plugin) runs, with its JSON on stdin; it isn't meant to be run by hand. Set `KEYNOD_HOOKS_OFF=1` to turn the hooks off for one Claude session, such as an automated run.
