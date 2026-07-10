# Changelog

All notable changes to this project are noted here. The format is loosely based on
Keep a Changelog, and the project aims to follow semantic versioning.

## [Unreleased]

### Fixed
- Secondary screen could still get stuck on the fill color when the wallpaper snapshot predated the current monitor setup (for example, captured while the laptop was undocked). Any non-empty snapshot used to count as "a way back", so new desktops were lit without their wallpaper ever being saved, and restore then had nothing to put back on them. Now the wallpaper read is keyed by desktop index (so a desktop whose picture reads empty can no longer shift or shrink the list), reads are merged into the snapshot instead of replacing it, a screen is only lit when the snapshot covers every current desktop, and restore falls back to another desktop's picture for any desktop left showing a fill it has no entry for — which also heals screens already stuck from before the fix. A persisted `fillApplied` flag ensures the fill is taken down after a reload even when the wallpaper read cannot see it.
- Secondary screen could get stuck on the fill color. If the AppleScript wallpaper read briefly returned nothing (during display sleep, lock, or a hiccup), the empty result was saved as the snapshot, leaving nothing to restore. Now an empty or failed read is treated as a failure and never overwrites a good snapshot, an empty snapshot is never persisted, and a screen is never lit unless there is a valid snapshot to restore it from.

### Changed
- New monitors now light up automatically. Screen selection stores your opt-outs (and opt-ins) instead of a fixed list of screens, so any secondary display is lit by default — including one the app has never seen — and the main display stays off unless you tick it. Existing settings files migrate automatically; a secondary screen you had previously unticked will need unticking once more.
- Renamed the internal `whiteDisplays` setting to `fillDisplays` and the menu wording from "Auto-white during meetings" / "White these screens" to "Auto fill light during meetings" / "Fill these screens", since the light is tinted now. Old settings files still load.
- Menu bar icon is now a monochrome template bulb (white in a dark menu bar, dark in a light one) instead of an emoji. Three states: outline (on and waiting), filled (camera live), slashed (paused). Falls back to the emoji icons if the image can't be built.

### Added
- "Cover the whole screen (stronger light)" mode: lights the screen with a full screen overlay above windows, dock, and menu bar instead of the wallpaper, reusing the slider panel's preview overlay. Clicks pass through, and the wallpaper is never touched while it is on.
- Presets submenu in the menu bar for one-click warmth and brightness combos, editable in the `CONFIG` block.
- Keyboard shortcut to open the slider panel (default ⌘⌥L), configurable or removable in the `CONFIG` block.
- A `CONFIG` block at the top of `init.lua` for default warmth, default brightness, and the slider ranges. The slider panel reads its min and max from here.
- `CONTRIBUTING.md`, a pull request template, and this changelog.

### Removed
- Two unused path variables, so the file stays lint clean.

## [0.1.0]

### Added
- Auto fill light on the chosen screens while the camera is in use (Zoom, Teams, Google Meet, including in a browser).
- Wallpaper is saved before lighting and restored when the camera turns off.
- Menu bar control to pause the feature and pick which displays get lit.
- Slider panel for warmth and brightness with a smooth live preview.
- Settings persist and the script starts on login.
