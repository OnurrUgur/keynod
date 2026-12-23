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

### GitHub Copilot CLI

`copilot plugin marketplace add OnurrUgur/keynod` and `copilot plugin install keynod@keynod` work as well, but Copilot uses its permission hook differently. It runs the hook **before** its own rules, for calls it would have allowed without a prompt too, and an Allow or Deny from the hook replaces those rules. So while Remote Mode is on:

- your iPhone is asked about every tool call except reads, not only the ones Copilot would ask you about;
- Allow lets a call through even when one of your Copilot rules denies it. The card shows the whole call, so read it.

Finished turns stay on the Mac: Copilot doesn't pass the last message to the hook. If `keynod hooks install` put hooks in `~/.claude/settings.json`, the plugin stays quiet in Copilot too; run `keynod hooks uninstall` and use the plugin in Claude Code as well.

## Remove

```bash
claude plugin uninstall keynod@keynod
codex plugin remove keynod@keynod        # in Codex
```
