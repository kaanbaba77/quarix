# Releasing Quarix

Quarix is distributed as a download (a `.dmg`), not through the Mac App Store: the App Store requires apps to run
sandboxed, and indexing the disk, listing other apps' windows, reading processes' ports and pasting into other apps
are all things a sandboxed app can't do.

For other people's Macs to open it without warnings, every release must be **signed with a Developer ID** and
**notarized** by Apple. `scripts/release.sh` does all of it; you set up the account once.

## Preview releases on GitHub (no Apple account needed)

Until there's a Developer ID, releases are titled **(preview)** but published as normal GitHub releases (not
pre-releases, which GitHub hides from "latest release"). People open the app once via
System Settings › Privacy & Security › **Open Anyway** (the generated notes explain it), or build it themselves.

First publish, from a fresh repository so the old history (with personal test data) stays private:

```bash
git archive --format=tar HEAD | (mkdir ../quarix-public && tar -x -C ../quarix-public)
cd ../quarix-public && git init -b main && git add -A && git commit -m "First public release"
gh repo create kaanbaba77/quarix --public --source . --push
```

Then each release:

```bash
UPDATE_REPO=kaanbaba77/quarix SUPPORT_URL=https://github.com/sponsors/kaanbaba77 scripts/release.sh 1.0.0
git tag v1.0.0 && git push --tags
gh release create v1.0.0 dist/Quarix-1.0.0.dmg --title "Quarix 1.0.0 (preview)" --notes-file dist/release-notes-1.0.0.md
```

The app's identifier is `io.github.kaanbaba77.quarix` (in `Resources/Info.plist`). Never change it after the first
release: macOS ties permissions and settings to it.
For the Sponsor button, enable GitHub Sponsors on your account (github.com/sponsors) — `.github/FUNDING.yml` points there.

## One-time setup for signed releases (about 30 minutes, mostly waiting for Apple)

1. **Join the Apple Developer Program** ($99/year) at developer.apple.com/programs. Enrollment can take a day or two.
2. **Create a Developer ID certificate.** In Xcode: Settings › Accounts › add your Apple Account › Manage Certificates ›
   **+** › *Developer ID Application*. It lands in your keychain; check with:
   ```bash
   security find-identity -v -p codesigning
   ```
3. **Let the script talk to Apple's notary service.** Create an app-specific password at account.apple.com
   (Sign-In and Security › App-Specific Passwords), then store it in your keychain under the name the script uses:
   ```bash
   xcrun notarytool store-credentials quarix-notary --apple-id "you@example.com" --team-id "TEAMID1234"
   ```
   (Your Team ID is the 10 characters in brackets after your name in the certificate.)
The name (Quarix) and identifier are already set, and the repository is the one from the preview releases.

## Every release

```bash
UPDATE_REPO=kaanbaba77/quarix SUPPORT_URL=https://github.com/sponsors/kaanbaba77 scripts/release.sh 1.0.0
```

It builds one app for Intel and Apple Silicon, signs it with the hardened runtime, packs `dist/Quarix-1.0.0.dmg`,
sends it to Apple, waits for approval (usually 1–5 minutes), staples the approval to the DMG and checks that
Gatekeeper accepts it. Then:

1. Try the DMG on another Mac (or another user account): open it, drag to Applications, launch, run Setup.
2. Publish:
   ```bash
   git tag v1.0.0 && git push --tags
   gh release create v1.0.0 dist/Quarix-1.0.0.dmg --title "Quarix 1.0.0" --notes "What's new…"
   ```

Version numbers: `1.0.0`, then `1.0.1` for fixes, `1.1.0` for features. The build number is set automatically.

Without a certificate the script still works and makes a **PREVIEW** DMG (ad-hoc signed, not notarized). Use it to
test the packaging; don't publish it, since macOS blocks it on other Macs.

## Updates

Release builds made with `UPDATE_REPO` look at that repository's latest GitHub release once a day (and from
⚡︎ menu › Check for Updates). When there's a newer version, the menu shows *Download Update*, which downloads the DMG;
users drag the new version over the old one. Nothing else is sent anywhere, and users can turn the check off with
`"checkForUpdates": false` in Settings.

## Before going public

- The git history contains early versions of files with personal test data (since cleaned up). If you publish the
  source, consider starting the public repository from a fresh commit of the current tree rather than pushing this history.
- Choose a license (e.g. MIT) if you open-source it, and add a short privacy note: everything (index, clipboard history)
  stays on the Mac; the only network request is the optional update check.
- Tested so far on macOS 27 (Apple Silicon, and the Intel build under Rosetta). The app says it supports macOS 14+;
  try it on 14 or 15 before promising that, or raise `LSMinimumSystemVersion`.
