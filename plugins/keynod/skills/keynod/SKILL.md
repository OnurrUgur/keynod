---
name: keynod
description: Use secrets from the user's Keynod vault without seeing them. Use when a command needs an API key, token, password, .p8 or private key file, or a .env value; when a project has a keynod.toml; when the user says a key is "in Keynod"; and before printing, pasting, or writing any secret.
---

# Using secrets through Keynod

Keynod keeps the user's API keys in their Mac's Keychain. You never need a secret's value: you name the secret, Keynod asks the user (Touch ID on the Mac, or Face ID on their iPhone), and the value goes straight into the command.

## What to run

1. See what exists. This prints names, field labels and non-secret values only:

   ```bash
   keynod list            # or: keynod list <words>, keynod list --json
   ```

2. Give a secret to a command as an environment variable, or as a `0600` temporary file whose path is in the variable:

   ```bash
   keynod run --env OPENAI_API_KEY="OpenAI/Key" -- npm test
   keynod run --file ASC_KEY_PATH="App Store Connect/Private Key" -- fastlane beta
   ```

   A reference is `"<secret>/<field>"`: the secret's title (or a unique part of it, or its id) and the field label that `keynod list` shows.

3. When a tool can only read a file, write the secret to a git-ignored file:

   ```bash
   keynod inject "Stripe/Live Key" --to .env.local
   ```

4. If the project has a `keynod.toml` (which variable gets which `"<secret>/<field>"`; no values), `keynod run -- <command>` with no `--env` or `--file` uses it, once the user has allowed that exact file. `keynod allow` is refused inside Claude Code: when `run` says the mapping isn't allowed, ask the user to read the file and run `keynod allow` in their own terminal. You may write or edit a `keynod.toml` for them; any change needs a new `keynod allow`.

5. If keys sit in a `.env` file, don't open it. Suggest the user moves them with `keynod import .env --map` (one approval; values are never printed; it also writes the `keynod.toml`, which they trust with `keynod allow`), then uses them through `keynod run`. A key that was committed or read by an agent should also be rotated with its provider.

6. If the key isn't in Keynod yet, ask for it there, never in the chat. Tell the user a Keynod window is coming and where to get the key, then run this with a 10-minute timeout:

   ```bash
   keynod secret request --title "Resend" --field "Key" --reason "send the welcome email"
   ```

   They type the key into the window, or decline. You only see `stored "Resend/Key"` (use that reference with `keynod run`), `declined` or `timed out`. If they decline, don't ask again: ask how they want to go on. If this Keynod doesn't know `secret request`, ask them to run `keynod secret add --title "<Name>" --concealed "Key"` in their own terminal.

## Rules

- Never run `keynod get`. It prints a value, and Keynod refuses it inside Claude Code anyway.
- Never print, echo, log or `cat` a secret, never paste one into the chat, and never write one into a file that is committed. Output of `keynod run` that isn't a terminal shows secret values as `<concealed>`; don't try to get around that.
- Every `keynod run` and `keynod inject` you start asks the user for approval, every time. Tell them one is coming. If they deny it, stop and ask what they want; don't retry in a loop.
- If more than one secret could fit, ask the user which one. If none does, use step 6; don't ask them for the value.
- Keep the command easy to read: the user sees all of it before approving, and Keynod refuses one of more than 8,000 characters or 300 lines.
- If `keynod` isn't found, or says it can't reach the Keynod app, tell the user. Keynod is a Mac app (https://github.com/OnurrUgur/keynod); don't fall back to asking for the key.
