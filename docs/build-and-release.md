# Build and release

The app uses SwiftPM and Apple's frameworks, with Sparkle as its only external
dependency. `bash maintain.sh` runs SwiftLint with fixes and `swift test`; pass
`--release` (or `GATE_RELEASE=1`) to also build the signed `.app` bundle.
Install SwiftLint with `brew install swiftlint` first.

## Signing and notarization

`create-app.sh` signs with the team's Developer ID Application identity when
the keychain has it (hardened runtime, the camera entitlement in
`WatchMeSleep.entitlements`, and with `RELEASE=1` a secure timestamp); without
it the bundle is signed ad hoc and camera access re-prompts after every
rebuild. `RELEASE=1 ./create-app.sh && ./notarize.sh` notarizes, staples, and
writes the release zip.

`./create-app.sh` produces `Watch Me Sleep Dev.app`, with `Dev`
in both bundle name fields and the separate
`com.wiltodelta.watchmesleep.dev` identifier. This distinguishes it from the
release in Privacy & Security, Login Items, and other macOS app lists.
`RELEASE=1` produces **Watch Me Sleep.app** with the release
identifier. CI branch builds use `./notarize.sh --zip-only` to package the Dev
bundle under the existing versioned zip filename; this mode does not notarize
or publish it.

## Release process

A pushed annotated `vX.Y.Z` tag runs `.github/workflows/build.yml`: lint and
tests, a temporary keychain with the Developer ID identity and the notarytool
profile, `RELEASE=1 ./create-app.sh`, `./notarize.sh`, then the Sparkle
`appcast.xml` (this release only, EdDSA-signed, with the tag body embedded as
Markdown release notes), and the GitHub Release with the zip, the appcast, the
tag's first line as its title and its body as the notes, followed by install
instructions that only the GitHub page shows. CI refuses a
lightweight tag, one without a body, and one that is not `vX.Y.Z` or not above
every earlier tag: Sparkle offers only a higher version, so a lower number
never reaches anybody on the newer release (3.6.1 after 3.7, fixed by 3.7.1).

The repository secrets it reads are `DEVELOPER_ID_P12_BASE64`,
`DEVELOPER_ID_P12_PASSWORD`, `NOTARY_KEY_P8_BASE64`, `NOTARY_KEY_ID`,
`NOTARY_ISSUER_ID`, and `SPARKLE_PRIVATE_KEY`. Only tag builds read them;
GitHub never passes them to pull requests from forks, and branch builds stay
ad hoc. Their source is the 1Password item "Apple Developer ID: Victor
Kuznetsov (K2GT9Q4S6U)" (Private vault), which also holds the restore commands
and the Sparkle key; the Developer ID certificate expires on 2031-09-17.

## Homebrew

Before the first automated bump, publish
[`Casks/watch-me-sleep.rb`](https://github.com/wiltodelta/homebrew-tap/blob/main/Casks/watch-me-sleep.rb)
and add a dedicated write-enabled SSH deploy key to that tap. Store its private
half as the `HOMEBREW_TAP_DEPLOY_KEY` Actions secret in this app's repository.

After the tag build publishes the release, the `homebrew` job updates the
cask's version and SHA-256 using the notarized ZIP from that build. The cask
derives the download URL from the version. Sparkle handles in-app updates.

If the job fails, check the key and the tap, then rerun the failed job on
the same workflow run. It skips an identical cask or a newer version.

## Sparkle

`Updater` (the same file as translate-like-me's and rota's) runs `SPUStandardUpdaterController`
with gentle reminders. `create-app.sh` copies `Sparkle.framework` into
`Contents/Frameworks`, adds the `@executable_path/../Frameworks` rpath, removes
its XPC services (they exist for sandboxed apps), ships its MIT license, and
signs `Autoupdate`, `Updater.app`, the framework and the app in that order. One
EdDSA key serves every app of the team; `SUPublicEDKey` in `create-app.sh` is
its public half, and `SURequireSignedFeed` makes the app reject a feed that is
not signed with it.

## App name and existing installations

The app is now named **Watch Me Sleep**. New downloads contain
`Watch Me Sleep.app`; release archives use `Watch-Me-Sleep-vX.Y.Z-macOS.zip`.
The release bundle identifier, update feed and signing keys stay the same.
Sparkle 2.10 matches a renamed incoming bundle by its identifier
(`Autoupdate/SUInstaller.m`), so an existing installation can receive it.
The bundled Sparkle uses the host's existing installation path, so updating
an older installation can leave the old `.app` folder name on disk even
though the new name appears inside the app.

## Bundle identifier

`com.wiltodelta.watchmesleep` is registered as an explicit App ID for team
K2GT9Q4S6U. Keep it: the Camera grant, the settings and the login item are
keyed to it.

## Verify a release

```bash
gh release download vX.Y.Z -p "*.zip" -D /tmp/asset-check && \
  ditto -x -k /tmp/asset-check/*.zip /tmp/asset-check/app && \
  spctl -a -vv "/tmp/asset-check/app/Watch Me Sleep.app" && \
  xcrun stapler validate "/tmp/asset-check/app/Watch Me Sleep.app"
```

Compare the cask's version with the tag without its leading `v` and its
`sha256` with `shasum -a 256 /tmp/asset-check/*.zip`.
