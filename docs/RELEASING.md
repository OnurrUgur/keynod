# Releasing Keynod

A release is built and signed on the maintainer's Mac by [`scripts/release.sh`](../scripts/release.sh), not in GitHub Actions. The Developer ID certificate and the notarization key are never stored in GitHub or CI: they sit in a secret manager that asks for Touch ID each time, and exist on disk only while the script runs.

**Why not sign in CI?** Signing in GitHub Actions puts an exportable certificate in GitHub secrets. Whoever controls the maintainer's GitHub session or token (including any tool or AI agent on that machine using `gh`) could tag a commit, approve the run and copy the certificate, then sign anything as the maintainer. Keeping the certificate behind Touch ID means every signature needs the maintainer in person, the same rule Keynod applies to your secrets.

## What the script does

`scripts/release.sh <tag> [--upload]`:

1. Refuses unless the tag is on GitHub and on `main`, and `project.yml`'s `CFBundleShortVersionString` matches it.
2. Clones exactly that tag from GitHub into a private temporary folder, so local changes and ignored files can't get into the build, and generates the Xcode project there (before any secret is loaded).
3. Loads the Developer ID certificate into a temporary keychain with a random password, and the Developer ID profile into Xcode's profile folder, for this run only.
4. Archives and exports `Keynod.app` (Release, Developer ID, hardened runtime, secure timestamp), then checks the signature: Developer ID for the team, `application-identifier` and `keychain-access-groups` = `<TEAM>.<prefix>.app`, not debuggable, no iCloud entitlements.
5. Notarizes and staples the app, builds `Keynod-<version>.dmg` (with an Applications link), signs, notarizes and staples it, and checks both with `spctl`.
6. Writes the DMG, its SHA-256 and the Homebrew cask for it (`keynod.rb`, from [`packaging/keynod.rb.in`](../packaging/keynod.rb.in)) to `build/release/`, and prints the cask. With `--upload`, attaches the first two to a **draft** GitHub release for the tag (notes from [`release-notes.md`](release-notes.md) plus GitHub's change list). It never publishes.
7. On exit, success or not, removes the temporary keychain, the profile it added, and the clone, and restores the keychain search list.

## Why the release is Mac only

The release is built with `Keynod/KeynodMac.entitlements`: the Vault, Touch ID, the `keynod` command, Key Catcher and `keynod import` / `keynod.toml` all work. iPhone approvals, and the Claude Code hooks that go to the iPhone, don't.

CloudKit containers belong to one Apple Developer team, and the Mac app and the iPhone app pair through the same container. People build the iPhone app themselves under their own team, so its container is theirs; a Mac app signed with the maintainer's team can't reach it. A release with the iCloud entitlements would pair only with an iPhone app the maintainer signs and ships (TestFlight or the App Store).

So: download the DMG for the Mac features; build both apps from source (README → Install, then iPhone Face ID Approvals) for iPhone approvals. If an official iPhone app ships one day, switch the script to `Keynod/Keynod.entitlements`, set `KEYNOD_ICLOUD_CONTAINER`, enable iCloud with that container on the App ID, and make a new Developer ID profile.

A Keynod someone built with their own team keeps its secrets in that team's keychain group, which the release can't read. Moving over: **Export Vault…** in the old build, quit it, rename `~/Library/Application Support/Keynod` to `Keynod-old`, install the release, **Import Vault…**. The release notes say this.

## One-time setup

You need the Account Holder role in a paid Apple Developer Program membership (only it can create Developer ID certificates), Xcode, XcodeGen, `jq` and the GitHub CLI.

1. **App ID:** `<prefix>.app` (for example `dev.keynod.app`) on developer.apple.com → Identifiers.
2. **Developer ID Application certificate:** developer.apple.com → Certificates → **+** → Developer ID Application, from a CSR whose private key you generate yourself. Pack key and certificate into a `.p12` with a long random password.
3. **Developer ID profile:** Profiles → **+** → Distribution → Developer ID → Mac → the App ID → the certificate.
4. **App Store Connect API key for notarization:** App Store Connect → Users and Access → Integrations → Team Keys → **+**, access **Developer** (the lowest role that can notarize), used for nothing else.
5. Store the `.p12`, its password, the profile and the `.p8` in a secret manager that asks for Touch ID per use (Keynod itself, or another), then delete every other copy. Don't put them in GitHub secrets, CI, or plain files.
6. **Homebrew tap:** a public repository named `homebrew-keynod` with a `Casks` folder. `brew install --cask onurrugur/keynod/keynod` looks there.

## Making a release

1. Merge a pull request that sets `CFBundleShortVersionString` (and bumps `CFBundleVersion`) for both targets in `project.yml`.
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

6. Update the cask, once the release is published (before that, its download link doesn't work):

   ```bash
   cp build/release/keynod.rb "$(brew --repository onurrugur/keynod)/Casks/keynod.rb"    # after `brew tap onurrugur/keynod`
   brew style onurrugur/keynod && brew audit --cask --online onurrugur/keynod/keynod
   ```

   Then commit and push it in the tap, and check it with `brew update && brew upgrade --cask keynod`.

## What protects a release

- The certificate and the notarization key never leave the maintainer's Mac and secret manager; each run needs Touch ID.
- The build comes from a fresh clone of a public tag that is on `main`, not from the working copy.
- Only repository admins can create, move or delete `v*` tags (tag ruleset), and published releases are immutable.
- The Homebrew cask carries the SHA-256 of the DMG that the same run of the script made, so Homebrew refuses any other file. Whoever can push to the tap can change what `brew install` gives people, so protect it like this repository.
- Each DMG has a SHA-256 next to it, and `spctl` shows it is notarized and signed with the maintainer's Developer ID.
- If the certificate or the API key is ever in doubt: revoke it at Apple first (Certificates, or Users and Access → Integrations), then make new ones. Revoking the certificate also stops already-downloaded copies from launching on Macs that check online.
