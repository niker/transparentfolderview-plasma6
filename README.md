# Desktopcontainment-trans (Transparent Folder View)

A Plasma 6 desktop containment based on KDE's folder-view containment, with
transparent icons and background, plus desktop conveniences that upstream does
not offer.

Fork of [thevladsoft/transparentfolderview-plasma6](https://github.com/thevladsoft/transparentfolderview-plasma6).

## Features

- **Transparent background** — any colour with adjustable opacity; new fences
  start at black with 30 % opacity, which suits most wallpapers.
- **Manual icon ordering** — while sorting is set to *Unsorted*, drag an icon to
  any position and the order is kept across restarts. Newly appearing icons are
  appended at the end.
- **Sort by Most Used** — in the fence's context menu. Icons are ranked by how
  often you open them and re-order themselves as you use them; turning the option
  off restores the previously selected sort order.
- **Shortcut files render properly** — `.desktop` files on the desktop appear as
  real icons with their proper name and icon instead of a plain file.
- Dropping an icon onto another icon still opens it.

## Requirements

- KDE Plasma 6 (built and tested on Plasma 6.x / Qt 6)
- `plasmapkg2` / `kpackagetool6` for command-line installation

## Install

### Option A — installable package (easiest)

Download `org.kde.trans-<version>.plasmoid` from the [latest
release](../../releases/latest) and either:

- drag the file onto an empty part of your Plasma desktop and click
  **Install**, or
- run:

  ```bash
  kpackagetool6 --type Plasma/Applet --install org.kde.trans-1.0.29.plasmoid
  ```

### Option B — from a git checkout

```bash
git clone https://github.com/niker/transparentfolderview-plasma6.git
cd transparentfolderview-plasma6
kpackagetool6 --type Plasma/Applet --install .
```

To update an existing installation:

```bash
kpackagetool6 --type Plasma/Applet --update .
```

No restart is required for a first install; when updating a containment that is
currently on the desktop, log out and back in (or restart `plasmashell`) so the
new QML is loaded.

## Enable it on the desktop

1. Right-click the desktop → **Configure Desktop…** (or enter edit mode).
2. In the current containment's appearance/settings area choose
   **Add new profile**, or remove the existing desktop and use
   **Add Widgets → Desktopcontainment-trans**.
3. Drop the new containment onto the screen; it behaves like a normal folder
   view, one fence per folder.

Each fence keeps its own settings (background colour and opacity, icon size,
sorting, filters). Settings are stored per fence in
`~/.config/plasma-org.kde.plasma.desktop-appletsrc`, so backing up that file
backs up your whole desktop layout.

## Uninstall

```bash
kpackagetool6 --type Plasma/Applet --remove org.kde.trans
```

Remove the containment from the desktop first (switch the desktop back to the
standard Desktop containment), otherwise the desktop falls back to a plain
background until you re-add a containment.

## Reporting issues

Please open an issue on this repository:
[issues](../../issues). Include your Plasma version (`plasmashell --version`)
and, if the desktop misbehaves after a change, the relevant `[Containments]`
section of `~/.config/plasma-org.kde.plasma.desktop-appletsrc`.

## License

GPL-2.0-or-later, as the upstream project it is derived from.
