<p align="center"><img src="assets/icon.png" width="128" alt="Şerit icon"></p>

<h1 align="center">Şerit</h1>
<p align="center">A Touch Bar that stays put.</p>
<p align="center"><a href="https://github.com/AlparslanSemiz/Serit/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/AlparslanSemiz/Serit/build.yml?style=flat&label=build" alt="build"></a> <a href="https://github.com/AlparslanSemiz/Serit/releases/latest"><img src="https://img.shields.io/github/v/release/AlparslanSemiz/Serit?style=flat&color=555" alt="release"></a> <img src="https://img.shields.io/badge/macOS-13%2B-555?style=flat" alt="macOS 13+"> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-555?style=flat" alt="MIT license"></a></p>
<p align="center"><b>Install:</b> <code>brew install alparslansemiz/tap/serit</code> · <a href="#install">other ways</a></p>

<p align="center"><img src="assets/touchbar.png" alt="Şerit on the Touch Bar: main strip, volume panel and the extra controls" width="100%"></p>

Şerit (Turkish for "strip") replaces the Touch Bar on Intel and Apple Silicon MacBook Pros with something useful: your open apps, what's playing, volume, brightness, a screenshot key, the weather, battery and the time. It was written because Pock kept leaving the Touch Bar blank.

## Install

With Homebrew:

```sh
brew install alparslansemiz/tap/serit
brew services start serit
```

Or with one line, without Homebrew:

```sh
curl -fsSL https://raw.githubusercontent.com/AlparslanSemiz/Serit/main/install.sh | zsh
```

Both build Şerit from source on your Mac, so they need Apple's Command Line Tools. Homebrew keeps the app in its own folder and `brew services` starts it at login; the one-line script installs it to `~/Applications` and sets up the login item itself. Then turn on **Şerit** under System Settings → Privacy & Security → **Accessibility**, and optionally **Location Services** for local weather.

## What's on the strip

- **Dock.** Your open apps with a dot for running and a highlight for the active one, plus notification badges. Tap to switch, tap the front app to hide it. Pinned Dock apps can be shown too.
- **Claude Code.** While Claude Code runs in a terminal, a small pixel crab shows what it is doing: the conversation's title on top and, under it, thinking, which tool it is running (and for how long), that it stopped to ask you for a permission or an answer, or that it is your turn. The crab snaps its claws while Claude works and sits still when it waits for you. With several sessions open there is a dot for each; the box walks through them by itself, one every six seconds, and you can swipe across it to go to the next or the previous one. Press and hold for all sessions side by side; tap one to go to it. When a turn finishes or Claude stops to ask you something, that session comes up and the box brightens for a few seconds. Tap it to go to the terminal tab that session runs in (Terminal and iTerm; other terminals just come forward). The box is one fixed size, so nothing next to it moves whatever it says. It reads the files Claude Code already writes to `~/.claude`, so there are no hooks to install; it hides when no session is open or changed in the last 20 minutes.
- **Now playing.** Shows exactly what is playing right now, with its artwork, from any app or browser tab, dimmed while paused. A long title scrolls slowly instead of being cut off. Play/pause and next work with any player, because they send real media keys. When nothing is playing or paused anywhere, the play and next keys step aside and the Dock gets the room. When the Dock can't show all its icons, the title steps aside too and only the artwork and the keys stay.
- **Volume and brightness.** Hold the key and a slider opens right over the controls, like Pock, without moving anything else on the strip. The knob follows your finger one to one, and the slider folds back into the keys shortly after you lift. A quick tap opens the full slider with − and + steps and the exact percentage, which closes by itself after a few seconds. The keys show the level at a glance: more speaker waves as it gets louder, and a sun and keyboard-light icon that grow as they get brighter.
- **Screenshot.** Opens the same toolbar as ⇧⌘5.
- **Weather, battery, next event, clock.** Weather for where you are (city level, Open-Meteo, no API key), the battery percentage inside the battery icon, and the time. Tap the weather for the next seven hours, with the chance of rain; the place name there opens the Weather app. Ten minutes before a calendar event starts, a countdown ("5 dk · Standup") takes the place of the weather and the clock, so nothing on the bar has to move for it.
- **Keys for the app in front.** Back, forward, reload and new tab when a browser is in front. Run, stop, terminal and command palette in VS Code, Cursor and Windsurf. Off by default (turn it on in Settings); the keys only show while every Dock icon still fits.
- **‹ More.** Previous track, mute, volume, brightness and keyboard backlight sliders, Mission Control, screenshot, display sleep and lock screen. It slides in over the strip, and › in the same spot as ‹ slides it back.

## Why it doesn't go blank

macOS quietly takes the Touch Bar back when you switch apps, wake the Mac, unlock the screen, change Spaces, or when `TouchBarServer` restarts. Şerit listens for all of these and puts itself back. It also works in every Touch Bar mode: when macOS is set to show the full Control Strip there is no app area, so Şerit uses the full width instead.

It doesn't lose pieces either. macOS drops Touch Bar items without a word once they add up to more than the bar, which used to leave the strip half empty and pushed to the left. Şerit is one fixed-width piece: when space runs short the Dock scrolls, the song title scrolls or steps aside, the app keys go, and nothing disappears.

## Settings

Click the strip icon in the menu bar → **Settings…** to turn each part on or off, show pinned Dock apps, or set a fallback city for the weather.

## How it works

Showing your own Touch Bar outside your app needs private API (`NSTouchBar presentSystemModalTouchBar:placement:systemTrayItemIdentifier:`, `DFRFoundation`, `DisplayServices`, `MediaRemote`). Şerit looks all of them up at runtime through the Objective-C runtime and `dlsym` and links none of them, so a missing symbol turns one feature off instead of crashing the app.

Popovers don't open inside a system-wide Touch Bar, so the sliders and extra controls are panels that slide in over the main strip.

macOS only tells Apple-signed programs what is playing. Şerit therefore loads a tiny helper library (`helper/nowplaying.m`) into the system's own `/usr/bin/perl`, which streams the answer back as JSON lines. If that ever stops working, Şerit falls back to asking Spotify, Music and browser tabs over AppleScript.

## Log

`~/Library/Logs/serit.log` (with Homebrew: `$(brew --prefix)/var/log/serit.log`) records every bar rebuild, a line whenever the layout changes (the width of each part and the space left), what is playing, and helper restarts. It trims itself to its last 512 KB once it passes 2 MB. When something on the strip looks wrong, that is the first place to look.

## Self-test

```sh
~/Applications/Şerit.app/Contents/MacOS/Serit --selftest              # script install
"$(brew --prefix serit)/Serit.app/Contents/MacOS/Serit" --selftest    # Homebrew install
```

Runs every action behind the buttons (volume, brightness, keyboard backlight, Dock open/hide, badges, battery, weather, now playing), checks the result and puts everything back.

## Uninstall

If you installed with Homebrew:

```sh
brew services stop serit
brew uninstall serit
```

If you installed with the script:

```sh
launchctl bootout gui/$(id -u)/local.$(whoami).serit
rm -rf ~/Applications/Şerit.app ~/Library/LaunchAgents/local.$(whoami).serit.plist ~/.local/src/Serit
```

## Status

Released as v1.3.0. It targets Touch Bar MacBook Pros only. It relies on private macOS APIs, so a macOS update can break parts of it; each feature turns itself off instead of crashing.

## License

MIT
