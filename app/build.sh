#!/bin/bash
# Builds demo it.
#   app/build.sh --install     builds to ~/Applications/demo it test.app (recommended)
#   app/build.sh /some/folder  builds to /some/folder/demo it test.app
# Like Xcode's Debug build, it's a testing build with its own ID, permissions and settings, beside the released app.
# Signs with your first "Apple Development" identity so Screen Recording permission survives rebuilds.
# Set DEMOIT_SIGN to choose another identity, or DEMOIT_SIGN=- for ad hoc signing.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
target="${1:?Provide an output directory, or --install for ~/Applications}"
if [[ "$target" == "--install" ]]; then output="$HOME/Applications"; else output="$target"; fi
bundle="$output/demo it test.app"
# Build a fresh bundle beside the old one, then swap it in. Rewriting an installed app in place can leave
# macOS's privacy service checking a cached copy of the old code, so Screen Recording appears denied.
stage="$output/.demo it test.app.building"
cache="${TMPDIR:-/tmp}/demo-it-module-cache"

identity="${DEMOIT_SIGN:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')"
fi
if [[ -z "$identity" ]]; then
    identity="-"
    echo "warning: no Apple Development identity found, so signing ad hoc." >&2
    echo "         macOS may ask for Screen Recording permission again after every build." >&2
fi

rm -rf "$stage"
mkdir -p "$stage/Contents/MacOS"
xcrun swiftc -swift-version 5 -parse-as-library -O -module-cache-path "$cache" \
    "$here/DemoIt.swift" "$here/Brand.swift" "$here/Capture.swift" "$here/ScreenRecorder.swift" "$here/CaptureBar.swift" "$here/Editor.swift" "$here/EditorViews.swift" "$here/Timeline.swift" "$here/Settings.swift" "$here/Welcome.swift" "$here/FontChooser.swift" "$here/Panel.swift" "$here/Compositor.swift" "$here/Setup.swift" "$here/Audio.swift" "$here/MediaSettings.swift" "$here/Effects.swift" "$here/Camera.swift" "$here/Transcript.swift" "$here/TranscriptView.swift" "$here/Captions.swift" "$here/CaptionStyles.swift" "$here/Steps.swift" "$here/StepsView.swift" "$here/TutorialPage.swift" "$here/Updater.swift" "$here/Feedback.swift" "$here/VideoShape.swift" "$here/ProjectCopy.swift" "$here/ClipPlacement.swift" "$here/ClipStage.swift" "$here/OverlayPicking.swift" "$here/Cuts.swift" "$here/Together.swift" "$here/ExportProgress.swift" -o "$stage/Contents/MacOS/DemoIt"
# Asset catalog: app icon, accent colour, and the rotate cursors.
mkdir -p "$stage/Contents/Resources"
cp "$here/Fonts/"*.ttf "$stage/Contents/Resources/"
xcrun actool "$here/Assets.xcassets" --compile "$stage/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --accent-color AccentColor \
    --output-partial-info-plist "${TMPDIR:-/tmp}/demo-it-assets.plist" > /dev/null
# The same Info.plist Xcode uses, with its build-setting placeholders filled in.
sed -e 's/$(EXECUTABLE_NAME)/DemoIt/' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/app.expdesign.demo-it.debug/' \
    -e 's/$(PRODUCT_NAME)/demo it test/' -e 's/$(PROJECT_HANDLER_RANK)/Alternate/' \
    -e 's/$(MARKETING_VERSION)/0.1.1/' -e 's/$(CURRENT_PROJECT_VERSION)/2/' -e 's/$(MACOSX_DEPLOYMENT_TARGET)/26.0/' \
    "$here/Info.plist" > "$stage/Contents/Info.plist"
cp -R "$here/Licenses" "$stage/Contents/Resources/"
if [[ -x "$here/ffmpeg/bin/ffmpeg" ]]; then
    mkdir -p "$stage/Contents/Helpers"
    cp "$here/ffmpeg/bin/ffmpeg" "$stage/Contents/Helpers/ffmpeg"
    codesign --force --options runtime --sign "$identity" "$stage/Contents/Helpers/ffmpeg"
else
    echo "warning: app/ffmpeg/bin/ffmpeg is missing, so this build exports with Homebrew's FFmpeg. Run app/ffmpeg/build.sh." >&2
fi
codesign --force --sign "$identity" --entitlements "$here/DemoIt.entitlements" "$stage"
rm -rf "$bundle"
mv "$stage" "$bundle"
echo "signed with: $identity" >&2
printf '%s\n' "$bundle"
