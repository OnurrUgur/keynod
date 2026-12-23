# `keynod secret add` / `request` / `delete`

## Add

Creates a new secret. Always asks for approval. It never changes an existing secret, and refuses a title (or a Key ID field) that already exists.

```bash
keynod secret add --title "OpenAI" --concealed "Key"
keynod secret add --title "Anthropic" --details "Production #ai" \
  --field "Org=acme" --concealed "Key" --file "Cert=./key.p8"
```

- `--title "T"`: required.
- `--details "text #tags"`: a description; words starting with `#` become tags.
- `--field "Label=value"`: a plain field, shown by `keynod list`.
- `--concealed "Label"`: a concealed field. Without `=value` you type the value without echo (or pipe it on stdin), so the key never sits in the process list or your shell history. Prefer that to `--concealed "Label=value"`.
- `--file "Label=path"`: stores a file (for example an App Store Connect `.p8`) as a concealed field.

Every option except `--title` can be repeated. You can also add secrets in the app, or with **Save to Vault** on the [Key Catcher](../../README.md#key-catcher) card.

## Request

For agents: ask for a key that isn't in the Vault, so nobody has to paste one into a chat.

```bash
keynod secret request --title "Resend" --field "Key" --reason "send the welcome email"
```

Keynod opens a window on the Mac. It names the secret and field, who asks and from which folder, and the reason, marked as the asker's own words. You paste the key and confirm with Touch ID, or decline. The window never fills anything in, and it doesn't take the keyboard until you click it.

- `--title "T"`: required. A title that exists already is refused, as with `add`, so a request can't replace a key.
- `--field "Label"`: the field's name (default `Key`). Title and field together are at most 59 characters, so later approvals can name them in full.
- `--reason "why"`: at most 200 characters.

The title and field can't contain double quotes; in the reason they become `'`.

It prints `stored "Resend/Key"` and nothing else about the key. If you decline, or don't answer within 9 minutes, it exits with an error that says `declined` or `timed out`. Stopping the command closes the window. Give it that long when an agent's own command timeout is shorter.

One request can be open at a time, and after three in a row that ended without a key Keynod opens none for 10 minutes. The iPhone isn't asked. A key that comes as a file (such as a `.p8`) goes in with `add --file` or in the app.

## Delete

```bash
keynod secret delete "OpenAI"
keynod secret delete 3F2A9C1E-0B7D-4C1A-9E55-2D8B6A1F0C33 "Old Stripe"
```

Deletes secrets and their values for good. Takes exact ids or full titles only (no partial matches), and asks for approval every time.

See also: [`list`](list.md), [`import`](import.md).
