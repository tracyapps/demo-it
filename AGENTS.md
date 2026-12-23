# Agent guide for demo it

**demo it** is a standalone native macOS screen-demo recorder and editor. The product name is lowercase with a space. The directory name is `demo-it`.

## Start here

1. Read [docs/ROADMAP.md](docs/ROADMAP.md) for the current state and next unchecked item.
2. Read [docs/PRODUCT.md](docs/PRODUCT.md) before deciding workflow or scope.
3. Read [docs/TECHNICAL-NOTES.md](docs/TECHNICAL-NOTES.md) before changing capture, timeline, compositing, or export behavior.
4. Build in Xcode: open `app/DemoIt.xcodeproj` and press ⌘R, or from the CLI run `xcodebuild -project app/DemoIt.xcodeproj -scheme "demo it" -configuration Debug build`. The project is generated from `app/project.yml` with XcodeGen; after adding or renaming Swift files, update `project.yml` and run `xcodegen` in `app/`, and add the file to the `swiftc` list in `app/build.sh`. That script is the CLI fallback: `app/build.sh --install` builds to `~/Applications`, and `app/build.sh /tmp/demo-it-build` makes a scratch build. Both paths sign with the owner's Apple Development identity under bundle id `app.expdesign.demo-it`, so Screen Recording permission persists. The app source lives in `app/`. The entry point is `app/DemoIt.swift`, the capture engine and its windows are `app/Capture.swift`, the capture bar itself is `app/CaptureBar.swift`, the colors, logo and icon art are `app/Brand.swift` (each color has one job, listed at the top; take colors from there, not from literals), and the editor is `app/Editor.swift` (state), `app/EditorViews.swift` and `app/Timeline.swift`, with `app/Settings.swift` (keymap, Settings), `app/Welcome.swift`, `app/FontChooser.swift`, `app/Compositor.swift` (the Core Image compositor that draws the preview, main row and overlay clips), `app/Effects.swift` (clip effects and background removal, their inspector, and the export bake), `app/Camera.swift` (camera recording, the presenter bubble and defaults), `app/Transcript.swift` (on-device transcription, transcript sidecars, words in edit time, the cross-track ripple cut and restore), `app/TranscriptView.swift` (the Transcript panel and its word text view), `app/Captions.swift` (the Captions track's model, style, SRT/WebVTT, inspector and export options), `app/CaptionStyles.swift` (caption presets, word timing, the per-frame caption look and its drawing, the preset gallery), `app/Steps.swift` (steps: order, screenshots, suggestions and their actions), `app/StepsView.swift` (the Steps view), `app/TutorialPage.swift` (the tutorial page's HTML and CSS, live preview, checks and export), and `app/Panel.swift` (the standard panel, section header, resizable divider, and the `NumberField`/`TimecodeField` that every number uses: ↑/↓ one unit, ⇧ ten).

The initial reference scenario comes from EXP [design]. The code and build are self-contained and should work after this folder moves. The EXP source footage is optional verification media and can be supplied by the owner.

The website (demoit.app) lives in `website/`: plain HTML and SCSS, no JavaScript. Read [website/README.md](website/README.md) before changing it. A push to `main` publishes it. `_design/` holds the owner's source artwork, including `render-icon.sh`, and is not in Git.

## Working expectations

- Keep the quick path from recording to editable clips to an exported background easy to find. Treat broader demo use cases as candidates until the owner prioritizes them.
- Preserve source media. Model edits and event metadata explicitly so they can be previewed, adjusted, and undone. Use “source” in UI and docs.
- Design drag interactions with keyboard equivalents and VoiceOver labels, values, and actions. Follow system appearance, contrast, and motion preferences. Verify accessibility behavior against current platform guidance and report the interactions you exercised.
- Collect only the capture data needed for enabled features. Give the user control over input event capture, and keep typed text out of the keyboard overlay model.
- Use actual footage to verify frame timing, aspect ratio, and export. Distinguish build, renderer, interactive macOS, and phone verification. Keep fixture media and generated builds outside the project folder.
- Update the newest-first progress log in `docs/ROADMAP.md` after each work session. Record owner decisions, verified behavior, and the next specific action.
