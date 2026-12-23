# Keynod and the alternatives

Several good tools hand secrets to a command so they don't sit in a `.env` file. This page says what each is for, and when another one fits you better. Checked against each project's own documentation in December 2026; if something has changed, please [open an issue](https://github.com/OnurrUgur/keynod/issues).

## When something else fits better

- **You work on Linux or Windows, or your team does:** Keynod is for the Mac. Look at [varlock](https://varlock.dev), [dotenvx](https://dotenvx.com) or [fnox](https://fnox.jdx.dev).
- **A team shares the secrets:** Keynod has no sharing; the vault is yours, on one Mac. The [1Password CLI](https://developer.1password.com/docs/cli/) shares vaults, dotenvx commits an encrypted `.env`, and fnox does either.
- **CI and servers:** a runner can't touch a sensor. All four of the others work there.
- **You already keep keys in a password manager or a cloud store:** varlock and fnox read from many of them, so nothing has to move.
- **You want a schema for your settings:** varlock checks types and required values. Keynod doesn't. (Both can look for keys that sit in files: `varlock scan` and [`keynod scan`](commands/scan.md).)
- **An agent only calls HTTPS APIs:** fnox's [credential proxy](https://fnox.jdx.dev/guide/proxy) gives the agent a placeholder and puts the real key into requests your rules allow. The program never holds the key at all; with Keynod, the command you approve does.

## What Keynod is for

One person, a Mac, and agents that run commands. A person approves each use, and the approval says what will run:

- **The approval names the command:** the real program, its arguments, the folder, the keys and who is asking. Not "allow access to your vault".
- **From anywhere:** Touch ID at the Mac, or Face ID on your iPhone while you're away, over your private iCloud (for that, build both apps from source). Your agent's own permission prompts can come to the iPhone too.
- **Nothing to sign up for:** no account, no server, no subscription. The values are in the Mac's Keychain.

## Side by side

| | Keynod | 1Password CLI | varlock | dotenvx | fnox |
| --- | --- | --- | --- | --- | --- |
| Where the values are | the Mac's Keychain | your 1Password account | a provider you pick, or encrypted on the device | an encrypted `.env`; its private key in `.env.keys` or the environment | encrypted in `fnox.toml`, a password manager, a cloud store or the OS keychain |
| Hands them to a command | `keynod run` | `op run` | `varlock run` | `dotenvx run` | `fnox exec` |
| A person approves | each command, by name; the same one may repeat for 5 minutes, except under Claude Code and `keynod mcp`, where it repeats only if you allow that one to, for up to an hour | the terminal session, until 10 minutes without use (12 hours at most) | depends on the provider | – | depends on the provider |
| Hides values in the command's output | when the output isn't a terminal | yes, unless `--no-masking` | log redaction | for Claude, Codex and Cursor, when you turn it on | in its MCP server and on GitHub Actions |
| Mapping you can commit, without values | `keynod.toml` | an env file with `op://` references | `.env.schema`, with types and validation | the encrypted `.env` itself | `fnox.toml` |
| Runs on | macOS 14+ | macOS, Linux, Windows | macOS, Linux, Windows, Docker | macOS, Linux, Windows | macOS, Linux, Windows |
| Teams, CI and servers | no | yes | yes | yes | yes |
| Price | free, MIT | needs a 1Password subscription | free, MIT | free, BSD-3-Clause; a paid service on top | free, MIT |

A dash means we found nothing about it in that project's documentation.

Sources: [1Password app integration security](https://developer.1password.com/docs/cli/app-integration-security/) and [`op run`](https://developer.1password.com/docs/cli/reference/commands/run/), the [varlock](https://github.com/dmno-dev/varlock), [dotenvx](https://github.com/dotenvx/dotenvx) and [fnox](https://github.com/jdx/fnox) repositories.

None of these stops a command you approved from misusing a key it was given. Neither does Keynod: [SECURITY.md](../SECURITY.md).
