# Keynod plugin for Claude Code and Codex

This plugin connects Claude Code, and Codex, to [Keynod](https://github.com/OnurrUgur/keynod), the Mac app that keeps your API keys in the Keychain behind Touch ID and Face ID.

- **Skill**: teaches Claude to use `keynod list`, `keynod run` and `keynod inject`, so it uses your keys without seeing them, and never `keynod get`.
- **Hooks**: Claude Code's permission prompts, questions (`AskUserQuestion`), plan approvals (`ExitPlanMode`) and finished turns that end with a question go to your paired iPhone while Keynod's Remote Mode is on. They are the same hooks `keynod hooks install` adds, and they stay quiet while Remote Mode is off.

## Install

Install the Keynod app and its `keynod` command first (see the [README](https://github.com/OnurrUgur/keynod#install)). Then:

```bash
claude plugin marketplace add OnurrUgur/keynod
claude plugin install keynod@keynod
```

In Codex:

```bash
codex plugin marketplace add OnurrUgur/keynod
codex plugin add keynod@keynod
```

Codex asks you once to trust the hooks. Permission prompts and finished turns that end with a question then reach your iPhone, on a card that says "Codex". `AskUserQuestion` and `ExitPlanMode` are Claude Code's own tools, so that hook does nothing in Codex.

The plugin bundles no binary and makes no network calls. Its hooks run `~/.local/bin/keynod` (where `make install` links it), or else the first `keynod` on your `PATH`, and do nothing if neither exists.

If you already ran `keynod hooks install`, in Claude Code the hooks in `~/.claude/settings.json` keep handling those events and the plugin's copies stay quiet, so nothing asks twice. To keep only the plugin, run `keynod hooks uninstall`. `keynod hooks status` reports only the settings-file hooks.

### GitHub Copilot CLI: not supported

Copilot can install this plugin, but please don't: it runs a permission hook before its own rules, so an Allow on your iPhone would let through a call that one of your Copilot rules denies.

## Remove

```bash
claude plugin uninstall keynod@keynod
codex plugin remove keynod@keynod        # in Codex
```
