# `keynod run`

Runs a command with secrets in its environment, after you approve it. This is how an AI agent uses a key without seeing it.

```bash
keynod run --env OPENAI_API_KEY="OpenAI/Key" -- npm test
keynod run --env ANTHROPIC_API_KEY="Anthropic/Key" \
  --file ASC_KEY_PATH="App Store Connect/Private Key" -- fastlane beta
keynod run -- npm start      # variables from the project's keynod.toml, once allowed
```

- `--env NAME=ref`: the value goes into the variable `NAME`.
- `--file NAME=ref`: the value goes into a `0600` temporary file, and `NAME` holds its path (for tools that want a key file). The file is removed when the command ends.
- With no `--env` or `--file`, the variables come from the nearest [`keynod.toml`](allow.md), which you must have allowed.
- Everything after `--` is the command, run directly (not through a shell). Need a pipe or `&&`? Put it in a script, or run `sh -c '...'` (the approval then shows that whole line).

What the approval shows: the real file that will run (found the way the shell would, symlinks resolved; if it changes while you approve, nothing runs), its arguments as they'll run, the folder, the caller and every field released. A project with more keys than the dialog has room for works through its [`keynod.toml`](allow.md): you look through the full list once, and the dialog then says how many of those keys the command gets.

When stdout or stderr isn't a terminal (an agent capturing output, a pipe, a log file), each secret value in it is replaced with `<concealed>`, and so are its common encodings (base64, base64url, percent-encoding, hex and JSON escapes) for values of 6 bytes or more. That catches accidents; it doesn't stop a command that encodes or sends the value. Read the command before you approve it.

Inside Claude Code, and for commands started through [`keynod mcp`](../mcp.md), every `run` asks again. Elsewhere, the identical command line from the same shell (same environment, program file and folder) may repeat for 5 minutes without asking; locking the screen or sleep ends that.

See also: [`inject`](inject.md), [SECURITY.md](../../SECURITY.md).
