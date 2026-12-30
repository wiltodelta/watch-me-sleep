# README screenshots

Run `./capture-screenshots.sh` inside a separate, unlocked macOS VM. It builds and
signs `Watch Me Sleep Dev.app`, then captures the idle panel,
running timer, Settings and the final-minute warning in light and dark appearances. Use `light` or `dark`
as an argument to regenerate one appearance. The terminal needs Accessibility and Screen
Recording access inside the guest. The host remains usable. The script refuses
a physical Mac by default; `--host` as the first argument is reserved for
explicitly agreed host diagnostics.

These guest conditions change the result:

- The guest clock must be between 8 AM and 9 PM, outside the pinned bedtime;
  otherwise the idle-state check stops the script. Changing the guest's time
  zone is enough.
- Keyboard navigation must be off (`defaults write -g AppleKeyboardUIMode -int 0`),
  or the first button carries a focus ring.
- The main display must be 2x. Check the images are 800 and 1080 px wide,
  and 688 px for the warning, which sits 12 points from the screen edge.
- A fresh guest asks to let its Cua service record the screen and control System
  Events. Allow both first, or the first AppleScript step times out (-1712).

Run the script from a path without symbolic links (`/private/tmp`, not `/tmp`).

The script refuses to run if a development copy is already open. The installed
release can remain open: it has a separate bundle identifier. The screenshot
session pins bedtime to 9 PM through 8 AM, a two-hour manual timer, English
labels and camera use off. It suppresses the first-run sound-choice prompt.
`-Screenshot.appearance light|dark` sets the development app's appearance
explicitly for capture; the release build ignores it. These are emulated
app appearances, not changes to the system theme.

`scripts/screenshot-helper.swift` checks that the session is unlocked before
input, verifies launch arguments against the kernel's argv, and captures the
actual windows with ScreenCaptureKit. Only the target window and an opaque
backdrop enter the composite, so other apps cannot leak into the image.
Captures are sRGB PNGs at the display's backing scale, with a margin of up to
20 points.
The camera stays off; no personal camera footage needs to be blurred.

On exit, including failure, the script terminates its own app and backdrop
processes, disarms the timer, restores the development defaults and removes
its temporary files. A theme's four output files are replaced only after all
four states were captured successfully.

| State | Light | Dark |
|---|---|---|
| Choose a timer or start a nap | `screenshots/manual-timer.png` | `screenshots/manual-timer-dark.png` |
| Running timer | `screenshots/active-manual-timer.png` | `screenshots/active-manual-timer-dark.png` |
| Settings | `screenshots/settings.png` | `screenshots/settings-dark.png` |
| Final-minute warning | `screenshots/sleep-warning.png` | `screenshots/sleep-warning-dark.png` |

The README uses `<picture>` sources to select the matching appearance. Keep
both sets and the capture recipe together when updating the interface. Inspect
every image before using it: file names alone do not verify the visible state.

## Social preview

`assets/social-preview.png` is the 1280 x 640 card GitHub shows when the
repository is shared, built from the dark panel and warning captures in the
owner's shared repository style. GitHub has no API for it: after changing the
file, upload it under the repository's Settings > General > Social preview.
