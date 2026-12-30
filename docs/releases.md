# Releases and updates

There is no public release yet. This is how one is made.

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

## Public release

You need a *Developer ID Application* certificate, a `notarytool` profile, a static web host and your own
Sparkle key.

1. Set `FEED_URL`, `DOWNLOAD_BASE` and `SPARKLE_PUBLIC_KEY` in `release.conf`. While the domain is a
   placeholder, the app does not look for updates.
2. Raise `VERSION` in `bin/mcp_server.py` and write the entry in `CHANGELOG.md`. Its first section becomes
   the release notes.
3. Run:

   ```bash
   SIGN_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=profile tools/release.sh
   ```

   It runs the engine tests, builds, signs, notarizes, and writes `dist/web/` with the landing page, the
   DMG and a signed `appcast.xml`.
4. Upload `dist/web/` as it is. Keep the old versions in `download/`.

`tools/release.sh --test` makes a DMG for testing. The script refuses to make a public one without a
domain, a certificate and a notarization profile.

Sparkle compares the number of commits (`git rev-list --count HEAD`), so each release must come from a
later commit than the previous one.

**Never commit the private Sparkle key.** If it is lost, installed apps cannot accept new updates.

If you publish a fork, use your own name, bundle identifier, feed and key.
