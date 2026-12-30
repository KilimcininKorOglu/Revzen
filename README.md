<p align="center">
  <img src="docs/logo.png" width="128" height="128" alt="Revzen logo">
</p>

# Revzen

Revzen brings Windows-style taskbar behavior to the macOS Dock: click an icon to minimize and restore a window, hover it to preview the app's windows, and scroll over it to switch between them. It runs as a menu bar app.

![Window previews of Visual Studio Code over the Dock](docs/preview.png)

## Requirements

- macOS 15 or later
- An Apple silicon or Intel Mac

## Install

With [Homebrew](https://brew.sh):

```
brew install --cask KilimcininKorOglu/tap/revzen
```

Or download `Revzen.dmg` from the [latest release](https://github.com/KilimcininKorOglu/Revzen/releases/latest) and drag Revzen to Applications.

If you open Revzen from the disk image instead, it asks to move itself. Click "Move to Applications": Revzen copies itself there, replaces an older version and opens again. If you click "Not Now", Revzen runs from the disk image, but it cannot install updates from there.

## First launch

Revzen has no Dock icon. Look for its icon in the menu bar. When the menu bar is full, macOS 27 hides some icons: click the arrow in the menu bar to show them.

Revzen needs two permissions:

| Permission       | Used for                                  | How to grant it                                                                                                                                               |
|------------------|-------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Accessibility    | Dock clicks, scrolling and window control | Revzen asks for it at launch. The Dock features start once you grant it. To see the request again, choose "Grant Accessibility Access…" in the menu bar menu. |
| Screen Recording | The window images in the previews         | Choose "Grant Screen Recording Access…" in the menu bar menu, or "Grant…" in Settings.                                                                        |

Without Screen Recording, the previews show the app icon instead of the window images. If you take away the Accessibility permission, the Dock features stop until you grant it again.

Revzen turns on launch at login once, on the first launch outside the disk image. If you turn it off in Settings, it stays off.

## Features

### Click to minimize

- Click the Dock icon of the active app to minimize its focused window. Click again to restore that window.
- If you click in another window of the app in between, or choose one in the previews, the next click on the icon minimizes that window instead.
- A click acts when you release the button. Drag the icon to move it in the Dock, or hold the button down to open its Dock menu.
- Clicks with Command, Option, Control or Shift keep their Dock meaning. So do clicks on the icon of an app that is not active.

### Window previews

- Hover a Dock icon to see a preview of each window of the app, in alphabetical order of the titles. With the preview open, move to another icon to switch to its windows at once.
- The previews are in a row above a Dock at the bottom, and in a column beside a Dock on the left or right.
- Click a preview to bring that window to the front. A minimized window is restored.
- To close a window, point at its preview and click the "x" in the corner, or middle-click the preview. The app may still ask you to save changes. The previews stay open, so you can close several windows in a row.
- VoiceOver reads each preview as a button with the window title, and offers "Close Window" as an action.
- Minimized windows appear dimmed, with their last image. Open previews change at once when a window is minimized or restored. A window without an available image shows the app icon.
- When an app has more windows than fit on the screen, scroll over the previews to reach the rest.
- Right-click an icon or hold the button down on it to open its Dock menu as usual. The previews then stay hidden until the pointer leaves the icon.

### Scroll to switch

- Scroll over a Dock icon to bring the app's windows to the front one after another, in the order they were created.
- Minimized windows are included and restored. Windows on other Spaces are not included.

### Several copies of one app

When an app runs more than once, each of its Dock icons controls the windows of its own copy.

## Settings

Choose "Settings…" in the menu bar menu.

| Setting                         | Default | Effect                                                                                                                                     |
|---------------------------------|---------|--------------------------------------------------------------------------------------------------------------------------------------------|
| Launch at login                 | On      | Starts Revzen when you log in. macOS may ask you to allow it in Login Items.                                                               |
| Click to minimize and restore   | On      | Handles clicks on the Dock icon of the active app. Off: the Dock handles every click.                                                      |
| Scroll to switch windows        | On      | Switches between the windows of an app when you scroll over its icon.                                                                      |
| Show window previews            | On      | Shows the windows of an app when you hover its icon. Off: Revzen also takes no window images, and the next two settings are not available. |
| Preview delay                   | 100 ms  | The time between hovering an icon and showing its windows, from 0 to 2000 ms.                                                              |
| Show windows from other Spaces  | Off     | Adds the windows on other Spaces to the previews.                                                                                          |
| Excluded Apps                   | None    | Revzen leaves these apps alone: the Dock handles their clicks, and they get no previews or scroll switching.                               |
| Check for updates automatically | On      | Asks GitHub for a new release once a day.                                                                                                  |
| Debug logging                   | Off     | Records what Revzen does, for a problem report (see [Report a problem](#report-a-problem)).                                                |

Revzen follows the light and dark appearance of macOS.

## Updates

Revzen checks for a new release once a day. If a check fails, for example without a network connection, Revzen tries again after an hour. When it finds a new release, a window shows the release notes. To check at once, choose "Check for Updates…" in the menu bar menu.

1. Click "Download and Install". Revzen downloads the release and verifies it.
2. Click "Install and Relaunch". Revzen quits, installs the update and opens again. If your account cannot write to the folder that holds Revzen, macOS asks for an administrator password.

If you choose "Later" for a downloaded update, Revzen shows it again once a day while automatic checks are on. If a newer release is out by then, Revzen offers that one instead.

Revzen installs a release only when all of these checks pass:

- The download matches the checksum that GitHub recorded for the release.
- The download carries a valid signature from the Revzen release key.
- The downloaded app is Revzen, in the version of the release.
- The app is signed by the developer and notarized by Apple.

If a check fails, Revzen keeps the installed version and shows the reason.

With Homebrew, you can also run `brew upgrade --cask revzen`. A plain `brew upgrade` can skip Revzen, because Revzen updates itself.

## Report a problem

1. Turn on Settings > Diagnostics > Debug logging.
2. Reproduce the problem.
3. Click "Show in Finder" to find the log, `~/Library/Logs/Revzen/revzen.log`.
4. Check the log before you share it: it contains the window titles and names of other apps.
5. Open an [issue](https://github.com/KilimcininKorOglu/Revzen/issues) and describe what you did and what happened.
6. Click "Delete Log" when you no longer need the log.

Only your user account can read the log. Debug logging turns off when Revzen quits, but the log file stays until you delete it. When the file passes 5 MB, Revzen renames it to `revzen.log.1` and starts a new one, so the logs use at most about 10 MB.

## Uninstall

With Homebrew:

```
brew uninstall --cask revzen
```

Add `--zap` to also delete the settings and the downloaded updates.

Without Homebrew, turn off "Launch at login" in Settings, quit Revzen and move it from Applications to the Trash. To also delete the settings and the downloaded updates, delete `~/Library/Preferences/com.kilimcininkoroglu.revzen.plist` and `~/Library/Caches/Revzen`.

If you used debug logging, also delete `~/Library/Logs/Revzen`.

## Compatibility

Revzen uses private macOS interfaces for window images, minimized windows and other Spaces, as similar Dock tools do. A future macOS update can remove them. Revzen then still starts, but the previews can show the app icon or an earlier image, and list only the current Space.

Revzen is not available in the Mac App Store, because sandboxed apps cannot use the Accessibility permission it needs.

## Development

See [DEVELOPMENT.md](DEVELOPMENT.md) for building, testing, the project structure and the release process. [CHANGELOG.md](CHANGELOG.md) lists the changes in each release.

## License

MIT. See [LICENSE](LICENSE).
