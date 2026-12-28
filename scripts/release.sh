#!/bin/bash
# Checks a notarized demo it.app, zips it, signs the update and adds it to the update list.
#   scripts/release.sh "/path/to/demo it.app"
# It doesn't publish anything. docs/RELEASING.md has the whole process.
set -euo pipefail
app="${1:?usage: scripts/release.sh \"/path/to/demo it.app\"}"
root="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "Stopped: $1" >&2; exit 1; }
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }

[[ -d "$app" ]] || fail "there's no app at $app."
version="$(info CFBundleShortVersionString)"; build="$(info CFBundleVersion)"
notes="$root/docs/releases/$version.html"
feed="$root/website/public/appcast.xml"
[[ -f "$notes" ]] || fail "write the release notes first, in docs/releases/$version.html."
# The site's security rules block styles written inside the page.
! grep -qiE "<style|style=" "$notes" || fail "take the styles out of docs/releases/$version.html and link /css/release-notes.css, as 0.1.0.html does."
last="$(sed -n 's/.*<sparkle:version>\([0-9]*\)<.*/\1/p' "$feed" | sort -n | tail -1)"
[[ -z "$last" || "$build" -gt "$last" ]] || fail "build $build isn't higher than the last release, $last. Use scripts/set-version.sh."

echo "Checking demo it $version ($build)…"
codesign --verify --deep --strict "$app" || fail "the app's signature is broken."
xcrun stapler validate -q "$app" || fail "the app isn't notarized. Make it with scripts/package.sh."
spctl --assess --type execute "$app" || fail "macOS wouldn't open this app on another Mac."
for file in "MacOS/$(info CFBundleExecutable)" Helpers/ffmpeg; do
    [[ -x "$app/Contents/$file" ]] || fail "$file is missing from the app."
    [[ "$(lipo -archs "$app/Contents/$file")" == *x86_64*arm64* || "$(lipo -archs "$app/Contents/$file")" == *arm64*x86_64* ]] || fail "$file isn't built for both Apple silicon and Intel."
done

tool="${SPARKLE_SIGN_UPDATE:-$(find "$HOME/Library/Developer/Xcode/DerivedData" -type f -path '*DemoIt*/Sparkle/bin/sign_update' -perm -111 2>/dev/null | head -1)}"
[[ -x "$tool" ]] || fail "can't find Sparkle's sign_update. Build demo it in Xcode once, then try again."
out="$root/build/releases/$version"
zip="$out/demo-it-$version.zip"
[[ ! -e "$zip" ]] || fail "$zip is already there. Move it away to make it again."
mkdir -p "$out"
# If it stops before the update list is written, the zip goes too, so the next try starts clean.
trap 'rm -f "$zip"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
signature="$("$tool" "$zip")"     # sparkle:edSignature="…" length="…". macOS may ask to use your key.
[[ "$signature" == *edSignature=* ]] || fail "the update wasn't signed."

item="    <item>
      <title>$version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(info LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://demoit.app/releases/$version.html</sparkle:releaseNotesLink>
      <enclosure url=\"https://github.com/tracyapps/demo-it/releases/download/v$version/demo-it-$version.zip\" type=\"application/octet-stream\" $signature/>
    </item>"
ITEM="$item" perl -0pi -e 's|(<title>demo it</title>\n)|$1$ENV{ITEM}\n|' "$feed"
xmllint --noout "$feed"
mkdir -p "$root/website/public/releases"
cp "$notes" "$root/website/public/releases/$version.html"
# Invitations to testers link to this version's installer.
VERSION="$version" perl -pi -e 's|(INSTALLER = .*/download/).*(\x27;)|$1v$ENV{VERSION}/demo-it-$ENV{VERSION}.dmg$2|' "$root/website/server/data/testers.js"
trap - EXIT

cat <<END
Ready: $zip
Next, in this order:
  1. On GitHub, make release v$version and attach that zip and demo-it-$version.dmg.
  2. Commit and push website. That tells the app about the update, and invitations link to the new installer.
  3. Open the previous version of demo it and choose Check for Updates.
END
