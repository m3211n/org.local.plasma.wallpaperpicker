/*
    SPDX-License-Identifier: LGPL-2.0-or-later

    Settings page for the Wallpaper Picker applet (single page).

    In Plasma 6 the root of a configuration page must be one of the KCM
    types from org.kde.kcmutils. SimpleKCM is the right choice here: a
    plain scrollable page that we fill with a Kirigami.FormLayout.

    How the settings are stored
    ---------------------------
    The `cfg_<key>` properties below are the standard Plasma KCM
    convention: the configuration view binds each of them to the
    matching key of the applet's configuration (declared in main.xml).
    Reading/writing cfg_wallpaperDir therefore transparently reads/writes
    Plasmoid.configuration.wallpaperDir — no manual sync needed.
*/

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs as QtDialogs

// QtCore provides StandardPaths (home-directory lookup for expandHome).
import QtCore

import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import org.kde.plasma.components as PlasmaComponents

KCM.SimpleKCM {
    id: configGeneral

    // One property per setting in main.xml. Keep the names in sync!
    property string cfg_wallpaperDir
    property int cfg_changeIntervalMinutes
    property bool cfg_randomOrder

    Kirigami.FormLayout {
        // --------------------------------------------------------------
        // Wallpaper folder
        // --------------------------------------------------------------
        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing

            Kirigami.FormData.label: i18n("Wallpaper folder:")

            TextField {
                id: dirField
                Layout.fillWidth: true
                text: configGeneral.cfg_wallpaperDir
                // Write back on every edit; the applet's FolderListModel
                // re-scans automatically (its `folder` binds to the same
                // setting).
                onTextChanged: configGeneral.cfg_wallpaperDir = text
                selectByMouse: true
            }

            PlasmaComponents.Button {
                text: i18n("Browse…")
                onClicked: {
                    // Start the dialog in the configured folder. The
                    // setting may contain "~" (e.g. the ~/Pictures
                    // default), which FolderDialog cannot handle, so
                    // expand it first; Qt.resolvedUrl() then turns the
                    // plain path into the file:// URL the dialog wants.
                    // (Qt 6 has no Qt.urlFromLocalFile.)
                    folderDialog.currentFolder = Qt.resolvedUrl(
                        expandHome(configGeneral.cfg_wallpaperDir))
                    folderDialog.open()
                }
            }
        }

        // --------------------------------------------------------------
        // Auto-change interval
        // --------------------------------------------------------------
        PlasmaComponents.SpinBox {
            id: intervalSpin
            Kirigami.FormData.label: i18n("Change wallpaper every (minutes):")
            from: 0
            to: 24 * 60        // up to 1 day
            stepSize: 5
            value: configGeneral.cfg_changeIntervalMinutes
            onValueChanged: configGeneral.cfg_changeIntervalMinutes = value

            // 0 = auto-change disabled (the timer in main.qml checks this).
        }

        // --------------------------------------------------------------
        // Selection order
        // --------------------------------------------------------------
        PlasmaComponents.CheckBox {
            id: randomCheck
            Kirigami.FormData.label: i18n("Choose wallpapers in random order")
            checked: configGeneral.cfg_randomOrder
            onToggled: configGeneral.cfg_randomOrder = checked

            // Sequential order only makes sense when auto-change is on.
            enabled: intervalSpin.value > 0
        }
    }

    // Native directory picker.
    //
    // QtQuick.Dialogs.FolderDialog asks the platform (X11/GTK or the Qt
    // fallback on Wayland) for a folder. On accept, `selectedFolder` is
    // the chosen folder as a QUrl ("file:///home/deck/Pictures"); we
    // store the plain filesystem path in the setting (that is what the
    // text field shows and what main.qml's model expects), so convert
    // with urlToLocalPath() below. (Qt 6 has no Qt.localFileFromUrl, and
    // QUrl.toLocalFile() throws when called from QML on this Qt build.)
    QtDialogs.FolderDialog {
        id: folderDialog
        title: i18n("Choose Wallpaper Folder")
        onAccepted: {
            const path = urlToLocalPath(selectedFolder.toString())
            if (path !== "" && path.startsWith("/")) {
                configGeneral.cfg_wallpaperDir = path
            }
        }
    }

    // ------------------------------------------------------------------
    // Path helpers — duplicates of the ones in main.qml (the config page
    // is a separate component with no access to the applet's functions).
    // Keep them in sync!
    // ------------------------------------------------------------------

    // "file:///home/deck/Pictures" -> "/home/deck/Pictures".
    // Anything that is not a file:// URL is returned unchanged.
    function urlToLocalPath(urlStr) {
        if (typeof urlStr !== "string" || !urlStr.startsWith("file://")) {
            return urlStr
        }
        const raw = urlStr.slice("file://".length)
        try {
            // Paths may be percent-encoded (spaces -> %20, etc.).
            return decodeURIComponent(raw)
        } catch (e) {
            // Malformed percent-escape: keep the raw string.
            return raw
        }
    }

    // Expand a leading "~" into the user's home directory (same rule as
    // main.qml's expandHome, minus the relative-path case — the dialog
    // only ever needs the "~/..." default handling).
    function expandHome(path) {
        if (path.startsWith("~/")) {
            const home = urlToLocalPath(
                StandardPaths.writableLocation(StandardPaths.HomeLocation).toString())
            return home + path.slice(1)
        }
        return path
    }
}
