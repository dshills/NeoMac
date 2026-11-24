# Release setup

What has to exist, once, on the machine that builds releases of NeoMac. Nothing here
is done by the build, and none of it can be done by anyone but the project's owner:
it concerns an Apple Developer account, a signing key and where updates are hosted.

Until these are in place, `scripts/release.sh` stops at its first line, and NeoMac has
no update checking (NeoMac ▸ Check for Updates… is disabled).

## 1. Developer ID certificate (SPEC.md DIST-2)

1. In the Apple Developer account, create a **Developer ID Application** certificate
   and install it in the login Keychain.
2. Find its name:

   ```bash
   security find-identity -v -p codesigning
   ```

   It looks like `Developer ID Application: Your Name (TEAMID)`. That whole string is
   `NEOMAC_SIGN_IDENTITY`.

## 2. Notarization credentials (DIST-2)

1. Create an app-specific password for the Apple ID at appleid.apple.com.
2. Store it as a `notarytool` Keychain profile. The password is typed at the prompt,
   not put on the command line:

   ```bash
   xcrun notarytool store-credentials neomac-notary --apple-id YOU@example.com --team-id TEAMID
   ```

   The profile's name, `neomac-notary` here, is `NEOMAC_NOTARY_PROFILE`.

## 3. Bundle identifier

The app's identifier is `com.dshills.neomac` (`project.yml`). It is in the signature,
in the notarization record and in where the app keeps its settings, so it has to be
settled before the first release. Changing it later makes the app a different app to
macOS.

## 4. Updates: the appcast address and the signing key (DIST-4)

Not yet wired into the app: Sparkle is added once these exist.

1. Decide the HTTPS address the appcast will be served from, for example
   `https://example.com/neomac/appcast.xml`. It becomes `SUFeedURL`.
2. Create the update signing key with Sparkle's `generate_keys`. It puts the private
   EdDSA key in the login Keychain and prints the public key, which becomes
   `SUPublicEDKey` and is the only part that is ever committed.
3. Back the private key up once: `generate_keys -x <file>` writes it to a file. Put
   that file straight into a password manager and delete it from the disk. It must
   never be committed, never be written inside this repository's directory, and never
   be passed on a command line.
4. On a new machine, restore it with `generate_keys -f <file>` from that backup, then
   delete the file again.

## 5. Building a release

```bash
NEOMAC_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NEOMAC_NOTARY_PROFILE=neomac-notary scripts/release.sh
```

The script fetches the official Neovim release afresh and checks it, runs every test,
builds, checks that the bundled Neovim is that release byte for byte, signs inside
out with the hardened runtime, notarizes and staples the app and then the disk image,
and verifies the result. The disk image is left in `dist/`.

`scripts/release.sh` has not been run yet. Expect to adjust it on the first real run.

## When Neovim is updated

1. Change `NVIM_VERSION` and `NVIM_SHA256` in `scripts/fetch-nvim.sh`.
2. `scripts/collect-licenses.sh`, and commit what changes under
   `App/NeoMac/Resources/Licenses`. The components and their sources are read from
   that Neovim version's own dependency list, and each source is checked against the
   checksum the list gives.
3. `scripts/license-inventory.sh` must pass.
