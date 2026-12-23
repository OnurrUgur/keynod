# `keynod scan`

Finds keys that sit in files in plain text: `.env` files, shell profiles, agent settings, transcripts. It says what kind of key and where, never a value, not even a part of one. A key that Key Catcher recognises in a file's name is replaced too. It only reads, asks for no approval and sends nothing anywhere. Keynod doesn't have to be running.

```bash
keynod scan                    # this folder, and the usual places in your home folder
keynod scan ~/Projects .env    # only these
keynod scan --json             # every hit with its file and line, for a script
```

```text
~/Projects/acme/.env                         3 keys    OpenAI API Key (line 2), Stripe Live Key (line 5), SESSION_SECRET (line 9)
~/Projects/acme/.claude/settings.local.json  1 key     GitHub Token (line 14)
~/.zshrc                                     1 key     Anthropic API Key (line 41)
~/.claude/projects (transcripts)             2 keys    in 1 of 212 files; `keynod scan ~/.claude/projects` names them

7 keys in 4 places. Nothing was changed or sent anywhere.
Skipped: 12 binary files, .git, node_modules
```

Under the list it says what to do with each kind of place. A key that was in a transcript, a shell history or a commit has been out of your hands: make a new one at the provider and delete the old one there.

## Where it looks

- **This folder** and everything under it, except other people's code and build leftovers (`node_modules`, `.git`, `.venv`, `Pods`, `DerivedData` and the like). In your home folder itself, and in the folders above it, it looks only at the places below.
- **Shell profiles and history**: zsh, bash and fish.
- **Agent settings and MCP configuration**: Claude Code and the Claude app, Codex, Cursor, Gemini CLI, Copilot CLI, Windsurf, VS Code.
- **Claude Code's transcripts**, in `~/.claude/projects`.

With paths, only those. It never goes to Desktop, Documents or Downloads by itself, so macOS doesn't ask for access. Links aren't followed; binary files and files over 10 MB (200 MB for transcripts and with paths) are skipped and counted, and so is what is only in iCloud, since reading it would download it.

Inside Claude Code, `keynod scan` without a path looks at the project only.

## What it finds

- Every key [Key Catcher](../../README.md#key-catcher) knows, and private keys. An obvious placeholder (`sk-ant-xxxxxxxx…`) isn't one.
- In `.env` files, also a variable whose name says secret (`SESSION_SECRET`, `ADMIN_PASSWORD`) and an address with a password in it (`postgres://app:…@db`). Files like `.env.example` are left out of this.

A secret without a known shape, in another kind of file, isn't found: a clean result isn't proof.

## Exit status

- `0`: no key found, and everything was looked at.
- `1`: a key found. If the scan was incomplete too, the text says so and the JSON has `"incomplete": true`.
- `2`: an error such as a missing path, or no key found in an incomplete scan: a path you named can't be scanned (a pipe, a device, a binary file), or a file was unreadable, too large, only in iCloud or past the first 50,000.

Binary files in a folder and the skipped folders above don't make a scan incomplete.

See also: [`import`](import.md), which moves a `.env` into the Vault, and [`run`](run.md).
