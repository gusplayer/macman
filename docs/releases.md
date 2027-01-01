# Releases and updates

How a version is built and published. Until there is an Apple Developer ID, the downloads are pre-releases.

## Local build

```bash
app/build.sh                # self-contained app, copied to ~/Applications
app/build.sh --dev          # uses the engine from this folder
app/build.sh --no-install   # only builds app/build/Macman.app
```

The result runs on Apple Silicon and Intel. The first build downloads Python and Sparkle to `vendor/`.

macOS links permissions to the signature. If you have an "Apple Development" certificate, the script uses
it and permissions survive a rebuild. Without one the signature is ad-hoc, and macOS may ask again after
each build. `MC_LOCAL_SIGN` selects another certificate.

A copy built like this never looks for updates.

## Publish a version

From a clone of the public repository, on the commit to publish:

1. Raise `VERSION` in `bin/mcp_server.py` and give it a section in `CHANGELOG.md` (`## 1.3.0 (date)`): those are the
   release notes that people see. Commit.
2. Build it. Nothing leaves your Mac yet:

   ```bash
   SIGN_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=profile tools/release.sh
   tools/release.sh --unsigned      # without a Developer ID
   tests/app/smoke.sh               # it opens
   tests/app/update.sh              # and an old copy updates to a new one
   ```

3. Publish it:

   ```bash
   tools/publish.sh          # checks, and says what it would do
   tools/publish.sh --yes    # main, the GitHub release, and last the landing and the update feed (branch gh-pages)
   ```

Without a Developer ID the app is always signed ad-hoc: a development certificate would publish its owner's name inside
it. macOS blocks the first download until the user picks *Open Anyway* in System Settings. Updates do not need that again,
but macOS may ask for the app's permissions once more, because an ad-hoc signature changes with each version.

`tools/release.sh --test` makes a DMG with this Mac's signature, to try the installation. Do not publish it.

## The landing and the installer

`site/` is the landing: one page, and `install.sh`, the line that people paste in Terminal. `tools/release.sh` writes the version, the address
and the SHA-256 of the DMG in both, so the installer only accepts that file. macOS blocks what a browser downloads; `curl` does not mark its
downloads, so an app installed this way opens without *Open Anyway*. `tests/web_install.sh` tries it without the network.

## How updates work

[Sparkle](https://sparkle-project.org) reads `appcast.xml`, a static file in GitHub Pages (`FEED_URL` in `release.conf`), once
a day. The feed, the notes and the download must be signed with the key whose public half is in `release.conf`, and that is
checked before the download is opened. `tests/app/update.sh` tries it with the real app and a key of its own: a good update,
one signed with another key, a feed without a signature and a download that was changed.

Sparkle compares the number of commits (`git rev-list --count HEAD`), so each release must come from a
later commit than the previous one.

**Never commit the private key, and keep a copy in a password manager.** If it is lost, installed apps cannot accept new
updates.

If you publish a fork, use your own name, bundle identifier, feed and key.
