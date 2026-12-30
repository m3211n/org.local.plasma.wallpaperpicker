/*
    SPDX-License-Identifier: LGPL-2.0-or-later

    Configuration model for the Wallpaper Picker applet.

    When the user opens the widget settings (right-click > Configure),
    Plasma loads this file. It describes the *pages* of the settings
    dialog. We only have one page (ConfigGeneral.qml), so there is a
    single ConfigCategory. (With several categories, Plasma shows a
    category list on the left; with one, it is hidden and the page fills
    the dialog.)

    IMPORTANT — where config pages live and how `source` is resolved:
    PlasmaQuick::ConfigModel resolves a *relative* `source` against the
    applet's **contents/ui/** directory (ConfigModel::data(SourceRole)
    -> Applet::fileUrl() -> KPackage::fileUrl("ui", source)). So
    ConfigGeneral.qml must sit in contents/ui/, NOT in contents/config/
    (a relative source that resolves to a missing file makes the dialog
    page fail to load — you get an empty settings window and a
    "Could not convert argument ... to QQuickItem*" error in the journal).
    Do NOT use Qt.resolvedUrl() here either: the resulting "file://..."
    string does not start with '/', so ConfigModel still runs it through
    the package resolution, which mangles it into a nonexistent path.
    Absolute POSIX paths ("/home/.../Foo.qml") bypass the resolution —
    but they are not portable, so prefer the relative form + contents/ui/.
*/

import org.kde.plasma.configuration

ConfigModel {
    ConfigCategory {
        name: i18nc("@title:group for configuration dialog page", "Wallpaper Picker")
        icon: "preferences-desktop-wallpaper"
        source: "ConfigGeneral.qml"
    }
}
