# Releasing Keynod

A release is built and signed on the maintainer's Mac by [`scripts/release.sh`](../scripts/release.sh), not in GitHub Actions. The Developer ID certificate and the notarization key are never stored in GitHub or CI: they sit in a secret manager that asks for Touch ID each time, and exist on disk only while the script runs.

**Why not sign in CI?** Signing in GitHub Actions puts an exportable certificate in GitHub secrets. Whoever controls the maintainer's GitHub session or token (including any tool or AI agent on that machine using `gh`) could tag a commit, approve the run and copy the certificate, then sign anything as the maintainer. Keeping the certificate behind Touch ID means every signature needs the maintainer in person, the same rule Keynod applies to your secrets.

## What the script does

`scripts/release.sh <tag> [--upload]`:

1. Refuses unless the tag is on GitHub and on `main`, and `project.yml`'s `CFBundleShortVersionString` matches it.
2. Clones exactly that tag from GitHub into a private temporary folder, resolves the exact public Verqod source lock and generates the Xcode project there (before any secret is loaded). Local changes and ignored files cannot enter either checkout.
3. Loads the Developer ID certificate into a temporary keychain with a random password, and the Developer ID profile into Xcode's profile folder, for this run only.
4. Archives and exports `Keynod.app` (Release, Developer ID, hardened runtime, secure timestamp), then checks the signature: Developer ID for the team, `application-identifier` and `keychain-access-groups` = `<TEAM>.<prefix>.app`, not debuggable, no iCloud entitlements.
5. If the tag holds `verqod.json`, adds the update helper with `verqod seal` (see [In-app updates](#in-app-updates)).
6. Notarizes and staples the app, builds `Keynod-<version>.dmg` (with an Applications link), signs, notarizes and staples it, and checks both with `spctl`.
7. Writes the DMG and its SHA-256, and with `verqod.json` also the update archive, to `build/release/`. With `--upload`, attaches them to a **draft** GitHub release for the tag (notes from [`release-notes.md`](release-notes.md) plus GitHub's change list). It never publishes.
8. On exit, success or not, removes the temporary keychain, the profile it added, and the clone, and restores the keychain search list.

## Why the release is Mac only

The release is built with `Keynod/KeynodMac.entitlements`: the Vault, Touch ID, the `keynod` command, Key Catcher and `keynod import` / `keynod.toml` all work. iPhone approvals, and the Claude Code hooks that go to the iPhone, don't.

CloudKit containers belong to one Apple Developer team, and the Mac app and the iPhone app pair through the same container. People build the iPhone app themselves under their own team, so its container is theirs; a Mac app signed with the maintainer's team can't reach it. A release with the iCloud entitlements would pair only with an iPhone app the maintainer signs and ships (TestFlight or the App Store).

So: download the DMG for the Mac features; build both apps from source (README → Install, then iPhone Face ID Approvals) for iPhone approvals. If an official iPhone app ships one day, switch the script to `Keynod/Keynod.entitlements`, set `KEYNOD_ICLOUD_CONTAINER`, enable iCloud with that container on the App ID, and make a new Developer ID profile.

A Keynod someone built with their own team keeps its secrets in that team's keychain group, which the release can't read. Moving over: **Export Vault…** in the old build, quit it, rename `~/Library/Application Support/Keynod` to `Keynod-old`, install the release, **Import Vault…**. The release notes say this.

## One-time setup

You need the Account Holder role in a paid Apple Developer Program membership (only it can create Developer ID certificates), Xcode, XcodeGen, Python 3, `jq` and the GitHub CLI.

1. **App ID:** `<prefix>.app` (for example `dev.keynod.app`) on developer.apple.com → Identifiers.
2. **Developer ID Application certificate:** developer.apple.com → Certificates → **+** → Developer ID Application, from a CSR whose private key you generate yourself. Pack key and certificate into a `.p12` with a long random password.
3. **Developer ID profile:** Profiles → **+** → Distribution → Developer ID → Mac → the App ID → the certificate.
4. **App Store Connect API key for notarization:** App Store Connect → Users and Access → Integrations → Team Keys → **+**, access **Developer** (the lowest role that can notarize), used for nothing else.
5. Store the `.p12`, its password, the profile and the `.p8` in a secret manager that asks for Touch ID per use (Keynod itself, or another), then delete every other copy. Don't put them in GitHub secrets, CI, or plain files.

## Making a release

1. Merge a pull request that sets `CFBundleShortVersionString` (and bumps `CFBundleVersion`) for all application targets in `project.yml`.
2. Read what changed since the last release (`git log --oneline v<previous>..main`, and the diff for anything touching `Keynod/`). The signature says the maintainer vouches for this code.
3. Tag `main` and push the tag:

   ```bash
   git switch main && git pull
   git tag -a v0.2.0 -m "Keynod 0.2.0" && git push origin v0.2.0
   ```

4. Run the script through your secret manager, so each secret is handed over only after Touch ID. With Keynod:

   ```bash
   keynod run \
     --file DEVELOPER_ID_P12="Keynod release/P12" \
     --env DEVELOPER_ID_P12_PASSWORD="Keynod release/P12 Password" \
     --file DEVELOPER_ID_PROFILE="Keynod release/Profile" \
     --file ASC_KEY_PATH="Keynod notarization/Private Key" \
     -- env ASC_API_KEY_ID=XXXXXXXXXX ASC_API_ISSUER_ID=00000000-0000-0000-0000-000000000000 \
            KEYNOD_TEAM_ID=ABCDE12345 KEYNOD_BUNDLE_PREFIX=com.example.keynod \
            scripts/release.sh v0.2.0 --upload
   ```

   Read the approval before you touch the sensor: it names `scripts/release.sh` and the tag.

5. Open **Releases** on GitHub: a draft `Keynod 0.2.0` holds the DMG, its SHA-256, the install notes and the merged pull requests. Read it and publish. Published releases are immutable.

## What protects a release

- The certificate and the notarization key never leave the maintainer's Mac and secret manager; each run needs Touch ID.
- The build comes from a fresh clone of a public tag that is on `main`, not from the working copy.
- Only repository admins can create, move or delete `v*` tags (tag ruleset), and published releases are immutable.
- Each DMG has a SHA-256 next to it, and `spctl` shows it is notarized and signed with the maintainer's Developer ID.
- If the certificate or the API key is ever in doubt: revoke it at Apple first (Certificates, or Users and Access → Integrations), then make new ones. Revoking the certificate also stops already-downloaded copies from launching on Macs that check online.

## Verqod source resolution

[Verqod](https://github.com/OnurrUgur/verqod) is the open-source Swift library behind in-app updates. `scripts/verqod-source.lock.json` pins its public repository, exact commit and tree; no floating branch is accepted. From a clean Keynod checkout:

```bash
python3 scripts/resolve-verqod.py --locked
make test
```

The resolver creates a sibling `Verqod` checkout at the pinned commit and tree, verifies it is a clean standalone Git checkout, and refuses to change an existing mismatched or dirty directory. For work on both projects, `make project` accepts an editable sibling, but that is not a reproducible release build.

Verqod is compiled on the Mac that signs releases, so the commit and tree pin is what protects a release from an unreviewed change. To move to a newer Verqod version, read the full diff first, then update the commit and tree in the lock file in a pull request of its own.

## In-app updates

**Not switched on yet.** There is no `verqod.json` in this repository, so every published Keynod is updated by hand from the DMG. The code is in the app and does nothing without a configuration sealed in its signature.

Verqod does the work: its tool adds the helper, writes the archive and signs the feed, and its library checks, installs and restores. Keynod adds only what the vault needs, in `Keynod/KeynodUpdateController.swift` and `Keynod/UpdateGuard.swift`: the vault and the `keynod` command must be healthy, everything is saved and read back first, a new version must read the existing keys and vault before it may start, and the vault can be opened when an update was not finished.

### Switch it on once

1. **Keys.** `verqod keygen` twice. The root key stays offline; the release key signs everyday releases. Keep both in a secret manager that asks for Touch ID, never in this repository, in CI or in a plain file.
2. **Helper profile.** Register the identifier `<prefix>.verqod.helper` and make a Developer ID provisioning profile for it. Store it with the other signing files; the script gets it as `DEVELOPER_ID_HELPER_PROFILE`.
3. **A host for the feed.** Two small signed files at a stable HTTPS address that never redirects, on another host than the archives.
4. **`verqod.json`.** `verqod init` writes it. Set `helperIdentifier` to `<prefix>.verqod.helper` and `assetPrefix` to `Keynod-`. It holds only public values. Commit it in a pull request of its own.

These values are sealed into every copy that people install, and installed copies refuse a release that changes them. The first release with `verqod.json` still has to be downloaded by hand.

### The update feed

After the GitHub release is published, so that the archive is really there:

```bash
verqod authorize --product <prefix>.app --root-key <file> --release-public-key <base64> --feed feed   # at most every 90 days
verqod sign build/release/Keynod-<version>.aar --release-key <file> --feed feed
```

Upload `authorization.json` and `manifest.json` together, then run `verqod status --plan verqod.json`, which reads the published files as the app does. Keep the feed's `history` folder safe and never edit it: it decides the next numbers. A manifest lasts at most 30 days; `verqod renew` signs it again without the archive. When it has ended, installed copies simply find no update.

### Before the first release with updates

Test with a signed build and a separate bundle identifier: first setup, an update that keeps a synthetic vault entry, a version that refuses to start, an interrupted update, and **Open Vault…** during recovery.
