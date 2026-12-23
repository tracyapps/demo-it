# demo it

**demo it** is a macOS tool for recording and editing software demonstrations. Its first workflow turns a screen recording into a clean vertical background for TikTok Green Screen. The same capture, clip, and zoom tools could support tutorials, onboarding videos, release walkthroughs, and bug reproductions. Those are candidate uses for the standalone app.

## Try the prototype

You need macOS 26, Xcode 26, and Homebrew FFmpeg for export.

**In Xcode (recommended).** Open `app/DemoIt.xcodeproj`, choose the **demo it** scheme and **My Mac**, and press ⌘R. Signing is automatic with the owner's team. The bundle id stays `app.expdesign.demo-it`, so the Screen Recording permission carries over. If macOS asks again, turn demo it on in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen it.

The project is generated from `app/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). When you add or rename Swift files, run `xcodegen` in `app/`, or add the files in Xcode and mirror them in `project.yml`. Then add them to the file list in `app/build.sh` too.

**From the command line (fallback).** Run this from the project root.

```sh
app/build.sh --install
open ~/Applications/"demo it.app"
```

The script signs with your Apple Development certificate when you have one, so macOS keeps the Screen Recording permission between builds. Without one it signs ad hoc and may ask again after each build. `app/build.sh /some/folder` builds somewhere else. Export looks for FFmpeg in the standard Apple Silicon and Intel Homebrew locations.

The app is not sandboxed yet: capture, global shortcuts, writing to `~/Movies` and running FFmpeg all need work before it can be. Sandboxing is a task for the release work.

1. Record the demo in QuickTime on a vertical display. Leave a short beat on either side of the action.
2. In **demo it**, choose **Import Video**. Scrub and use **Split at Playhead** (⌘B). Use the clip thumbnails and durations to move clips earlier or later, remove them, or trim to the playhead.
3. Arrange and trim the clips, then add zooms. Use **Mark In** and **Mark Out** to set the span, then draw a box around the detail or choose **Center 2×**. The zoom cuts in and out and can span multiple clips. The optional safe-area guide is approximate and appears only in the preview.
4. Use **Save** (⌘S) to keep the edit as a `.demoit` project file; double-click it in Finder to reopen it. Projects reference source files by absolute path, so leave the source media in place. Older `.json` edits still open. **Export MP4** renders a silent 1080 × 1920 H.264 file at 30 fps, with text drawn in.
5. Transfer the file to Photos and try it as the Green Screen video background. The existing TikTok workflow handles narration, captions, and graphics from there. Phone import remains an open verification item.

## Website

demoit.app lives in [website/](website/README.md). Pushing to `main` publishes it.

## Project docs

- [AGENTS.md](AGENTS.md) gives the next agent its starting point and working expectations.
- [PRODUCT.md](docs/PRODUCT.md) describes the original workflow and requested behavior.
- [TECHNICAL-NOTES.md](docs/TECHNICAL-NOTES.md) records the implementation, constraints, and evidence.
- [ROADMAP.md](docs/ROADMAP.md) tracks the next slices and handoff.
