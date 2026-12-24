# Releasing demo it

Updates work the same way as EXP [design]. The app reads the list at demoit.app/appcast.xml, downloads the new version from GitHub Releases, and installs it only if it was signed with the owner's Sparkle key. That key is in the owner's Keychain and is the same one EXP uses, so one backup covers both.

## Once on each Mac

Run `app/ffmpeg/build.sh`. It makes the copy of FFmpeg that goes inside the app. Xcode can't build demo it without it.

## Each release

1. Set the version: `scripts/set-version.sh 0.2 2`. The second number is the build, and it has to go up every time.
2. Write what's new in `docs/releases/0.2.html`. People see it in the update window, so keep it short, and give it a heading, a `lang` and a title.
3. In Xcode: **Product › Archive**, then **Distribute App › Direct Distribution**. When Apple has notarized it, export the app.
4. Run `scripts/release.sh "/path/to/demo it.app"`. It checks the app, zips it, signs the update and adds it to the update list. It doesn't publish anything.
5. On GitHub, make a release named `v0.2` and attach the zip.
6. Commit and push. The website publishes the new update list.
7. Open the previous version and choose **demo it › Check for Updates**.

Keep that order. If the list goes out before the zip is on GitHub, people are offered an update that won't download.

## Good to know

- demo it asks on its second launch before it checks for updates by itself. Check for Updates always works.
- It doesn't check while recording.
- Builds from `app/build.sh` don't include Sparkle, so Check for Updates is dimmed in them.
- Before each release, export a video on a Mac without Homebrew, or rename Homebrew's `ffmpeg` for a moment. That shows the copy inside the app is the one in use.
