# Kara Legacy Snap

An adaptation of the **Windows 11 snap preview** for **KDE Plasma 6**: when you
drag a window to a screen edge or corner (quick tiling), KWin's default outline
is replaced by a rounded preview, solid or translucent, that slides from zone to zone and stays
**under** the window you are dragging.

![Snap preview while dragging a window to the top-right quarter](screenshot.webp)

## Inspired by Windows 11

On Windows 11, dragging a window to an edge shows a soft placeholder of the zone
the window will fill. It opens out of the window, glides between zones, sits
slightly inset from the screen edges, and the window stays on top of it the whole
time. Plasma's own outline pops in and out instead, and is drawn over the window.

Kara Legacy Snap brings that behavior to KWin:

- **Stays under the dragged window**, not on top of it.
- **Smooth transitions**: the preview grows out of the window, then slides between
  zones (quarter, half, maximized) instead of restarting.
- **Thirds on the top edge**: the top edge first maximizes; sliding along it
  offers the left, centre or right third. Next to placed windows, the sides fill
  the free space up to them. Windows placed side by side share
  their common edge, and get their original size back when dragged out.
- **Inset from the screen edges** (8 px) with **rounded corners** (12 px) and a
  1 px translucent white border.
- **Color**: fixed gray, your **accent color**, or your **color scheme's
  background** (light or dark).
- **Opacity**: solid by default, or **translucent** so that the windows and
  wallpaper behind show through (no blur).
- Every setting is a single line at the top of one QML file.

## Requirements

| | |
|---|---|
| Desktop | KDE Plasma 6.8 (KWin **6.8.x**), Wayland session |
| Compositing | OpenGL |
| Build tools | CMake, a C++ compiler, extra-cmake-modules, KWin development headers |

Tested on Fedora 45 with KWin 6.8.4. The C++ part uses APIs introduced in
KWin 6.8 (`KWin::Region`): it will not build against older versions without
changes.

## How it works

The project has two parts.

1. **`qml/outline.qml`, the preview.** KWin looks for
   `~/.local/share/kwin/outline/plasma/outline.qml` before its own copy in
   `/usr/share`, so a file placed there replaces the default outline without
   rebuilding KWin.
   - KWin hides **and destroys** its outline window as soon as the preview should
     disappear, which leaves no room for an exit animation. The QML therefore
     keeps KWin's window empty and invisible, and draws the preview in a second
     window that it creates and controls itself.
   - That window covers the whole screen and is never resized; only the rectangle
     inside it moves. Resizing a window on every animation frame makes it stutter
     and briefly squares its rounded corners.

2. **`src/legacysnap.cpp`, a KWin effect** (C++ plugin) named **Kara Legacy
   Snap**. KWin places its internal windows above all normal windows, and nothing
   in QML can change that. The effect does not move any window; it only changes
   the drawing order: when KWin paints the dragged window, the effect paints the
   preview first, then the window on top. The preview's own turn is then skipped.

## Installation

### 1. Install the build dependencies

Package names vary between distributions; check yours.

| Distribution | Packages |
|---|---|
| Fedora | `sudo dnf install cmake gcc-c++ extra-cmake-modules kwin-devel libepoxy-devel libdrm-devel` |
| Debian, Ubuntu, KDE neon | `sudo apt install cmake g++ extra-cmake-modules kwin-dev libepoxy-dev libdrm-dev` |
| Arch, Manjaro | `sudo pacman -S cmake gcc extra-cmake-modules` (KWin headers ship with `kwin`) |
| openSUSE | `sudo zypper install cmake gcc-c++ extra-cmake-modules kwin6-devel libepoxy-devel libdrm-devel` |

### 2. Get the sources

```bash
git clone https://github.com/info34500/kara-legacy-snap.git
```
```bash
cd kara-legacy-snap
```

### 3. Build and install the effect

```bash
./rebuild.sh
```

The script builds the plugin, installs it next to KWin's other effects (it asks
for your password through `sudo`) and loads it. The install location follows your
distribution's Qt layout, for example
`/usr/lib64/qt6/plugins/kwin/effects/plugins/` on Fedora.

### 4. Install the preview

```bash
./install-qml.sh
```

This copies `qml/outline.qml` to `~/.local/share/kwin/outline/plasma/`. Any
existing file there is kept as `outline.qml.bak`.

### 5. Enable the effect

In **System Settings → Desktop Effects**, enable **Kara Legacy Snap**. Or from a
terminal:

```bash
kwriteconfig6 --file kwinrc --group Plugins --key kwin_legacysnapEnabled true
```

### 6. Log out and log back in

KWin only loads the preview once per session.

## Configuration

All settings are at the top of `~/.local/share/kwin/outline/plasma/outline.qml`,
in the settings block. **Log out and back in after each change.** If you want to
keep your changes, edit `qml/outline.qml` in the repository instead and run
`./install-qml.sh` again.

### Color

Three sources, in order of priority:

1. **Accent color**: `useAccentColor: true`, with `accentOpacity`.
2. **Color scheme background** (light or dark, from System Settings → Colors &
   Themes → Colors): `useThemeColor: true`, with `themeOpacity`. Set
   `useAccentColor: false` for it to apply.
3. **Fixed color**: `fillColor`, used when both options above are `false`.

`fillColor` is written as `Qt.rgba(red, green, blue, opacity)`, each value from 0
to 1. The default `Qt.rgba(0.36, 0.36, 0.36, 1.0)` is an opaque medium gray; raise
the first three values for a lighter gray.

### Thirds

KWin itself only knows halves, quarters and maximize. Kara Legacy Snap adds
thirds on the top edge of the screen:

On the top edge, the preview first offers maximize, wherever the cursor gets
there. Sliding along the edge (by `slideDistance`, 100 px) then offers the third
under the cursor: left, centre or right, each a third of the edge wide, also
over a window already placed. Once KWin's top quarter is shown (a top
corner, reached from the top or the side), sliding along the top edge offers
the thirds at once, without maximize. After a shared edge was moved, these thirds
follow the edges of the placed windows, so the space left free is filled
exactly. To get maximize back, move the cursor away from
the top edge and back.

Next to windows placed (in a third, or filling the space next to one, full
height or in its top or bottom part), the sides and corners of that screen no longer offer KWin's halves and
quarters:

| Place | Offered |
|---|---|
| side with a window placed against it | that window's zone |
| free side | all the free space, up to the placed windows |
| corners of a zone wider than half the screen | its top or bottom half |
| corners of a narrower zone (1/3) | the zone, always full height |

With three thirds side by side, each side offers its own third. While a window
is in one of KWin's halves or quarters, the top edge only maximizes, on its
whole width.

- **Filling**: next to a window placed in a third (or filling the space next to
  one) and still against that screen edge, the free side also offers the rest
  of the screen, against that window, even after it was resized.
  A space freed by dragging a window out can be filled the same way.
  Two windows stacked against the same screen edge, one filling the top and the
  other the bottom of the free space, count as one: the space next to them is
  filled too. When the edge between them was moved, the corner left free is
  filled up to that edge.
- **Shared edge**: the windows placed by the preview are linked. Resizing one by
  an edge it shares with another (side by side, or one above the other) moves
  that edge for both; windows aligned on that edge follow too.
- **Original size**: a window placed in a third or a fill zone gets back the
  size it had before, as soon as it is dragged out, even if it was resized
  since. When it is then dropped into one of KWin's halves, quarters or
  maximize, the C++ effect fixes KWin's restore size too, so leaving that KWin
  zone gives back the original size. This size is kept for the session only:
  a window closed in a third reopens with the size the app saved.
- With no window placed, the sides and corners keep KWin's halves and quarters.
  No window is resized automatically when another one is snapped.
- On the drop, KWin's own zone is replaced and the preview moves the window into
  place; the window is not shown until it is there. X11 apps (VLC, Audacity...)
  no longer show a maximize animation. This uses KWin internals: it may need an
  update with a future KWin version.

Settings: `enableThirds: false` disables the thirds; `enableFill: false`
disables the filling; `sideThirdZone` sets the width of each side part of the
edge (`1 / 3` = three equal parts, `0.25` = 25 %); `slideDistance` sets how far
to slide along the top edge before the thirds are offered.

### Transparency

The preview is opaque by default. To make it translucent, lower the opacity of
the color you use, from `1.0` (opaque) to `0.0` (invisible); around `0.6` to
`0.8` works well. The windows and wallpaper behind then show through, sharp:
there is no blur.

| Color in use | Setting to lower | Example |
|---|---|---|
| Accent color (`useAccentColor: true`, the default) | `accentOpacity` | `readonly property real accentOpacity: 0.7` |
| Color scheme (`useThemeColor: true`) | `themeOpacity` | `readonly property real themeOpacity: 0.7` |
| Fixed gray (`fillColor`) | the fourth value | `Qt.rgba(0.36, 0.36, 0.36, 0.7)` |

The border keeps its own color: white at 35 % by default. A fully white line,
moving fast during the animation, can leave visible trails on high-contrast
screens; set `borderColor: "white"` for a sharper line.

### All settings

| Setting | Default | Description |
|---|---|---|
| `useAccentColor` | `true` | use the accent color |
| `accentOpacity` | `1.0` | opacity of the accent color (0 to 1) |
| `useThemeColor` | `false` | use the color scheme's background color |
| `themeOpacity` | `1.0` | opacity of the color scheme color (0 to 1) |
| `fillColor` | `Qt.rgba(0.36, 0.36, 0.36, 1.0)` | fixed color, when both options above are off |
| `borderWidth` | `1` | border width in px; `0` = no border |
| `borderColor` | `Qt.rgba(1, 1, 1, 0.35)` | border color; translucent, so a thin line moving during the animation does not leave a visible trail. `"white"` for a sharper line |
| `highlight` | `0` | top highlight; keep at `0`, such a faint gradient shows visible bands |
| `margin` | `8` | gap (px) from the screen edges; `0` = edge to edge |
| `cornerRadius` | `12` | corner radius (px); `0` = square corners |
| `moveDuration` | `280` | duration (ms) of the opening and sliding animations |
| `moveEasing` | `Easing.OutQuart` | animation curve: fast start, soft landing |
| `fadeInDuration` | `180` | fade-in duration (ms) |
| `fadeOutDuration` | `220` | fade-out duration (ms) |
| `graceDelay` | `90` | delay (ms) before the fade-out, once the window has resized |
| `resizeTimeout` | `350` | maximum wait (ms) for the window to resize after a drop |
| `enableThirds` | `true` | thirds on the top edge (see above) |
| `enableFill` | `true` | offer the rest of the screen next to a placed window |
| `sideThirdZone` | `1 / 3` | width of each side part of the top edge, as a fraction |
| `slideDistance` | `100` | distance (px) to slide along the top edge before the thirds are offered |

## After a KWin update

**A KWin update disables the effect**, even a minor one (6.8.4 → 6.8.5). The
plugin is built for an exact KWin version, and KWin refuses to load a plugin
built for another one. Nothing crashes: the preview keeps its look, but it is
drawn **over** the dragged window again.

To fix it, from the repository folder:

```bash
./rebuild.sh
```

then log out and back in. You can check your KWin version with:

```bash
kwin_wayland --version
```

If the build fails after an update, KWin's API has probably changed and
`src/legacysnap.cpp` needs adapting; the reference headers are in
`/usr/include/kwin/effect/`.

## Uninstall

Remove the effect. The file is in your distribution's Qt plugin folder:

| Distribution | Command |
|---|---|
| Fedora, openSUSE | `sudo rm /usr/lib64/qt6/plugins/kwin/effects/plugins/kwin_legacysnap.so` |
| Debian, Ubuntu, KDE neon | `sudo rm /usr/lib/x86_64-linux-gnu/qt6/plugins/kwin/effects/plugins/kwin_legacysnap.so` |
| Arch, Manjaro | `sudo rm /usr/lib/qt6/plugins/kwin/effects/plugins/kwin_legacysnap.so` |

On other distributions or architectures, find the file with:

```bash
find /usr -name kwin_legacysnap.so
```

Then disable the effect in KWin's configuration:

```bash
kwriteconfig6 --file kwinrc --group Plugins --key kwin_legacysnapEnabled --delete
```

Remove the preview, which brings KWin's default outline back:

```bash
rm ~/.local/share/kwin/outline/plasma/outline.qml
```

Then log out and back in.

## Troubleshooting

- **The preview is drawn over the dragged window**: the effect is not loaded,
  usually after a KWin update (`./rebuild.sh`).
- **Messages from the preview** are in the journal:
  ```bash
  journalctl --user -b | grep 'outline:'
  ```
- **Temporarily disable the effect**:
  ```bash
  busctl --user call org.kde.KWin /Effects org.kde.kwin.Effects unloadEffect s kwin_legacysnap
  ```

## Limitations

- The effect must be rebuilt after every KWin update.
- Thirds and fill zones are added by the preview, not by KWin: a window placed
  there is a normal window for KWin (no tile). The links between windows and
  their original sizes last for the session only.
- On immutable distributions (Fedora Kinoite, KDE Linux, SteamOS…), `/usr` is
  read-only, so `./rebuild.sh` cannot install the effect as is.
- Only tested on Wayland.

## License

This project is distributed under the GNU General Public License, version 2; the
full text is in [`LICENSE`](LICENSE).

- `src/` (KWin effect): GPL-2.0-or-later.
- `qml/outline.qml`: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL,
  as it is derived from KWin's `outline.qml`.

## Credits

The preview is based on KWin's `outline.qml` by Martin Gräßlin and Kai Uwe Broulik.
Windows is a trademark of Microsoft; this project is not affiliated with Microsoft.
