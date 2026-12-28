# Releasing demo it

Updates work the same way as EXP [design]. The app reads the list at demoit.app/appcast.xml, downloads the new version from GitHub Releases, and installs it only if it was signed with the owner's Sparkle key. That key is in the owner's Keychain and is the same one EXP uses, so one backup covers both.

## Once on each Mac

Run `app/ffmpeg/build.sh`. It makes the copy of FFmpeg that goes inside the app. Xcode can't build demo it without it.

Optional, so Apple notarizes the disk image as well as the app inside it. Make an app-specific password at [account.apple.com](https://account.apple.com), then run this and paste it when asked:

```sh
xcrun notarytool store-credentials DEMOIT-NOTARY --team-id 65LD7TZAL3 --apple-id "your Apple Account email"
```

After that, use `DEMOIT_NOTARY=DEMOIT-NOTARY scripts/package.sh`.

## Each release

1. Set the version: `scripts/set-version.sh 0.2 2`. The second number is the build, and it has to go up every time.
2. Write what's new in `docs/releases/0.2.html`. People see it in the update window, so keep it short, and give it a heading, a `lang` and a title. Start from a copy of the last one: it links `/css/release-notes.css`, because the site blocks styles written inside a page.
3. Run `scripts/package.sh`. It builds, signs and notarizes the app through the Apple account in Xcode, then makes the installer, `build/releases/0.2/demo-it-0.2.dmg`, with the app beside it. It takes a few minutes. Doing it by hand in Xcode (**Product › Archive**, **Distribute App › Direct Distribution**, then export) gives the same app.
4. Run `scripts/release.sh "build/releases/0.2/demo it.app"`. It checks the app, zips it, signs the update and adds it to the update list. macOS asks to use your Sparkle key the first time: enter your Mac's password and choose **Always Allow**. It doesn't publish anything.
5. On GitHub, make a release named `v0.2` and attach the zip and the installer. Updates use the zip; new people use the installer. Invitations link to the 0.1.0 installer, which updates itself; to send people straight to the new one, change `INSTALLER` in `website/server/data/testers.js`.
6. Commit and push. The website publishes the new update list.
7. Open the previous version and choose **demo it › Check for Updates**.

Keep that order. If the list goes out before the zip is on GitHub, people are offered an update that won't download.

## Good to know

- demo it asks on its second launch before it checks for updates by itself. Check for Updates always works.
- It doesn't check while recording.
- Testing builds (Xcode's Debug, and `app/build.sh`) are **demo it test**, with their own ID, permissions and settings. Check for Updates is dimmed in them, so they never replace themselves with a release.
- Before each release, open the capture bar in a Release build with two displays and Whole Screen chosen, and quit with the setup screen open. 0.1.0 failed at both, and neither showed up in testing builds.
- Before each release, export a video on a Mac without Homebrew, or rename Homebrew's `ffmpeg` for a moment. That shows the copy inside the app is the one in use.
- Both scripts stop rather than replace a file in `build/releases/`. Move the old one away to make it again.
- To make changes after an installer is built, raise the build number, even for testers. Otherwise their copy won't see the update.
