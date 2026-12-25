#!/bin/bash
# Makes the installer: builds demo it for Apple silicon and Intel, signs it, has Apple notarize it, and puts it in
# a disk image at build/releases/<version>/.
#   scripts/package.sh
# It uses the Apple account signed in to Xcode, as Distribute App › Direct Distribution does. It doesn't publish
# anything. docs/RELEASING.md has the whole process.
#   DEMOIT_ARCHIVE=/path/to.xcarchive  goes on with an archive that's already made (and maybe already sent)
#   DEMOIT_NOTARY=profile              also notarizes the disk image, with a notarytool profile
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "Stopped: $1" >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/demo-it-package.XXXXXX")"
trap 'rm -rf "$work"' EXIT

[[ -x "$root/app/ffmpeg/bin/ffmpeg" ]] || fail "run app/ffmpeg/build.sh first. It makes the FFmpeg that goes inside the app."
identity="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')"
[[ -n "$identity" ]] || fail "there's no Developer ID Application certificate in your keychain. Xcode › Settings › Accounts › Manage Certificates makes one."
version="$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' "$root/app/project.yml")"
out="$root/build/releases/$version"
dmg="$out/demo-it-$version.dmg"
[[ ! -e "$dmg" ]] || fail "$dmg is already there. Move it away to make it again."
mkdir -p "$out"

archive="${DEMOIT_ARCHIVE:-$out/demo-it-$version.xcarchive}"
if [[ ! -d "$archive" ]]; then
    echo "Building demo it $version…"
    # Its own build folder, so a copy of demo it running from Xcode isn't replaced.
    xcodebuild -quiet -project "$root/app/DemoIt.xcodeproj" -scheme "demo it" -configuration Release \
        -destination "generic/platform=macOS" -derivedDataPath "$root/build/package" -archivePath "$archive" archive \
        || fail "demo it didn't build."
fi
built="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$archive/Products/Applications/demo it.app/Contents/Info.plist")"
[[ "$built" == "$version" ]] || fail "the archive is version $built, not $version."

notarized() { xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out" > "$work/notarized.log" 2>&1; }
app="$out/demo it.app"
[[ ! -e "$app" ]] || fail "$app is already there. Move it away to make it again."
if ! notarized; then
    echo "Signing it and sending it to Apple…"
    xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$root/app/ExportOptions.plist" -exportPath "$work/export" \
        > "$work/upload.log" 2>&1 || { tail -15 "$work/upload.log" >&2; fail "it couldn't be signed or sent. If it says there's no account, sign in under Xcode › Settings › Accounts."; }
    echo "Waiting for Apple to notarize it. This usually takes a few minutes…"
    for ((i = 0; ; i++)); do
        notarized && break
        ((i < 60)) || { tail -5 "$work/notarized.log" >&2; fail "Apple hasn't finished. Run this again later with DEMOIT_ARCHIVE=\"$archive\"."; }
        sleep 20
    done
fi
codesign --verify --deep --strict "$app" || fail "the app's signature is broken."
xcrun stapler validate -q "$app" || fail "the app has no notarization ticket."

echo "Making the disk image…"
mkdir "$work/disk"
ditto "$app" "$work/disk/demo it.app"
ln -s /Applications "$work/disk/Applications"
hdiutil create -quiet -volname "demo it $version" -srcfolder "$work/disk" -fs HFS+ -format UDZO "$work/demo-it.dmg"
codesign --sign "$identity" --timestamp "$work/demo-it.dmg"
if [[ -n "${DEMOIT_NOTARY:-}" ]]; then
    xcrun notarytool submit "$work/demo-it.dmg" --keychain-profile "$DEMOIT_NOTARY" --wait
    xcrun stapler staple "$work/demo-it.dmg"
fi
mv "$work/demo-it.dmg" "$dmg"
echo "Ready: $dmg"
echo "Next: scripts/release.sh \"$app\""
