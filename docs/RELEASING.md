# Releasing Keynod

`.github/workflows/release.yml` turns a version tag into a draft GitHub Release with a signed, notarized DMG:

1. Builds `Keynod.app` (Release) signed with your **Developer ID Application** certificate, hardened runtime and a secure timestamp, with a **Developer ID provisioning profile** embedded (the Data Protection Keychain needs `keychain-access-groups`, which needs the profile).
2. Checks the signature: Developer ID for your team, hardened runtime, `application-identifier` and `keychain-access-groups` = `<TEAM>.<prefix>.app`, not debuggable, no iCloud entitlements.
3. Notarizes the app with `notarytool` and an App Store Connect API key, and staples the ticket.
4. Puts the app in `Keynod-<version>.dmg` (with an Applications link), signs, notarizes and staples the DMG, and writes `Keynod-<version>.dmg.sha256`.
5. Records a signed build provenance attestation for the DMG (`gh attestation verify` checks it), then attaches both files to a **draft** release for the tag, with install notes and GitHub's generated change list. You review and publish it.

It runs on `v*` tags on a commit that is on `main` (`v0.2.0`, `v0.2.0-beta.1`), and waits for your approval before it touches a secret. You can also run it by hand on `main` from **Actions → Release → Run workflow**: that run builds, signs and notarizes, keeps the DMG as a workflow artifact for one day, and makes no release. Use it to check the setup below.

## Why the release is Mac only

The release is built with `Keynod/KeynodMac.entitlements`: the Vault, Touch ID, the `keynod` command, Key Catcher and `keynod import` / `keynod.toml` all work. iPhone approvals, and the Claude Code hooks that go to the iPhone, don't.

CloudKit containers belong to one Apple Developer team, and the Mac app and the iPhone app pair through the same container. People build the iPhone app themselves under their own team, so its container is theirs; a Mac app signed with your team can't reach it. A release with the iCloud entitlements would pair only with an iPhone app that you sign and ship (TestFlight or the App Store).

So: download the DMG for the Mac features; build both apps from source (README → Install, then iPhone Face ID Approvals) for iPhone approvals. If an official iPhone app ships one day, switch the workflow to `Keynod/Keynod.entitlements`, set `KEYNOD_ICLOUD_CONTAINER`, enable iCloud with that container on the App ID, and make a new Developer ID profile.

A Keynod someone built with their own team keeps its secrets in that team's keychain group, which the release can't read. Moving over: **Export Vault…** in the old build, quit it, rename `~/Library/Application Support/Keynod` to `Keynod-old`, install the release, **Import Vault…**. The draft release notes say this.

## One-time setup

You need the Account Holder role in a paid Apple Developer Program membership (only it can create Developer ID certificates), and the GitHub CLI (`gh auth login`) or the repository's **Settings** pages.

Use your own values below: `ABCDE12345` is your Team ID, `com.example.keynod` your bundle prefix. The app's bundle id is `<prefix>.app`; use the prefix of the Keynod you build today so the App ID already exists.

### 0. Your GitHub account

Whoever controls your GitHub account can start a signed release, so treat the account as the signing key: two-factor authentication with a passkey or security key, no long-lived personal access tokens with write access, and review **Settings → Applications** and **SSH keys** for anything you don't use.

### 1. The `release` environment (required)

**Settings → Environments → New environment** → `release`.

- **Required reviewers** → yourself, and leave **Prevent self-review** off (you're the one approving your own release). Every release run then waits for your click before it can read a secret. This is the protection that matters: a tag push runs the workflow file from the tagged commit, so checks inside the file can't stop someone who can push a tag and edit the file; only the approval can.
- **Allow administrators to bypass configured protection rules** → off.
- **Deployment branches and tags → Selected branches and tags**: a tag rule `v*` and a branch rule `main` (for runs by hand).

Put everything below in this environment, not in repository-wide secrets: then only approved release runs from `v*` tags or `main` can read them.

### 1b. Protect release tags and releases (required)

- **Settings → Rules → Rulesets → New tag ruleset** → name `release tags`, enforcement **Active**, target pattern `v*`, rules **Restrict creations**, **Restrict updates**, **Restrict deletions**; bypass list: **Repository admin** only. Then only you can create, move or delete a release tag.
- **Settings → General → Releases → Enable release immutability** → on. A published release's files and tag can't be changed afterwards.

### 2. Variables

```bash
gh variable set KEYNOD_TEAM_ID --env release --repo OnurrUgur/keynod --body ABCDE12345
gh variable set KEYNOD_BUNDLE_PREFIX --env release --repo OnurrUgur/keynod --body com.example.keynod
```

### 3. Developer ID Application certificate: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`

1. Xcode → **Settings → Accounts** → your team → **Manage Certificates…** → **+** → **Developer ID Application**. (Already have one? Use it.)
2. Keychain Access → **login → My Certificates** → right-click **Developer ID Application: … (ABCDE12345)** (with its private key under it) → **Export…** → `.p12`, with a long random password.
3. Store both, then delete the file:

```bash
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --env release --repo OnurrUgur/keynod
gh secret set DEVELOPER_ID_P12_PASSWORD --env release --repo OnurrUgur/keynod   # paste the password when asked
rm DeveloperID.p12
```

### 4. Developer ID provisioning profile: `DEVELOPER_ID_PROFILE_BASE64`

1. developer.apple.com → **Certificates, IDs & Profiles → Profiles** → **+** → under **Distribution**, **Developer ID** → **Mac** → App ID `com.example.keynod.app` → the certificate from step 3 → name it `Keynod Developer ID` → **Generate** → **Download**.
2. Store it:

```bash
base64 -i Keynod_Developer_ID.provisionprofile | gh secret set DEVELOPER_ID_PROFILE_BASE64 --env release --repo OnurrUgur/keynod
```

The profile expires with the certificate. When you renew the certificate, make a new profile and update both secrets.

### 5. App Store Connect API key: `ASC_API_KEY_P8_BASE64`, `ASC_API_KEY_ID`, `ASC_API_ISSUER_ID`

1. App Store Connect → **Users and Access → Integrations → App Store Connect API** → **Team Keys** → **+** → name `Keynod notarization`, access **Developer** → **Generate**. Developer is the lowest role that can notarize, but a team key still reaches the whole team (all its apps, at that role), so make this key for the release workflow only, never reuse it elsewhere, and revoke it in the same screen if you ever suspect it leaked.
2. **Download API Key** (`AuthKey_<KEYID>.p8`; Apple lets you download it once). Note the **Key ID** in the list and the **Issuer ID** above it.
3. Store them, then delete the file:

```bash
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set ASC_API_KEY_P8_BASE64 --env release --repo OnurrUgur/keynod
gh secret set ASC_API_KEY_ID --env release --repo OnurrUgur/keynod --body XXXXXXXXXX
gh secret set ASC_API_ISSUER_ID --env release --repo OnurrUgur/keynod --body 00000000-0000-0000-0000-000000000000
rm AuthKey_XXXXXXXXXX.p8
```

### 6. Check it

**Actions → Release → Run workflow** on `main`. The first step names any variable or secret that's missing; later steps say which one is wrong (a certificate for another team, a development profile instead of Developer ID, a rejected API key). A green run leaves `Keynod-<version>` under the run's **Artifacts**: open that DMG on a Mac and Keynod should start without a Gatekeeper warning.

## Making a release

1. Set `CFBundleShortVersionString` for both targets in `project.yml` to the new version and merge it. The workflow refuses a tag that doesn't match.
2. Tag `main` and push the tag:

   ```bash
   git switch main && git pull
   git tag v0.2.0 && git push origin v0.2.0
   ```

3. When the run finishes, open **Releases**: a draft `Keynod 0.2.0` holds the DMG, its SHA-256, install notes and the merged pull requests. Edit the notes and publish.

Re-running the workflow for a tag replaces the files on its draft. Once a release is published, its files are never replaced: make a new tag.

## How the secrets are kept

- The workflow runs on tags and by hand only, never on pull requests, so a pull request can't read the secrets.
- They live in the `release` environment, limited to `v*` tags and `main`, and a run can read them only after you approve it.
- Only repository admins can create, move or delete `v*` tags, the tagged commit must be on `main`, and published releases are immutable.
- Nothing is downloaded or generated (`brew install xcodegen`) after the certificate is imported.
- Each DMG carries a GitHub build provenance attestation, so users can check where it was built, not only that it's intact.
- The job that signs has a read-only `GITHUB_TOKEN`. Only the publish job can write to the repository, and it never sees the secrets.
- The certificate goes into a temporary keychain with a random password; it, the profile and the API key are deleted at the end of the job (the runner is thrown away too).
- Every action is pinned by commit SHA, as in `ci.yml`.
