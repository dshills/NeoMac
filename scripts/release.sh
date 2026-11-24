#!/bin/bash
# Builds the release: a signed, notarized, stapled NeoMac.app inside a signed,
# notarized, stapled disk image (SPEC.md DIST-2, DIST-3, BUND-1, BUND-2, LIC-1, LIC-3).
#
# NOT YET RUN. It needs the Developer ID certificate and notarization credentials
# described in docs/release-setup.md, which only the project's owner has. The steps
# follow specs/PLAN.md, Phase 11; expect to adjust details on the first real run.
# The Sparkle appcast step is missing until Sparkle is added (it needs the appcast's
# address and the update signing key).
#
# Needs in the environment:
#   NEOMAC_SIGN_IDENTITY   e.g. "Developer ID Application: Your Name (TEAMID)"
#   NEOMAC_NOTARY_PROFILE  a notarytool Keychain profile (docs/release-setup.md)
#
# Output: dist/NeoMac-<version>.dmg
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${NEOMAC_SIGN_IDENTITY:?set NEOMAC_SIGN_IDENTITY to the Developer ID Application identity}"
: "${NEOMAC_NOTARY_PROFILE:?set NEOMAC_NOTARY_PROFILE to a notarytool Keychain profile}"
case "$NEOMAC_SIGN_IDENTITY" in
  "Developer ID Application:"*) ;;
  *) echo "error: NEOMAC_SIGN_IDENTITY is not a Developer ID Application identity" >&2; exit 1 ;;
esac
security find-identity -v -p codesigning | grep -qF "$NEOMAC_SIGN_IDENTITY" \
  || { echo "error: the identity is not in the Keychain" >&2; exit 1; }

step() { printf '\n==> %s\n' "$*"; }

DERIVED="$ROOT/DerivedData-release"
DIST="$ROOT/dist"
APP="$DERIVED/Build/Products/Release/NeoMac.app"
NVIM_VERSION="$(sed -n 's/^NVIM_VERSION="\(.*\)"$/\1/p' scripts/fetch-nvim.sh)"

step "1. Fetch the official Neovim $NVIM_VERSION, verified by checksum (LIC-3)"
# Only the official artifact ever goes into a release, never something built here.
rm -rf Vendor/nvim
scripts/fetch-nvim.sh

step "2. Tests, with none skipped"
make release-check

step "3. Clean release build; Neovim is copied in unsigned and unmodified"
rm -rf "$DERIVED" "$DIST"
mkdir -p "$DIST"
xcodegen generate --quiet
xcodebuild -project NeoMac.xcodeproj -scheme NeoMac -configuration Release \
  -derivedDataPath "$DERIVED" NEOMAC_SIGN_NVIM_IN_BUILD=NO build
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

step "4. The bundled Neovim is the fetched one, byte for byte (BUND-1)"
BUNDLED="$APP/Contents/Resources/nvim"
"$BUNDLED/bin/nvim" --version | head -1 | grep -qF "NVIM $NVIM_VERSION" \
  || { echo "error: the bundled Neovim is not $NVIM_VERSION" >&2; exit 1; }
[ -d "$BUNDLED/lib" ] && [ -d "$BUNDLED/share/nvim/runtime" ] \
  || { echo "error: lib or share/nvim/runtime is missing beside the binary" >&2; exit 1; }
sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum -a 256); }
if ! diff <(sums Vendor/nvim/bin; sums Vendor/nvim/lib; sums Vendor/nvim/share) \
          <(sums "$BUNDLED/bin"; sums "$BUNDLED/lib"; sums "$BUNDLED/share") > /dev/null; then
  echo "error: a file under the bundle's nvim/ differs from the fetched release" >&2
  exit 1
fi

step "5. Sign, inside out, with the hardened runtime (DIST-2)"
SIGN_IDENTITY="$NEOMAC_SIGN_IDENTITY" scripts/sign-nvim.sh "$BUNDLED"
codesign --force --sign "$NEOMAC_SIGN_IDENTITY" --options runtime --timestamp \
  "$APP/Contents/Resources/bin/neomac"
if [ -d "$APP/Contents/Frameworks" ]; then
  # Sparkle's helpers, once Sparkle is bundled: deepest first.
  find "$APP/Contents/Frameworks" -depth \
    \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' -o -type f -perm +111 \) -print0 \
    | xargs -0 -n 1 codesign --force --sign "$NEOMAC_SIGN_IDENTITY" --options runtime --timestamp
fi
codesign --force --sign "$NEOMAC_SIGN_IDENTITY" --options runtime --timestamp \
  --entitlements App/NeoMac/Resources/NeoMac.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

step "6. Notarize and staple the app"
ZIP="$DIST/NeoMac-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NEOMAC_NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"

step "7. The disk image, signed, notarized and stapled (DIST-3)"
DMG="$DIST/NeoMac-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/NeoMac.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "NeoMac" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
codesign --force --sign "$NEOMAC_SIGN_IDENTITY" --timestamp "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NEOMAC_NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"

step "8. Verify what will be shipped (DIST-2, BUND-2, LIC-1)"
codesign --verify --deep --strict "$APP"
spctl --assess --type execute "$APP"
xcrun stapler validate "$APP"
xcrun stapler validate "$DMG"
scripts/license-inventory.sh "$APP/Contents/Resources/Licenses"
scripts/fetch-test-fixtures.sh
scripts/verify-bundled-nvim.sh "$BUNDLED"

# No private key material anywhere in the repository (PLAN.md Phase 11).
if git grep -l "PRIVATE KEY" -- . > /dev/null 2>&1; then
  echo "error: something in the repository looks like a private key" >&2
  exit 1
fi

step "Done: $DMG"
echo "Still to do by hand until Sparkle is added: publish the appcast entry."
