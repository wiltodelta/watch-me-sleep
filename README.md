# Watch Me Sleep

**Let your Mac fall asleep when you do.**

A sleep timer for the Mac menu bar that can also notice when you've nodded off.
Set a time yourself, or let the night watch step in at bedtime once you stop
touching your Mac. The volume fades out, and the Mac goes to sleep.

The camera is optional and off until you turn it on. It checks for closed eyes,
and the images never leave your Mac.

```bash
brew install --cask wiltodelta/tap/watch-me-sleep
```

[**Download the ZIP**](https://github.com/wiltodelta/watch-me-sleep/releases/latest)
 · free and open source · macOS 15+ · Apple silicon
 · [Website](https://wiltodelta.com/projects/watch-me-sleep/)
 · by [Victor Kuznetsov](https://wiltodelta.com/)

[![Build](https://github.com/wiltodelta/watch-me-sleep/actions/workflows/build.yml/badge.svg)](https://github.com/wiltodelta/watch-me-sleep/actions/workflows/build.yml)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/manual-timer-dark.png">
    <img src="screenshots/manual-timer.png" alt="Menu bar panel with night watch status, Watch Now for a Nap, timer presets and Start Timer" width="360">
  </picture>
</p>

## How it works

### Let the night watch decide

Choose your bedtime, then watch as usual. The night watch is on from **9 PM to
8 AM** unless you change it, and **Watch Now for a Nap** starts it at any other
time.

| You've stopped using the Mac and... | What happens |
| --- | --- |
| a film is on, and the camera sees closed eyes | The Mac sleeps in five minutes |
| a film is on, and your eyes are open | It keeps playing, and the camera looks again later |
| a film is on, and you don't use the camera | After two hours without input, it asks whether you're still watching and sleeps if nobody answers |
| only a podcast or white noise is playing | Your choice: stop it once you're asleep, or keep it playing with the screen off |
| nothing is playing | The Mac sleeps after 35 minutes without input |
| another app is still working, such as a long export | Only the display turns off, and the work goes on |

Still awake? Touch the mouse or keyboard and the night watch cancels its timer.

### Or choose a time yourself

Set a timer for **15 minutes to 12 hours**, or pick one of eight presets.
The countdown appears in the menu bar. Open the panel to add **5, 15, 30 or
60 minutes**, or stop the timer.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/active-manual-timer-dark.png">
    <img src="screenshots/active-manual-timer.png" alt="Running two-hour timer with a progress ring, time extensions and Stop Timer" width="360">
  </picture>
</p>

### One minute before sleep

A small countdown appears on every display, even over full-screen video, while
the volume fades out. If you're still watching, move the mouse: a timer you set
yourself waits another **30 minutes**. The volume comes back when the
Mac or its display wakes.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/sleep-warning-dark.png">
    <img src="screenshots/sleep-warning.png" alt="Final-minute warning: Going to sleep in 58 s, with +30m and Sleep Now buttons" width="344">
  </picture>
</p>

## Why I built it

I have a bad habit of falling asleep to TV shows on my laptop. The show keeps
playing, and my wife ends up having to turn it off for me.

I couldn't find a Mac sleep timer that worked the way I wanted. Maybe I just
missed the right one. So I built a small menu bar app.

I want to sleep better, without leaving my wife to take care of the laptop
after I've fallen asleep.

## Camera and privacy

**Camera images stay on your Mac. Nothing is recorded or uploaded.**
Frames are analyzed locally with Apple's Vision and Core Image frameworks.
There are no accounts, analytics or telemetry. The app's network traffic is
its Sparkle update check.

Automatic checks run only during bedtime or an active nap, and only while
something is playing and you haven't touched the Mac for five minutes. The
night watch never asks for camera permission during the night.

Detection isn't perfect. A completed check that finds no sign you're awake
also starts the five-minute timer, including in darkness or with your face
hidden. The camera looks once more in the final minute, and open eyes or any
input cancel it. The [eye-detection notes](docs/eye-detection.md) explain the
method, measurements and limitations.

## Get started

1. Install with the Homebrew command above, or unzip the
   [latest release](https://github.com/wiltodelta/watch-me-sleep/releases/latest)
   and move **Watch Me Sleep.app** to **Applications**.
2. Open it and click the moon in the menu bar. Pick a duration and click
   **Start Timer**. No permissions needed.
3. For the night watch, open **Settings…** and choose your bedtime. Turn on
   **Use the camera** if you want closed-eye checks, then use **Camera preview >
   Show** to check the view from where you usually watch.
4. Turn on **Launch at login** to have the app ready each night.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/settings-dark.png">
    <img src="screenshots/settings.png" alt="Settings for bedtime, optional camera use, audio behavior, launch at login and updates" width="540">
  </picture>
</p>

Requires **macOS 15 or later** and **Apple silicon**. Intel Macs are not
supported. Releases are signed with a Developer ID and notarized by Apple.
The app checks for updates daily and installs one when you choose to; you can
turn the checks off in Settings.

## Help

See the [user guide](docs/usage.md) for the exact night watch timing, Settings,
updates, troubleshooting and uninstalling. If the menu bar icon is hidden, open
the app again from Finder or Spotlight to reach Settings.

To investigate an unexpected night watch decision, enable the optional
[diagnostics journal](docs/diagnostics.md). It records signals and decisions
without camera images.

## Build from source

Use full **Xcode 26 or later** on **macOS 26 or later**.

```bash
git clone https://github.com/wiltodelta/watch-me-sleep.git
cd watch-me-sleep
./create-app.sh
open "Watch Me Sleep Dev.app"
```

[Build and release](docs/build-and-release.md) covers the checks, signing and
packaging, [UI architecture](docs/ui-architecture.md) the native panel and
windows, and the [screenshot recipe](docs/screenshots.md) the pictures above.

## License

[Apache License 2.0](LICENSE).

Made by [Victor Kuznetsov](https://wiltodelta.com/).
