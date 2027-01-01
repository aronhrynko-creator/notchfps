<p align="center"><img src="docs/icon.png" width="112" alt="NotchFPS icon"></p>

<h1 align="center">NotchFPS</h1>

<p align="center">Real screen FPS, ping and charger watts, right next to the MacBook notch.<br>
English · <a href="README.ru.md">Русский</a></p>

<p align="center"><img src="docs/demo.gif" width="580" alt="The NotchFPS pill next to the notch, FPS, ping and watts updating live"></p>

<p align="center"><sub>Real captures of the running app in real time. Only the display and the notch around it are drawn.</sub></p>

## What it shows

| In the pill | Meaning |
|---|---|
| `112 FPS` | Frames the display controller really put on the screen during the last second |
| `idle` | Nothing is being drawn, so there is no honest number to show |
| `freeze 0.4 s` | The screen stood still for that long while it should have been moving |
| `24 ms` | Ping to 1.1.1.1 |
| `74 W` | Power the MacBook draws from the charger right now. Hidden on battery |
| `80%: 34 min` | Time until the battery reaches 80%. Only on Mac models with a measured charging curve |
| `? FPS` | The frame counters are not available on this Mac |

Green means 50 FPS and up, yellow 25 to 49, red below 25 or a freeze, grey idle.

The interface is in English, or in Russian if that is your macOS language.

## Why another FPS counter

An easy way to show FPS is to count the ticks of an app's own timer. An early version of NotchFPS did that and happily reported 120 while the screen was stuck. Now it reads the counters of the display controller itself:

- **New window frames** (`swap`) are used in games and animations.
- **Screen refreshes** (`scanout`) are used while the cursor moves, because macOS draws the cursor on a separate layer.
- **A static screen** is reported as `idle`, not as 0 and not as 120.

## Requirements

- A Mac with Apple Silicon. Intel Macs are not supported.
- Built for macOS 13 or later.

**Tested on one computer only:** MacBook Pro 16" M1 Pro (`MacBookPro18,1`), macOS 27.2.1, built-in display. Other models and macOS versions should work but nobody has checked them yet. If you try one, please [open an issue](../../issues) and say how it went.

## Install

1. Download `NotchFPS-1.0.1.zip` from [Releases](../../releases) and unpack it.
2. Move `NotchFPS.app` to the **Applications** folder.
3. Open it. The first time, macOS will stop it, see below.

### The macOS warning on first launch

NotchFPS is free and is not signed with a paid Apple Developer certificate, and Apple has not notarized it. macOS therefore says it cannot check the app for malicious software. That warning is correct: Apple really has not looked at this app. Continue only if you trust the source, or read the code and [build it yourself](#build-from-source).

Apple's official way to open such an app:

1. Try to open NotchFPS, then close the warning with **Done**.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Click **Open Anyway** next to NotchFPS. The button stays there for about an hour after the attempt.
4. Confirm and enter your login password.

You only do this once. Apple's guide: [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac). Do not turn Gatekeeper off for this.

## Quit and open at login

<p align="center"><img src="docs/screenshot.png" width="580" alt="The NotchFPS menu: Open at Login, Quit NotchFPS"></p>

The pill ignores the mouse so that it never blocks your clicks. The menu is in two places:

- **Open NotchFPS again** from Applications or Spotlight: the menu appears under the pill.
- **Click the speedometer icon** in the menu bar. If the menu bar is crowded, macOS may hide the icon, so use the first way.

**Open at Login** is off until you turn it on yourself. To turn it off, choose the same menu item again, or use **System Settings → General → Login Items**.

## Uninstall

1. Open the menu and turn off **Open at Login** if you had turned it on.
2. Choose **Quit NotchFPS**.
3. Move `NotchFPS.app` from Applications to the Trash.

That is everything: the app is a single file in Applications. It installs no helpers or background services and writes no settings files. If you deleted it with the login item still on, remove NotchFPS from the list in **System Settings → General → Login Items**.

## Privacy and safety

- The only network traffic is the ping to `1.1.1.1` (Cloudflare's public DNS server), every couple of seconds. If ICMP is blocked, it measures a TCP connection to port 443 of the same address.
- No analytics, no accounts, no update checks. The app collects nothing and sends nothing else.
- It does not need Screen Recording or Accessibility access and does not look at what is on your screen.
- It never asks for an administrator password and does not change macOS security settings. The password in the first-launch steps above is asked by macOS itself, not by NotchFPS.
- No third-party libraries: only Apple frameworks that ship with macOS. The code is one file, [main.swift](main.swift).
- There is no installer. Each release comes with a SHA-256 checksum; compare it with `shasum -a 256 NotchFPS-1.0.1.zip`.

## Known limits

- **Private Apple interface.** Frames are read through IOReport, which Apple does not document. A macOS update may break it. The pill then shows `? FPS`; ping and watts keep working.
- **Games and freezes** are covered by the built-in self-test with artificial data. They have not been checked in real games yet.
- **Which apps count as games:** those in the Games category, from Steam, and Roblox. In any other app the number can be too high while you move the mouse, because cursor refreshes are counted too.
- **External displays** are untested. While the built-in display is on, only that one is measured. With the lid closed, or on a desktop Mac, the busiest display is shown.
- **MacBooks without a notch** get the pill in the middle of the menu bar. This was checked only by simulation.
- **Time to 80%** works only on `MacBookPro18,1`, the model whose charging was actually measured. Elsewhere it stays hidden rather than guess.

## Build from source

You need only Apple's free Command Line Tools, not Xcode:

```sh
xcode-select --install   # once
zsh build.sh   # builds build/NotchFPS.app and runs the self-test
zsh build.sh --zip   # also packs dist/NotchFPS-<version>.zip
```

Useful while developing:

```sh
# Print every measurement
NOTCHFPS_LOG=1 build/NotchFPS.app/Contents/MacOS/NotchFPS

# See what another Mac would show: no-notch, no-sensor, no-counters, other-model
NOTCHFPS_SIMULATE=no-notch,other-model build/NotchFPS.app/Contents/MacOS/NotchFPS

# Try the other language
build/NotchFPS.app/Contents/MacOS/NotchFPS -AppleLanguages "(ru)"
```

### Add a charging curve for your Mac

Run the app with `NOTCHFPS_LOG=1` while charging from about 20% to 80% and attach the log to an issue. It contains the battery percentage, current and capacity, watts, FPS and ping, and nothing about you. The curves live in `ChargeTime.curves` in [main.swift](main.swift).

## License

[MIT](LICENSE)
