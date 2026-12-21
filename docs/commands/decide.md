# `keynod decide` / `keynod code`

Ask your paired iPhone from a script, and get the answer on stdout. Both need the [iPhone app](../../README.md#iphone-face-id-approvals) paired.

```bash
keynod decide "Deploy to production?" --option Yes --option No
keynod decide "What should the release be called?" --text --timeout 1h
keynod code "GitHub"            # ask for a verification code
```

- `decide "Question?"`: give each answer with `--option` (repeatable), and/or `--text` to allow an answer in words. Prints the chosen option and/or the text.
- `code "Service"`: asks for a verification code and prints it.
- `--timeout`: how long to wait, like `90s`, `30m`, `1h`. Defaults: 30 minutes for `decide`, 10 minutes for `code`.
- Exits with an error, and prints nothing on stdout, when you decline on the iPhone, no answer comes in time, or the iPhone can't be asked.

```bash
if [ "$(keynod decide 'Deploy to production?' --option Yes --option No)" = Yes ]; then ./deploy.sh; fi
```
