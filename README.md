# Presenter

A small macOS menu bar app for presenting. It shows only the windows you choose on the external display, borderless and fullscreen, while your laptop screen stays private.

- **Follows the frontmost app.** Switch to an app that has a rule and its front window goes up on the big screen. Switch to any other app and the big screen doesn't change.
- **Hides browser chrome.** For browsers it shows only the web page, without tabs or the address bar.
- **Hard cuts.** Switching windows cuts straight from one to the next, with no flicker in between.
- **Fits the shape.** Optionally resizes the window on your laptop so it matches the external screen's aspect ratio.

## Requirements

macOS 14 or later, plus the Xcode Command Line Tools (`xcode-select --install`).

## Build

```sh
./build.sh            # build Presenter.app
./build.sh install    # build, copy to /Applications, and launch
```

On first launch, a window explains the two permissions Presenter needs, **Screen Recording** and **Accessibility**, and lets you grant them one at a time.

> Ad-hoc-signed builds count as a new app to macOS each time, so the permission prompts come back after every rebuild. To keep the permissions, build with your own identity: `SIGN_IDENTITY="Apple Development: …" ./build.sh install`

## Usage

**Menu bar extra** (right side), for presenting:

- **Hide Screen** / **Show Screen**: black out the external display, and bring it back. <kbd>⌃⌥⌘.</kbd> works from anywhere.
- **Present Window**: show any on-screen window right away, or go back to following the rules.
- **Mirror on Laptop**: a small preview of the external display, bottom left on the laptop screen. Drag it anywhere, double-click it to hide or show the screen. While nothing is showing or Hide Screen is on, it shows that screen's icon instead.

The icon shows what the external display is doing:

| Icon                | Meaning                                        |
| ------------------- | ---------------------------------------------- |
| App icon            | That app's window is on the external display   |
| Red crossed-out TV  | Hide Screen is on                              |
| Grey crossed-out TV | Nothing is showing (no display, no window yet) |

**App menu** (left side, while Presenter is frontmost), for config:

- **Presented Apps** (<kbd>⌘,</kbd>): add and remove apps, and choose how each one is cropped. Search by name or bundle ID, and switch **Open Windows** to **All** to see every window and running app. **Apply** takes effect right away. **Config File** opens or reloads the JSON file.
- **Display**: choose which external screen to present on.
- **Fit Windows to Display Shape**.

The **Config Apps** menu next to it brings one of the configured apps to the front.

## Config

The config file is `~/Library/Application Support/Presenter/config.json`. Presenter creates it on first launch, and you can open it from **Presented Apps ▸ Config File**.

```json
{
  "rules": [
    { "bundleID": "com.apple.Safari", "crop": "web" },
    { "bundleID": "com.apple.iWork.Keynote", "crop": "none" },
    { "bundleID": "com.example.App", "crop": "top", "top": 28 }
  ],
  "fitWindows": true,
  "fps": 60
}
```

| `crop`   | Effect                                     |
| -------- | ------------------------------------------ |
| `"web"`  | Show only the web page area (for browsers) |
| `"top"`  | Cut `top` points off the top of the window |
| `"none"` | Show the whole window                      |

To find an app's bundle ID, run `osascript -e 'id of app "AppName"'`.

## How it works

- **Choosing the window.** Presenter follows the frontmost app. If that app has a rule, its main window (as reported by Accessibility) is shown; otherwise the external display keeps what it had. Apps are matched by bundle ID, so closing and reopening windows needs no setup.
- **File pickers are skipped.** Open/save panels and Office's start gallery are never presented or resized, so the display only changes once a document is open.
- **Hard cuts.** A new capture replaces the old one only once its first frame has arrived.
- **Browser crop.** The page area comes from the browser's accessibility tree (`AXWebArea`). While it is unavailable (page loading, new tab) or a sheet such as the print dialog is open, the last known margins are reused.
- **Full screen.** A full-screen window keeps its toolbar in a separate child window. Child windows are left out of the capture (macOS 14.2 and later), so the toolbar stays hidden until it slides in.
- **Settled crops.** A running capture follows a changed crop or window size only once it was the same on two ticks in a row, so geometry in motion (space swipes, rubber-band scrolling, live resizing) never reaches the display.
- **Hide Screen.** An overlay fades over the output, and the capture behind it stops once it is covered.

## Development

There is no Xcode project, Swift package, or test suite. `build.sh` compiles all of `Sources/*.swift` with one `swiftc` call, targeting macOS 14 against the installed SDK, so newer API needs an `#available` check. A build should finish without warnings.

**Building vs. installing.** Use `./build.sh` to check that a change compiles. `./build.sh install` also quits the running app, replaces the copy in `/Applications`, and resets its permissions, which then have to be granted again by hand. Coding agents should stop at `./build.sh` and leave installing, and all visual checks, to the user.

**Debugging.** `NSLog` text appears as `<private>` in the system log, so log with `Logger` and mark values public:

```swift
import os
Logger().notice("Presenter: \(value, privacy: .public)")
```

```sh
/usr/bin/log show --last 10m --predicate 'process == "Presenter"' --style compact
```

Only the installed app has Accessibility permission. A terminal or coding agent cannot inspect other apps' windows, so questions about window behaviour are answered by logging from the app, installing, and reproducing. Remove debug logging afterwards.

When behaviour changes after a macOS or Xcode update, read the SDK headers first: `$(xcrun --show-sdk-path)/System/Library/Frameworks/AppKit.framework/Headers`.

**Source layout**

| File                  | Contents                                                                  |
| --------------------- | ------------------------------------------------------------------------- |
| `Controller.swift`    | Main loop (every 0.25 s): window choice, capture switching, crop and fit  |
| `Accessibility.swift` | Accessibility helpers: main window, file-picker filter, browser page area |
| `Capture.swift`       | One ScreenCaptureKit stream per window                                    |
| `StatusMenu.swift`    | Menu bar item and app menu                                                |
| `AppsWindow.swift`    | Presented Apps window                                                     |
| `Permissions.swift`   | Permissions window                                                        |
| `HideScreen.swift`    | Hide Screen and idle overlays                                             |
| `Mirror.swift`        | Mirror on Laptop preview panel                                            |
| `Config.swift`        | Config file loading and saving                                            |
| `Windows.swift`       | Screens and the on-screen window list                                     |
| `HotKey.swift`        | Global shortcut                                                           |

**Conventions.** Comments only where the code cannot explain itself, such as platform quirks and non-obvious reasons; design notes and history belong in this file. Prefer the smallest change that works.
