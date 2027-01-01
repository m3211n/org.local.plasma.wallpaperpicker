/*
    SPDX-License-Identifier: LGPL-2.0-or-later

    Wallpaper Picker — Plasma 6 panel widget (pure QML, no C++).

    What this file does
    -------------------
    * compactRepresentation : a small preview of the *current* wallpaper,
      scaled to fit the panel thickness ("fit by height"). Clicking it
      opens/closes the popup.
    * fullRepresentation    : a grid of all wallpapers in the configured
      folder (see WallpaperGrid.qml). On a panel this is shown inside the
      popup the shell creates for us; on the desktop it is the widget
      content itself.
    * Auto-change timer     : periodically applies a new wallpaper, driven
      by the "changeIntervalMinutes" applet setting (0 = disabled).
    * Wallpaper get/set     : done over D-Bus against plasmashell, which
      exposes the org.kde.PlasmaShell interface.

    How the popup works (Plasma 6)
    ------------------------------
    The applet does NOT create its own popup window. The shell wraps
    compactRepresentation in its own "CompactApplet" (a ToolTipArea) and
    shows fullRepresentation inside a PlasmaCore.AppletPopup whenever
    PlasmoidItem.expanded is true. So all we have to do is:
      1. provide compactRepresentation + fullRepresentation,
      2. toggle `expanded` on click (exactly what the shell's own
         DefaultCompactRepresentation.qml does).
    `activationTogglesExpanded: true` makes the `activated` signal
    (keyboard Enter/Space, global shortcut) behave as a toggle too.

    D-Bus API used (interface org.kde.PlasmaShell, see
    /usr/share/dbus-1/interfaces/org.kde.PlasmaShell.xml):
        wallpaper(uint screenNum)                      -> a{sv}
            returns the wallpaper plugin id plus the plugin's config keys.
            For the image plugin the file path is in the "Image" key.
            NOTE: because the return type is a{sv}, every value arrives
            wrapped in a QDBusVariant — read it via its `value` property
            (see unwrapVariant() below).
        setWallpaper(s plugin, a{sv} parameters, uint screenNum)
            updates only the keys you pass, so passing just {Image: url}
            keeps fill mode / blur / color of the current wallpaper.
            The "Image" value must be a file:// URL.
        signal wallpaperChanged(uint screenNum)
            emitted whenever any wallpaper changes (we refresh on it, so
            the preview also updates when the wallpaper is changed by
            other means, e.g. right-click > Change Wallpaper).
*/

// File-level directive (Qt 6.5+): treat every assignment in this file as a
// binding rather than a one-shot value. Must come BEFORE the imports.
// (Same placement as the shell's own plasmoids, e.g. desktopcontainment.)
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Qt.labs.folderlistmodel

// QtCore provides StandardPaths — the only supported way in Qt 6 to find
// the user's home directory from QML (Qt 5's Qt.env() / Qt.homeDirPath
// do not exist here).
import QtCore

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.workspace.dbus as DBus
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    // Clicking/activating while the popup is open closes it again
    // (without this, `activated` would always re-open it).
    activationTogglesExpanded: true

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    // Absolute path of the wallpaper currently set on the desktop.
    // Kept in sync from D-Bus at startup and on every wallpaperChanged.
    property string currentWallpaper: ""

    // Id of the wallpaper plugin currently in use, e.g. "org.kde.image".
    // We always set the new image with the *same* plugin so that the
    // user's other wallpaper settings (fill mode, blur, color) survive.
    //
    // NOTE: the image plugin id differs between Plasma versions:
    //   Plasma 5 / older Plasma 6 : "org.kde.image"
    //   newer Plasma 6            : "org.kde.plasma.wallpapers.image"
    // We never hardcode it: it is read from the wallpaper() reply below,
    // and the value here is only a last-resort fallback.
    property string wallpaperPlugin: "org.kde.image"

    // ------------------------------------------------------------------
    // Applet settings (declared in contents/config/main.xml)
    // ------------------------------------------------------------------
    // `Plasmoid.configuration` is a KConfigPropertyMap; individual keys
    // are accessed like normal properties. Keys are always present because
    // Plasma initializes them from the main.xml defaults when the widget
    // is first added, but we still guard with || for robustness.

    readonly property string configuredDir:
        expandHome(Plasmoid.configuration.wallpaperDir || "")
    readonly property int changeIntervalMinutes:
        Plasmoid.configuration.changeIntervalMinutes || 0
    readonly property bool randomOrder:
        Plasmoid.configuration.randomOrder !== false

    // ------------------------------------------------------------------
    // Path helpers
    // ------------------------------------------------------------------
    // Qt 6 removed the Qt 5 helpers one would reach for first: there is
    // no Qt.env(), no Qt.homeDirPath and no Qt.urlFromLocalFile(). And on
    // this Qt build QUrl.toLocalFile() throws when called from QML, so
    // the URL -> path conversion below is done by hand.
    // (ConfigGeneral.qml carries copies of urlToLocalPath()/expandHome();
    // the config page is a separate component — keep them in sync.)

    // The user's home directory as a plain local path, e.g. "/home/deck".
    // StandardPaths.writableLocation() returns a QUrl ("file:///home/deck");
    // urlToLocalPath() strips the scheme and decodes any percent-escapes.
    readonly property string homePath: urlToLocalPath(
        StandardPaths.writableLocation(StandardPaths.HomeLocation).toString())

    // "file:///home/deck/Pictures" -> "/home/deck/Pictures".
    // Anything that is not a file:// URL is returned unchanged.
    function urlToLocalPath(urlStr) {
        if (typeof urlStr !== "string" || !urlStr.startsWith("file://")) {
            return urlStr
        }
        const raw = urlStr.slice("file://".length)
        try {
            // Paths may be percent-encoded (spaces -> %20, umlauts -> ...).
            return decodeURIComponent(raw)
        } catch (e) {
            // Malformed percent-escape in the path: keep the raw string.
            return raw
        }
    }

    // Expand a leading "~" into the user's home directory.
    // KConfig does not do this for us. A relative path like "Pictures"
    // is resolved against the home directory as well, so a half-typed
    // value in the settings field never points at a bogus folder.
    function expandHome(path) {
        if (path.startsWith("~/")) {
            return homePath + path.slice(1)
        }
        if (path !== "" && !path.startsWith("/")) {
            return homePath + "/" + path
        }
        return path
    }

    // ------------------------------------------------------------------
    // D-Bus access to plasmashell
    // ------------------------------------------------------------------
    // plasmashell registers the object /PlasmaShell under the well-known
    // service name "org.kde.plasmashell" (lowercase! it comes from
    // X-DBUS-ServiceName in org.kde.plasmashell.desktop). The interface
    // itself is "org.kde.PlasmaShell" (mixed case).
    //
    // We talk to the bus through the org.kde.plasma.workspace.dbus QML
    // module: SessionBus.asyncCall(dbusMessage) returns a DBusPendingReply
    // QObject whose `finished` signal carries the answer.

    readonly property string shellService: "org.kde.plasmashell"
    readonly property string shellPath: "/PlasmaShell"
    readonly property string shellIface: "org.kde.PlasmaShell"

    // Fire a method call on the PlasmaShell interface.
    // `args` is the list of method arguments; `callback` receives the
    // DBusPendingReply (check reply.isError, read reply.values).
    function callPlasmaShell(member, args, callback) {
        // Build the message with the DBusMessage value-type constructor.
        // Two hard-won details, both verified against a live session bus:
        //   * the constructor MUST be called with `new` — without it the
        //     engine throws "Function can only be called with new.";
        //   * the interface key in the map is "interface", NOT "iface".
        //     (The QML *property* is called `iface`, but the map
        //     constructor reads "interface"; with "iface" the call goes
        //     out with an empty interface and plasmashell answers
        //     "No such method 'wallpaper' in any interface".)
        // The old `{...} as DBus.dbusMessage` coercion is deprecated and
        // silently yields null on this Qt version — do not bring it back.
        const msg = new DBus.dbusMessage({
            service: shellService,
            path: shellPath,
            interface: shellIface,
            member: member,
            arguments: args
        })

        const reply = DBus.SessionBus.asyncCall(msg)
        reply.finished.connect(() => {
            callback(reply)
            // DBusPendingReply is a QObject; release it once we are done
            // or it leaks one per call.
            reply.destroy()
        })
    }

    // Ask plasmashell which wallpaper screen 0 currently shows and update
    // our state from the answer.
    function fetchCurrentWallpaper() {
        callPlasmaShell("wallpaper", [0], reply => {
            if (reply.isError) {
                // There is nothing sensible to fall back to (parsing
                // plasmashell's config files would depend on an internal
                // layout we do not want to rely on), so just log it and
                // keep the previous state. The startup retry timer will
                // try again in a few seconds.
                console.warn("wallpaperpicker: wallpaper() failed:",
                             reply.error.message)
                return
            }
            // The a{sv} reply arrives as a JS object, but every value in
            // it is wrapped in a QDBusVariant (that is what the "v" in
            // "a{sv}" means on the wire); unwrapVariant() gets the real
            // value out. Without this, params.Image is a wrapper object
            // and the preview stays empty.
            const params = reply.values[0] || {}
            const plugin = unwrapVariant(params.wallpaperPlugin)
            const image = unwrapVariant(params.Image)
            if (typeof plugin === "string" && plugin !== "") {
                wallpaperPlugin = plugin
            }
            // The image wallpaper plugin stores the file in "Image", as a
            // file:// URL. Keep currentWallpaper as a plain local path so
            // it compares equal to FolderListModel's "filePath" role —
            // the grid highlight relies on that equality.
            if (typeof image === "string" && image !== "") {
                currentWallpaper = urlToLocalPath(image)
            }
        })
    }

    // Unwrap a QDBusVariant (the a{sv} value wrapper) to its plain value.
    // Values that are not wrapped (strings, numbers, lists, ...) pass
    // through unchanged.
    function unwrapVariant(v) {
        if (v !== null && typeof v === "object" && v.value !== undefined) {
            return v.value
        }
        return v
    }

    // Apply `localPath` (a plain filesystem path, e.g. from the grid or
    // the auto-change timer) as the wallpaper of screen 0, keeping the
    // current plugin and all of its other settings (fill mode, blur, ...).
    function applyWallpaper(localPath) {
        // The image plugin's "Image" key holds a file:// URL (that is how
        // it is stored in the wallpaper plugin's config), so convert the
        // local path first. Qt.resolvedUrl() percent-encodes as needed.
        const imageUrl = Qt.resolvedUrl(localPath).toString()
        callPlasmaShell("setWallpaper",
                        [wallpaperPlugin, { "Image": imageUrl }, 0],
                        reply => {
            if (reply.isError) {
                console.warn("wallpaperpicker: setWallpaper() failed:",
                             reply.error.message)
                // TODO: surface a KNotification to the user here.
            } else {
                // Store the local path (not the URL) — see
                // fetchCurrentWallpaper() for why.
                currentWallpaper = localPath
            }
        })
    }

    // Keep the preview in sync when the wallpaper changes from anywhere
    // (right-click desktop > Change Wallpaper, another widget, ...).
    //
    // SignalWatcher API (plasma-workspace, components/dbus): the watcher
    // connects to ALL signals of the given service/path/interface and,
    // for each incoming signal, looks up a member function of the WATCHER
    // OBJECT ITSELF (not of the QML root!) named "dbus" + <signal name>,
    // then calls it with the signal's arguments. So the handler is a plain
    // function with a "dbus" prefix declared inside the SignalWatcher
    // block — NOT an on<Signal> handler (the onReceivedSignal slot is
    // private). Verified at runtime: with the function on the root item
    // instead, the signal is dropped with a "No signal handler" warning.
    // Signals without a matching dbus* function are ignored, which is
    // fine: we only implement the one we need.
    DBus.SignalWatcher {
        // busType defaults to the session bus, where plasmashell lives.
        service: root.shellService
        path: root.shellPath
        iface: root.shellIface
        enabled: true

        // Handler for: wallpaperChanged(uint screenNum)
        function dbuswallpaperChanged(screenNum) {
            root.fetchCurrentWallpaper()
        }
    }

    // ------------------------------------------------------------------
    // Wallpaper folder model
    // ------------------------------------------------------------------
    // FolderListModel lists the files of one directory. It lives here (in
    // the root item) rather than inside the grid so that the auto-change
    // timer can pick the next image even while the popup is closed.
    //
    // `folder` is a QUrl; the model reloads automatically when the
    // directory changes (e.g. the user picks a new one in the settings).

    // The folder the model is looking at.
    //
    // Kept as a property (instead of binding the model's `folder` directly
    // to configuredDir) so that refreshWallpaperModel() can briefly clear
    // it and restore it to force a re-scan — the model's `folder` stays
    // bound to this property the whole time, so it still follows setting
    // changes made in the config UI. (Not `readonly` for that reason.)
    //
    // FolderListModel.folder is a QUrl, and configuredDir is a plain path,
    // so convert with Qt.resolvedUrl() (Qt 6 has no Qt.urlFromLocalFile).
    // Two guards:
    //   * an empty configuredDir must not reach resolvedUrl — it would
    //     return the URL of THIS QML file, and the model would list the
    //     ui/ directory as if it were wallpapers;
    //   * a plain absolute path resolves to the expected file:// URL
    //     (verified: Qt.resolvedUrl("/home/x") -> "file:///home/x").
    property url modelFolder: configuredDir !== ""
        ? Qt.resolvedUrl(configuredDir)
        : ""

    // FolderListModel has NO refresh() method (only get/indexOf/isFolder),
    // and its setFolder() is a no-op when given the same URL (see
    // QQuickFolderListModel::setFolder). To force a re-scan we therefore
    // clear the folder and set it again. (The model also updates on its
    // own via QFileSystemWatcher when files change; this is the manual
    // "just in case" re-scan behind the header's refresh button.)
    function refreshWallpaperModel() {
        // 1) Clear the folder: the model drops all entries.
        modelFolder = ""
        // 2) Re-apply the configured folder. Since the model's folder was
        //    just emptied, setFolder() takes effect and re-scans.
        // 3) Use Qt.binding() instead of a plain value: the assignment in
        //    step 1 broke this property's binding, so this re-establishes
        //    it and modelFolder keeps following configuredDir (i.e. folder
        //    changes made later in the settings dialog still apply).
        modelFolder = Qt.binding(function() {
            return root.configuredDir !== ""
                ? Qt.resolvedUrl(root.configuredDir)
                : ""
        })
    }

    FolderListModel {
        id: wallpaperModel
        folder: root.modelFolder
        nameFilters: [ "*.jpg", "*.jpeg", "*.png", "*.svg", "*.webp",
                       "*.bmp", "*.gif", "*.avif", "*.tiff" ]
        sortField: FolderListModel.Name
        showDirs: false
    }

    // ------------------------------------------------------------------
    // Auto-change timer
    // ------------------------------------------------------------------
    // changeIntervalMinutes == 0 disables the feature entirely.
    // We also require at least two images: cycling a single wallpaper is
    // pointless.

    Timer {
        id: autoChangeTimer
        interval: root.changeIntervalMinutes * 60 * 1000
        repeat: true
        running: root.changeIntervalMinutes > 0 && wallpaperModel.count > 1

        onTriggered: {
            const count = wallpaperModel.count
            if (count === 0) {
                return
            }

            let nextIndex
            if (root.randomOrder) {
                // Random pick, trying to avoid an immediate repeat.
                do {
                    nextIndex = Math.floor(Math.random() * count)
                } while (count > 1 && nextIndex === lastAutoIndex)
            } else {
                // Sequential, wrapping around at the end of the list.
                nextIndex = (lastAutoIndex + 1) % count
            }
            lastAutoIndex = nextIndex

            // FolderListModel role "filePath" is the absolute file path.
            applyWallpaper(wallpaperModel.get(nextIndex, "filePath"))
        }
    }
    property int lastAutoIndex: -1

    // ------------------------------------------------------------------
    // Tooltips / status
    // ------------------------------------------------------------------

    // Shown when hovering the compact preview.
    toolTipMainText: i18n("Wallpaper Picker")
    toolTipSubText: root.currentWallpaper
        ? i18n("Current: %1", fileNameOnly(root.currentWallpaper))
        : i18n("No wallpaper loaded")

    function fileNameOnly(path) {
        const idx = path.lastIndexOf("/")
        return idx >= 0 ? path.slice(idx + 1) : path
    }

    // ------------------------------------------------------------------
    // Context menu
    // ------------------------------------------------------------------
    // Declarative Plasma 6 actions (replaces the old setAction() calls).
    // "configure" is provided automatically by the shell because we ship
    // contents/config/; the entries below are additional.

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: i18n("Change Now")
            icon.name: "view-refresh"
            onTriggered: {
                // Pick the next image the same way the timer does.
                const count = wallpaperModel.count
                if (count > 0) {
                    let nextIndex
                    if (root.randomOrder) {
                        do {
                            nextIndex = Math.floor(Math.random() * count)
                        } while (count > 1 && nextIndex === root.lastAutoIndex)
                    } else {
                        nextIndex = (root.lastAutoIndex + 1) % count
                    }
                    root.lastAutoIndex = nextIndex
                    root.applyWallpaper(wallpaperModel.get(nextIndex, "filePath"))
                }
            }
        },
        PlasmaCore.Action {
            text: i18n("Open Wallpaper Folder")
            icon.name: "folder-pictures"
            onTriggered: {
                // xdg-open works on both X11 and Wayland.
                // TODO: use KIO / org.kde.kio for a more integrated open.
                // (Qt 6 has no Qt.urlFromLocalFile — Qt.resolvedUrl()
                // converts the plain path to the file:// URL we need.)
                if (root.configuredDir !== "") {
                    Qt.openUrlExternally(Qt.resolvedUrl(root.configuredDir))
                }
            }
        }
    ]

    // ------------------------------------------------------------------
    // Compact representation: the panel preview
    // ------------------------------------------------------------------
    // The framework injects a `plasmoidItem` property into this component
    // (see AppletQuickItem::createCompactRepresentationItem in
    // plasma-framework) — we declare it so QML can type it.

    compactRepresentation: Item {
        id: compactPreview
        property PlasmoidItem plasmoidItem

        // Orientation comes from Plasmoid.formFactor — NOT from our own
        // size. Deriving it from height/width (the old `height >= width`
        // test) put our own size into the Layout hints below, and the
        // hints feed back into the size the panel gives us: the panel's
        // GridLayout then oscillates forever ("possible polish() loop"
        // warnings, hundreds per minute). formFactor is fixed for the
        // widget's lifetime, so the hints can never feed back.
        //
        // The panel thickness: the dimension we must fit. On a horizontal
        // panel (top/bottom) that is our height; on a vertical panel
        // (left/right) it is our width. On the desktop (Planar form
        // factor) we behave like a horizontal panel.
        readonly property bool horizontal:
            Plasmoid.formFactor !== PlasmaCore.Types.Vertical
        readonly property real thickness: horizontal ? height : width
        // Cap the long side at 3x the thickness so very wide wallpapers
        // do not take over the whole panel. Adjust or remove to taste.
        readonly property real maxLength: thickness * 3

        // Panel size hints.
        //
        // The framework propagates the Layout.* properties of the
        // *current* representation to the AppletQuickItem, and the panel
        // uses those to size the applet (see
        // AppletQuickItemPrivate::connectLayoutAttached in
        // plasma-framework). On a horizontal panel the panel already
        // fixes our height to its thickness, so we only request a width
        // (and vice versa on a vertical panel).
        //
        // Feedback-freedom: `horizontal` comes from formFactor (fixed),
        // `thickness` from the dimension the panel controls, and
        // previewImage's aspect from the wallpaper file — none of these
        // depend on the size the hints produce, so the values are stable
        // and the panel's layout converges.
        Layout.minimumWidth: compactPreview.horizontal ? previewImage.width : 0
        Layout.preferredWidth: compactPreview.horizontal ? previewImage.width : 0
        Layout.minimumHeight: compactPreview.horizontal ? 0 : previewImage.height
        Layout.preferredHeight: compactPreview.horizontal ? 0 : previewImage.height

        // Rounded frame around the panel preview: 4px corner radius and a
        // subtle 1px border in the theme's muted text color.
        Rectangle {
            id: previewFrame
            anchors.centerIn: parent

            // Same fit-by-height sizing as the image inside (see below);
            // the frame must match it exactly so the border hugs the
            // picture and the Layout hints below stay correct.
            readonly property real aspect:
                previewImage.sourceSize.height > 0
                    ? previewImage.sourceSize.width / previewImage.sourceSize.height
                    : 1
            width: compactPreview.horizontal
                ? Math.min(compactPreview.thickness * aspect, compactPreview.maxLength)
                : compactPreview.thickness
            height: compactPreview.horizontal
                ? compactPreview.thickness
                : Math.min(compactPreview.thickness * aspect, compactPreview.maxLength)

            radius: 4
            clip: true
            color: "transparent"

            Image {
                id: previewImage
                anchors.fill: parent

                // FIT BY HEIGHT: scale so the image's height equals the
                // panel thickness and the width follows the wallpaper's
                // aspect ratio (on vertical panels the roles swap).
                fillMode: Image.PreserveAspectFit
                smooth: true
                source: root.currentWallpaper

                // Only draw once actually loaded.
                visible: status === Image.Ready
            }

            // Rounded border overlay: a Rectangle's own border is painted
            // underneath its children, so the image would cover it — the
            // border has to live in a transparent rectangle placed AFTER
            // the image. Kept deliberately subtle: 1px in a faded
            // (35% alpha) version of the theme's muted text color.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: 1
                border.color: Qt.alpha(Kirigami.Theme.disabledTextColor, 0.35)
            }
        }

        // Fallback icon while no wallpaper is loaded / on error.
        Kirigami.Icon {
            anchors.centerIn: parent
            // Fit the panel thickness. (Kirigami 6 icons have no `size`
            // property — size them with width/height.)
            width: compactPreview.thickness
            height: compactPreview.thickness
            source: "preferences-desktop-wallpaper"
            visible: previewImage.status !== Image.Ready
        }

        // Toggle the popup on click — mirrors what the shell's own
        // DefaultCompactRepresentation.qml does (including the
        // wasExpanded-on-press trick and the middle-click hook).
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true

            // Capture the state at press time so a state change between
            // press and release (e.g. the shell's expandedSync timer)
            // cannot cause a double toggle.
            property bool wasExpanded: false
            onPressed: wasExpanded = plasmoidItem.expanded
            onClicked: mouse => {
                if (mouse.button === Qt.MiddleButton) {
                    Plasmoid.secondaryActivated()
                } else {
                    plasmoidItem.expanded = !wasExpanded
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // Full representation: the wallpaper grid (popup content)
    // ------------------------------------------------------------------
    // The shell sizes the popup from our implicitWidth/implicitHeight, so
    // we compute them from the grid's needs (see WallpaperGrid.qml).
    // On a desktop containment this item is simply the widget content.

    fullRepresentation: Item {
        id: fullPopup

        // The shell sizes the popup window from our implicitWidth
        // (CompactApplet.qml -> AppletPopup mainItem); AppletPopup adds
        // its own background padding around it, and the window is
        // manually resizable, so exact width matching is not required.
        implicitWidth: grid.implicitWidth
        implicitHeight: headerRow.implicitHeight + Kirigami.Units.smallSpacing
                        + grid.implicitHeight + 2 * Kirigami.Units.largeSpacing

        ColumnLayout {
            anchors.fill: parent
            spacing: Kirigami.Units.smallSpacing

            // Header with the title and a refresh button.
            RowLayout {
                id: headerRow
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Heading {
                    level: 3
                    text: i18n("Wallpapers")
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }

                PlasmaComponents.ToolButton {
                    // Same icon the shell's context-menu "Configure..."
                    // action uses.
                    icon.name: "configure"
                    // The shell provides the configure action (we ship
                    // contents/config/); trigger it from here too.
                    onClicked: Plasmoid.internalAction("configure").trigger()

                    PlasmaComponents.ToolTip.text: i18n("Settings")
                    PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                    PlasmaComponents.ToolTip.visible: hovered && PlasmaComponents.ToolTip.text.length > 0
                }

                PlasmaComponents.ToolButton {
                    icon.name: "view-refresh"
                    onClicked: root.refreshWallpaperModel()

                    // Plasma buttons have no toolTipText property. The
                    // tooltip comes from the ToolTip attached type,
                    // accessed qualified through the PlasmaComponents
                    // module (same pattern as the kdeconnect applet) —
                    // this gives the Plasma-themed tooltip without
                    // importing QtQuick.Controls unqualified.
                    PlasmaComponents.ToolTip.text: i18n("Rescan folder")
                    PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                    PlasmaComponents.ToolTip.visible: hovered && PlasmaComponents.ToolTip.text.length > 0
                }
            }

            WallpaperGrid {
                id: grid
                Layout.fillWidth: true
                Layout.fillHeight: true

                model: wallpaperModel
                currentWallpaper: root.currentWallpaper

                // A tile was clicked: apply it and close the popup.
                onWallpaperChosen: path => {
                    root.applyWallpaper(path)
                    root.expanded = false
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // Initialization
    // ------------------------------------------------------------------
    Component.onCompleted: {
        // Ask for the current wallpaper.
        fetchCurrentWallpaper()
    }

    // Retry the initial fetch a few seconds after startup in case
    // plasmashell's D-Bus name was not registered yet when we first
    // asked (e.g. the widget was loaded very early during login).
    Timer {
        id: startupRetryTimer
        interval: 3000
        running: true
        onTriggered: {
            if (root.currentWallpaper === "") {
                fetchCurrentWallpaper()
            }
        }
    }
}
