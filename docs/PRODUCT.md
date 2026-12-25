# Product brief

## The workflow that started it

The first EXP [design] feature video opened with “hey designers, stop duplicating your designs just to design for light and dark mode… here’s a better way.” Recording the vertical display in QuickTime worked well. Editing the screen recording took several steps. The owner split and resized parts in TikTok, published the edit privately to get a usable download, then brought that video back into TikTok as the Green Screen background. The final recording added the presenter, captions, text, and graphics there.

The first outcome for **demo it** is a clean local export for the screen-only part of this workflow. Hard cuts and instant punch-ins suit the owner’s editing style. The reusable product idea is to make capture and precise edits quick enough to use any time someone needs to show how software works. Quick tutorials, internal walkthroughs, and bug demonstrations are opportunities to validate after the first workflow.

## Recording

| Need | Expected behavior |
| --- | --- |
| Capture controls | A visible bar with Start, Stop, Pause, Resume, elapsed recorded time, and the active preset. Remember the display, region and position, dimensions, and relevant settings. |
| Framing | Preview-only platform guides show where navigation, buttons, captions, or presenter placement may obscure content. Keep guide placements editable as layouts change. |
| Clip break | A button and shortcut mark a boundary during continuous recording. The resulting pieces are immediately available as distinct clips. |
| Pause and resume | Pausing ends the current clip and leaves room to change the setup. Resuming starts a new clip within the same recording session. Playback excludes the pause. |
| Pointer and keyboard | Optional pointer position, click, right-click, and shortcut events live alongside the source media as editable data. The owner can choose the appearance later. Capture controls and guide windows stay outside the recorded picture. |
| Camera | Record your camera with the screen as a presenter overlay that stays in step with its clip (circle or rounded inset, or full frame with the background removed), or record a talking-head take from the editor. |
| Effects | Per-clip filters (adjust, looks, blur, sharpen, vignette), blur regions to hide private details, and background removal (person, subject, or green/blue screen) so a presenter can sit over the screen recording. |
| Narration | Record narration over the edit from the playhead (Add Clip ▾ › Record Narration…), with mute, pause and new clip from the capture bar; detach a clip's sound to move it on its own. |
| Sound | Pick a microphone (or none) in the capture bar, with a level meter; optionally record system audio. Both go into the clip file as separate tracks. In the editor each clip has volume, mute and fades, shown as a waveform on the Audio track. The mic is its own button beside the capture bar: its icon fills with the level, a click mutes (⌥⌘M), and a small note warns if the mic is very quiet or clipping. Settings has Audio (choose, meter, 5-second test) and Video (choose and preview the camera) panes. |

## Editing

| Need | Expected behavior |
| --- | --- |
| Clip view | Uniform thumbnail cards display each clip’s duration and support quick reordering even when clips have very different lengths. |
| Timeline | A zoomable time ruler and addable tracks. Keyboard shortcuts switch between Split and Move. Clip edges can be dragged for fine trims and extensions, with precise keyboard alternatives. |
| Ripple | Edge trims and extensions move affected downstream clips and overlays across tracks by default. Deleting a cut can leave the gap in place for deliberate placement. Double-click a gap to select it and delete it to collapse affected tracks together. |
| Clip position | Resize a recording and move it around the video, in the preview or by number, so a wide recording can be framed for a vertical video. The first click selects, then a drag moves it. To pan, cut the clip and place each piece. Where a clip doesn’t cover the video, the project’s background shows: a color or a blurred copy of the clip. |
| Zoom | A resizable effect range on its own track can span video cuts. Select the range to pan and adjust the framing, or draw a box over the detail. Show the output crop as it changes, using uniform scale and keeping the drawn region in view as source bounds permit. Allow instant cuts and adjustable entry and exit transitions. Return to full framing at the end. |
| Freeze | Insert a hold at a chosen frame and drag to set its duration. Nudge the source frame precisely and support the requested option to use a short range of frames. Insertion and resizing ripple all affected tracks as a unit. On the timeline the hold wraps the video track in a taller block, shows its true duration, and adds a minimum-width grip beyond its time-scaled width. That extra display width consumes no time during scrubbing, playback, or export. |
| Cursor and click overlays | Show recorded events on editable tracks. Selecting a click opens its style, emphasis, size, position, visibility, and duration controls. Provide distinct left- and right-click styling, with a choice of cursor and highlight treatments. |
| Keyboard overlays | Show separate, individually editable events. Change which labels appear, how long they appear, their style and size, their on-screen position, and when they appear. Events follow their source moments through moves, trims, splits, and ripple by default. Offer a pin-to-timeline override for intentional exceptions. |

## Export and finish

The first preset is a silent vertical H.264 MP4 at 1080 × 1920 and 30 fps. Try it in the installed TikTok Green Screen picker and Instagram workflow. Treat safe areas as device- and layout-dependent. Keep the preview guide out of the file. The first workflow leaves presenter video, final captions, and social publishing in TikTok.

## Decisions to test with the owner

- What should a short multi-frame freeze do in the real workflow? Try a one-frame hold first and compare repeating a short sequence with a slower presentation of the same sequence.
- Which shortcuts are useful to show and which should be excluded? Start with explicitly enabled shortcut display and keep typed text out of capture.
- Do other demos need landscape presets or a distributable build without the installed FFmpeg dependency? Prioritize based on the next real demos.
