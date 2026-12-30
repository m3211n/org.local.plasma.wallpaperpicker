/*
    SPDX-License-Identifier: LGPL-2.0-or-later

    WallpaperGrid — the tile grid shown in the popup (fullRepresentation).

    Driven by a FolderListModel (see main.qml). Each tile is a thumbnail
    with the file name underneath; the tile that matches the current
    wallpaper is highlighted. Clicking a tile emits wallpaperChosen(path).

    Layout model
    ------------
    A fixed square tile size (128x128) with a fixed number of columns. The grid
    scrolls vertically once there are more rows than fit. The
    implicitWidth/implicitHeight are computed from that, so the shell can
    size the popup window (CompactApplet.qml reads them).
*/

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami

Item {
    id: gridRoot

    // The FolderListModel from main.qml.
    property var model: null

    // Absolute path of the current wallpaper, used for the highlight.
    property string currentWallpaper: ""

    // Emitted when the user clicks a tile; `path` is the absolute file path.
    signal wallpaperChosen(string path)

    // ------------------------------------------------------------------
    // Sizing
    // ------------------------------------------------------------------
    // Square tiles: the cached preview is 128px tall with a proportional
    // width, and each tile crops it to a centered 128x128 square.
    readonly property int tileSizeWidth: 128
    readonly property int tileSizeHeight: 128
    readonly property int tileSpacing: Kirigami.Units.smallSpacing
    readonly property int columns: 4
    // How many rows are visible before we start scrolling.
    readonly property int visibleRows: 3

    readonly property int tileCellHeight: tileSizeHeight + Kirigami.Units.smallSpacing + Kirigami.Theme.smallFont.pixelSize

    // The GridView's content size includes one extra tileSpacing per axis
    // (the right/bottom margin), so the implicit sizes match it exactly:
    //   width  = columns * (tile + spacing) + spacing
    //   height = rows    * (cell + spacing) + spacing
    implicitWidth: columns * (tileSizeWidth + tileSpacing) + tileSpacing
    implicitHeight: visibleRows * (tileCellHeight + tileSpacing) + tileSpacing

    // Show a friendly message instead of an empty grid.
    PlasmaComponents.Frame {
        anchors.fill: parent
        visible: gridRoot.model && gridRoot.model.count === 0

        ColumnLayout {
            anchors.centerIn: parent
            // Cap the column at the frame's width so long messages wrap
            // instead of overflowing. (Setting `width` here is fine — the
            // column is anchored, not managed by another layout.)
            width: Math.min(implicitWidth,
                            parent.width - 2 * Kirigami.Units.largeSpacing)
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                Layout.alignment: Qt.AlignHCenter
                source: "folder-pictures"
                // Kirigami 6's Icon has no `size` property, and as a
                // layout child it must not set plain width/height either
                // (qmllint: "undefined behavior") — size it through the
                // Layout attached properties instead.
                Layout.preferredWidth: Kirigami.Units.iconSizes.large
                Layout.preferredHeight: Kirigami.Units.iconSizes.large
            }

            Label {
                Layout.alignment: Qt.AlignHCenter
                // Layout children must size themselves through Layout.*
                // properties, never a plain `width` binding (undefined
                // behaviour; qmllint flags it). fillWidth + the column's
                // width cap above give the label its wrapping width.
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: i18n("No wallpapers found.\nPick a folder in the widget settings.")
            }
        }
    }

    // The scrolling grid.
    //
    // A GridView with a fixed column count is the simplest way to get a
    // tile grid that scrolls vertically. `index` in the delegate is the
    // file's position in the model, so model access is direct.
    //
    // PlasmaComponents.ScrollView (not the plain QtQuick.Controls one)
    // gives the Plasma-themed scrollbars and the standard wheel-scroll
    // behaviour, like the vault applet's list.
    PlasmaComponents.ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        visible: gridRoot.model && gridRoot.model.count > 0
        // (No frame to hide: Plasma's ScrollView draws none by default.)

        // The grid scrolls vertically only; never show a horizontal
        // scrollbar (the window is resizable, so a narrow window would
        // otherwise grow one).
        PlasmaComponents.ScrollBar.horizontal.policy:
            PlasmaComponents.ScrollBar.AlwaysOff

        GridView {
            id: grid
            model: gridRoot.model

            cellWidth: gridRoot.tileSizeWidth + gridRoot.tileSpacing
            cellHeight: gridRoot.tileCellHeight + gridRoot.tileSpacing
            leftMargin: 0
            topMargin: 0
            rightMargin: gridRoot.tileSpacing
            bottomMargin: gridRoot.tileSpacing

            interactive: true
            boundsBehavior: Flickable.StopAtBounds

            delegate: Item {
                id: tile
                width: gridRoot.tileSizeWidth
                height: gridRoot.tileCellHeight

                readonly property string filePath: gridRoot.model.get(index, "filePath")
                readonly property bool isCurrent:
                    filePath.length > 0 && filePath === gridRoot.currentWallpaper

                // Rounded thumbnail, cropped to a centered square.
                Rectangle {
                    id: thumbFrame
                    width: parent.width
                    height: gridRoot.tileSizeHeight
                    radius: Kirigami.Units.smallSpacing
                    clip: true
                    color: Kirigami.Theme.backgroundColor
                    border.width: tile.isCurrent ? 2 : 1
                    border.color: tile.isCurrent
                        // Kirigami 6 property names: `highlightColor` (not
                        // `highlight`) and `disabledTextColor` (not
                        // `faintText`, which is Kirigami 5).
                        ? Kirigami.Theme.highlightColor
                        : Kirigami.Theme.disabledTextColor

                    // Hover feedback: a plain binding plus a Behavior is
                    // all this needs — no State/PropertyChanges machinery
                    // (which qmllint's PropertyChanges parser chokes on).
                    // The forward reference to mouseArea (defined below)
                    // is fine: bindings evaluate lazily.
                    scale: mouseArea.containsMouse ? 1.03 : 1.0
                    Behavior on scale {
                        NumberAnimation {
                            duration: Kirigami.Units.shortDuration
                            easing.type: Easing.OutQuad
                        }
                    }

                    Image {
                        id: thumb
                        anchors.fill: parent
                        source: tile.filePath
                        fillMode: Image.PreserveAspectCrop
                        smooth: true
                        // Per-wallpaper preview cache: decode at 128px
                        // tall (width stays proportional — a zero source
                        // dimension means "scale by aspect") instead of
                        // the full-resolution file, and keep the decoded
                        // pixmaps in Qt's global image cache so revisiting
                        // a tile does not re-decode.
                        sourceSize.height: 128
                        cache: true
                        asynchronous: true
                    }
                }

                // File name under the thumbnail, elided.
                Label {
                    id: nameLabel
                    x: 0
                    y: thumbFrame.height + Kirigami.Units.smallSpacing
                    width: parent.width
                    height: Kirigami.Theme.smallFont.pixelSize
                    text: tile.filePath.split("/").pop()
                    font: Kirigami.Theme.smallFont
                    elide: Text.ElideRight
                    horizontalAlignment: Text.AlignHCenter
                    color: tile.isCurrent
                        ? Kirigami.Theme.highlightColor
                        : Kirigami.Theme.textColor
                }

                // Hover feedback + click.
                MouseArea {
                    id: mouseArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: gridRoot.wallpaperChosen(tile.filePath)
                }
            }
        }
    }
}
