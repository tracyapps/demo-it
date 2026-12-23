# Branding (themes): plan, not built

Owner idea (2026-12-19): a saved set of looks for a demo — text styles, colours, fonts — that can grow to title and end screens, caption styles and presets, like Keynote themes. To be designed together with the owner's panel cleanup, not added before it.

## What a brand holds (first cut)

- Text styles by role: Title, Subtitle, Caption, Callout. Each is a `TextStyle` (font, weight, size, colour, line height, letter spacing, shadow, backdrop).
- Colours: a few named swatches (primary, accent, background, text) that styles refer to, so changing one recolours everything.
- Input overlay look (`InputStyle`) and presenter look (`PresenterStyle`).
- Later: scenes, such as an intro card, an end card and a lower third, each a saved arrangement of text, image and background that takes the brand's styles.

## Where it lives

- A brand is a file (`.demoitbrand`, JSON) in Application Support, so brands can be shared. A project stores which brand it uses and keeps its own copy of the values, so moving a project never changes how it looks.
- Built-in presets ship read-only. "Duplicate to edit" makes one of your own.

## Open questions for the owner

1. Do text items follow the brand live (change Title, and every Title changes), or get stamped at insert? Keynote does live with per-item overrides.
2. Is one brand per project enough, or does a project need several?
3. Which panels do brand controls go in? This waits on the UI pass.
4. Do scenes go on the main row as generated clips, or on overlay rows?

## Smallest first step, once designed

Named text styles with a style picker in the Text inspector, saved in the project, with "Save as Brand…" and "Apply Brand…". Model changes only: `TextItem.styleName` plus `Edit.brand`.
