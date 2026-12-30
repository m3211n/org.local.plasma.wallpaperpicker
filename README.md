# Wallpaper Picker (Plasma 6 panel widget)

A KDE Plasma 6 **panel widget** that shows a live preview of your current
wallpaper and lets you pick a new one from a folder of images.

- The panel shows the **current wallpaper scaled to fit the panel height**.
- **Clicking** the preview opens a popup with all wallpapers in the
  configured folder, as a scrolling grid of tiles.
- **Settings** let you choose the images directory and set a timer for
  automatic changing (with random or sequential order).

This is a **pure-QML plasmoid** — no C++ to compile. It installs by copying
a folder, so it is easy to iterate on.

## Requirements

- KDE Plasma **6.x** (developed against 6.7).
- Nothing else. It uses only QML modules that ship with Plasma.

## Install

Copy the whole directory into your Plasma plasmoids folder:

```sh
cp -r org.local.plasma.wallpaperpicker ~/.local/share/plasma/plasmoids/
```

> **Important:** the directory name **must** be exactly the plugin `Id` from
> `metadata.json` (`org.local.plasma.wallpaperpicker`). Plasma discovers the
> widget by scanning `metadata.json` contents (so it shows up in “Add
> Widgets” under any folder name), but at *load* time it resolves the plugin
> id to the directory `~/.local/share/plasma/plasmoids/<id>/` by name. A
> mismatched folder name produces:
> `Error loading Applet: package … does not exist.` /
> `Could not find requested component: …`
>
> This is the convention of every system plasmoid
> (`/usr/share/plasma/plasmoids/org.kde.plasma.systemmonitor/`, etc.).

Then either:

- **Log out and back in**, or
- right-click the panel → **Enter Edit Mode** (or press `Meta+E`), right-click
  empty panel space → **Add Widgets…** → search for **“Wallpaper Picker”**.

To remove it, drag the widget off the panel in edit mode, then delete the
directory from `~/.local/share/plasma/plasmoids/`.

> **Note:** the widget is most useful on a **panel** (top/bottom/left/right).
> On the desktop it behaves like a normal widget and shows the wallpaper grid
> directly (there is no “compact” preview on the desktop).

## First run

1. Add the widget to a panel.
2. Right-click it → **Configure…**.
3. Set **Wallpaper folder** to a directory containing images
   (`.jpg .jpeg .png .svg .webp .bmp .gif .avif .tiff`).
4. Optionally set **Change wallpaper every: N min** (0 = off) and tick
   **random order**.

The panel preview updates whenever the wallpaper changes — including when you
change it by other means (right-click desktop → *Change Wallpaper*, etc.),
because the widget listens to plasmashell’s `wallpaperChanged` D-Bus signal.

## How it works

### File layout

```
org.local.plasma.wallpaperpicker/
├── metadata.json                  # Plugin id, name, icon, Plasma 6 API version
├── README.md
└── contents/
    ├── ui/
    │   ├── main.qml               # Root PlasmoidItem: preview, popup, timer, D-Bus
    │   ├── WallpaperGrid.qml      # The tile grid shown in the popup
    │   └── ConfigGeneral.qml      # The single settings page (KCM.SimpleKCM).
    │                              # NOTE: config pages live in ui/, not config/ —
    │                              # see the "Config pages" row in the gotchas table.
    ├── config/
    │   ├── main.xml               # KConfig schema: the settings + defaults
    │   └── config.qml             # Config model (lists the settings pages)
    └── icons/
        └── wallpaper-picker-symbolic.svg
                                   # Optional custom icon (see below)
```

**Icon:** `metadata.json` uses the theme icon
`preferences-desktop-wallpaper` (works out of the box in breeze). To use the
bundled custom icon instead, set `"Icon"` to `"wallpaper-picker"` —
KIconLoader then finds `contents/icons/wallpaper-picker-symbolic.svg`
(symbolic icons are recolored by the theme).

### The popup (a common point of confusion)

The widget does **not** create its own popup window. In Plasma 6 the shell
wraps the widget’s `compactRepresentation` in its own “compact applet” and
shows the `fullRepresentation` inside a themed popup whenever
`PlasmoidItem.expanded` is `true`. So `main.qml` only:

1. provides `compactRepresentation` (the preview) and `fullRepresentation`
   (the grid), and
2. toggles `expanded` on click — exactly what the shell’s own
   `DefaultCompactRepresentation.qml` does.

`activationTogglesExpanded: true` makes keyboard activation (Enter/Space)
toggle as well.

Two details that are easy to get wrong:

- **Panel size hints.** The panel sizes the applet from the `Layout.*`
  properties of the *current* representation (the framework propagates them
  to the `AppletQuickItem`). That is why the compact preview sets
  `Layout.preferredWidth` (the preview's width on horizontal panels) instead
  of relying on implicit sizes.
- **Watching `wallpaperChanged`.** `DBus.SignalWatcher` does **not** use an
  `onReceivedSignal` handler — that slot is private. Instead it looks up a
  member function named `dbus` + signal name **on the watcher object itself**
  (not on the QML root!) and calls it with the signal's arguments, so the
  handler is `function dbuswallpaperChanged(screenNum) { ... }` declared
  *inside* the `DBus.SignalWatcher { ... }` block. With the function on the
  root item instead, the signal is silently dropped.

### Setting the wallpaper (D-Bus)

The wallpaper is read and written through **plasmashell’s D-Bus interface**,
using the `org.kde.plasma.workspace.dbus` QML module:

| | |
|---|---|
| Service | `org.kde.plasmashell` (lowercase) |
| Path | `/PlasmaShell` |
| Interface | `org.kde.PlasmaShell` (mixed case) |

Methods used:

- `wallpaper(uint screenNum) → a{sv}` — returns the wallpaper plugin id plus
  the plugin's config keys. For the image plugin the file path is in the
  `Image` key. **Because the return type is `a{sv}`, every value arrives
  wrapped in a `QDBusVariant`** — the real value is in its `value` property
  (see `unwrapVariant()` in `main.qml`).
- `setWallpaper(s plugin, a{sv} params, uint screenNum)` — updates **only the
  keys you pass**, so passing just `{Image: url}` keeps your fill mode /
  blur / color. The `Image` value must be a `file://` URL.
- signal `wallpaperChanged(uint screenNum)` — the widget refreshes its
  preview on this.

Building the message in QML has two traps (both verified against a live
session bus, both cost hours of debugging):

```qml
const msg = new DBus.dbusMessage({      // `new` is REQUIRED — without it:
    service: "org.kde.plasmashell",     //   "Function can only be called with new."
    path: "/PlasmaShell",
    interface: "org.kde.PlasmaShell",   // key is "interface", NOT "iface"!
    member: "wallpaper",                //   (with "iface" the call goes out
    arguments: [0]                      //    with an empty interface and
})                                      //    plasmashell answers "No such method")
```

The old `{...} as DBus.dbusMessage` coercion is deprecated on Qt 6.7 and
silently yields `null` — do not use it.

The image wallpaper plugin id varies between Plasma versions
(`org.kde.image` vs `org.kde.plasma.wallpapers.image`), so the widget never
hard-codes it: it reads it from the `wallpaper()` reply and reuses it.

If a D-Bus call ever fails, the widget logs a `console.warn` and keeps its
previous state (the startup retry timer tries the initial fetch again after
3 s). There is deliberately **no config-file fallback** — parsing
plasmashell's config files would depend on an internal layout we do not want
to rely on.

### Auto-change timer

A QML `Timer` in `main.qml` fires every `changeIntervalMinutes` minutes and
applies the next wallpaper — a random pick, or the next file in alphabetical
order (wrapping around). `0` disables it.

## Qt 6 API gotchas (all verified on this system)

This widget is written against Plasma 6.7 / Qt 6.7 on SteamOS. Several
Qt 5 idioms simply do not exist here, and a few "obvious" APIs are broken —
each of these cost a debugging round, so they are documented:

| Trap | Reality |
|---|---|
| `Qt.env("HOME")` | **Does not exist.** Use `StandardPaths.writableLocation(StandardPaths.HomeLocation)` (`import QtCore`). |
| `StandardPaths.writableLocation()` return type | Despite some qmltypes saying `QString`, it returns a **`QUrl`** (`"file:///home/deck"`). Call `.toString()` on it. |
| `Qt.urlFromLocalFile(path)` / `Qt.localFileFromUrl(url)` | **Do not exist** (Qt 5 only). Path→URL: `Qt.resolvedUrl(path)` (empty-string guard: `resolvedUrl("")` returns the QML file's own URL!). URL→path: `QUrl.toLocalFile()` **throws on this Qt build** — strip `"file://"` and `decodeURIComponent()` by hand (see `urlToLocalPath()`). |
| `Qt.resolvedUrl("~/Pictures")` | Does **not** expand `~` — expand it yourself first (`expandHome()`). |
| `({...}) as DBus.dbusMessage` | Deprecated **and yields `null`** on Qt 6.7. Use `new DBus.dbusMessage({...})` (see the D-Bus section above). |
| `a{sv}` D-Bus reply values | Wrapped in `QDBusVariant` — read `.value`. |
| `FolderListModel` | Role is **`filePath`** (not `path`); there is **no `refresh()`** (clear `folder` and re-apply it via `Qt.binding()`); the `Status` enum is `Null/Ready/Loading` — **there is no `Error` value**; `folder` must be a proper URL (a plain string path lists nothing). |
| `Kirigami.Icon` | No `size` property (use `width`/`height`, or `Layout.preferred*` inside layouts). |
| `Kirigami.Theme` | `highlightColor` / `disabledTextColor` / `textColor` — **not** Kirigami 5's `highlight` / `faint` / `defaultColor`. |
| `metadata.json` `Category` | Must be one of the known translatable categories (`Utilities`, `System Information`, `Windows and Tasks`, `File System`, `Graphics`, `Multimedia`, …), else plasmashell logs *"is not a known category that can be translated"*. |
| Panel size hints | Deriving orientation from your own size (`height >= width`) creates a feedback loop with the panel's `Layout.*` hints → hundreds of *"GridLayout: possible polish() loop"* warnings per minute. Use `Plasmoid.formFactor` instead (see `compactPreview.horizontal` in `main.qml`). |
| `pragma ComponentBehavior: Bound` | Must come **before** the imports. |
| Config pages (`config.qml` `source:`) | A **relative** `source` is resolved against **`contents/ui/`** (`ConfigModel::data(SourceRole)` → `Applet::fileUrl()` → `KPackage::fileUrl("ui", …)`), so config pages must live in `contents/ui/`, not `contents/config/`. A source that resolves to a missing file → the settings dialog opens **empty** (journal: *"Could not convert argument 1 from to QQuickItem\*"* from Kirigami's `PageRow`). Do **not** use `Qt.resolvedUrl()` for the source either — the `file://…` string doesn't start with `/`, so it still goes through package resolution and gets mangled. Absolute POSIX paths (`/home/…/Foo.qml`) bypass the resolution but aren't portable. |

Debugging tools that worked on this system (no dev headers needed):

- `journalctl --user -b | grep wallpaperpicker` — the real session's QML
  errors (TypeErrors, deprecations) show up here even when the widget was
  loaded by the desktop plasmashell.
- `qdbus6 --literal org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.wallpaper 0`
  — inspect the live wallpaper state.
- `/usr/lib64/qt6/bin/qmlformat file.qml` — parse check (exit code only;
  output is suppressed in this environment).
- `/usr/lib64/qt6/bin/qmllint file.qml` — static analysis (flags missing
  properties/members; the `unqualified access` warnings for `i18n(...)` and
  delegate roles are false positives — Plasma injects `i18n`).
- The `/usr/lib64/qt6/bin/qml` runner suppresses all console output, so
  probe scripts must encode results in the **exit code**
  (`Qt.exit(code)`; `timeout` + exit 124 = hang).

## Ideas / TODO

- **Multi-monitor:** currently only screen `0` is read/written. To apply to
  all screens, loop `setWallpaper(..., screenNum)` over `0..numScreens-1`
  (see `numScreens`/`screenGeometry` on the same interface).
- **Thumbnails:** images are loaded at full size. Caching downscaled
  thumbnails (e.g. into `~/.cache`) would make the grid snappier with large
  folders.
- **Search / filter** box above the grid.
- **Notifications** on failure (KNotification) instead of `console.warn`.
- **XDG portal** alternative: `org.freedesktop.portal.Wallpaper` is not usable
  from QML here (it rejects `file:` URIs and its `SetWallpaperFile` needs a
  Unix FD), which is why the D-Bus-to-plasmashell route is used.
- **Package it** as a `.plasmoid` (a zip of the directory) for easy sharing.

## Troubleshooting

- **Widget doesn’t appear in “Add Widgets”:** make sure
  `metadata.json` has `"X-Plasma-API-Minimum-Version": "6.0"` and that the
  folder was copied to `~/.local/share/plasma/plasmoids/`. Log out/in.
- **Widget appears in “Add Widgets” but shows an error applet** (“Error
  loading Applet: package … does not exist.” / “Could not find requested
  component: …”): the installed folder name does not match the plugin `Id`.
  Rename it:
  `mv ~/.local/share/plasma/plasmoids/plasma-wallpaper-widget \
  ~/.local/share/plasma/plasmoids/org.local.plasma.wallpaperpicker`
  (see the Install note above). Log out/in afterwards.
- **Preview is blank:** open a terminal and check the D-Bus call works:
  `qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.wallpaper 0`
  (should print a map containing `Image`).
- **Grid is empty:** the folder has no matching image files, or the path in
  settings is wrong. Use the **Browse…** button in settings.
- **QML errors:** check the real session's log:
  `journalctl --user -b | grep wallpaperpicker` (works without restarting
  anything). For live iteration run `plasmashell --replace` from a terminal
  and watch its stderr.
