/*
    SPDX-FileCopyrightText: 2014-2015 Eike Hein <hein@kde.org>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick
import QtQml 

import org.kde.plasma.plasmoid 
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components as PlasmaComponents
import org.kde.config // for KAuthorized
import org.kde.kirigami as Kirigami

import org.kde.private.desktopcontainment.folder  as Folder

FocusScope {
    id: folderViewLayerComponent

    property var sharedActions: ["newMenu", "paste", "undo", "refresh", "emptyTrash"]
    property Component folderViewDialogComponent: Qt.createComponent("FolderViewDialog.qml", Qt.Asynchronous, root)

    property Item view: folderView
    property Item label: null
    property int labelHeight: Kirigami.Units.iconSizes.sizeForLabels
        + (root.isPopup ? (Kirigami.Units.smallSpacing * 2) : 0)

    property alias model: folderView.model
    property alias overflowing: folderView.overflowing
    property alias flow: folderView.flow

    property string resolution: Math.round(root.screenGeometry.width) + "x" + Math.round(root.screenGeometry.height)

    readonly property bool lockedByKiosk: !KAuthorized.authorize("editable_desktop_icons")

    // org.kde.trans: true while the view is being restored from its configuration.
    // The write-back handlers below must not run during that phase - see the note on
    // viewPropertiesMenu.Component.onCompleted.
    property bool _loadingConfig: true

    // org.kde.trans: true while the "Sort by Most Used" toggle is itself changing the
    // built-in sort mode, so the write-back handler below does not treat that programmatic
    // change as a user picking another sort order and switch the option straight back off.
    property bool applyingMostUsedSort: false

    focus: true

    function updateContextualActions() {
        folderView.model.updateActions();

        for (let i = 0, len = sharedActions.length; i < len; i++) {
            const actionName = sharedActions[i];
            const appletAction = Plasmoid.internalAction(actionName);
            if (appletAction) {
                modelAction = folderView.model.action(actionName);
                appletAction.text = modelAction.text;
                appletAction.enabled = modelAction.enabled;
                appletAction.visible = modelAction.visible;
            }
        }
    }

    function cancelRename() {
        folderView.cancelRename();
    }

    function goHome() {
        if (folderView.url !== Plasmoid.configuration.url) {
            folderView.url = Qt.binding(() => Plasmoid.configuration.url);
            folderView.history = [];
            folderView.updateHistory();
        }
    }

    Binding {
        target: Plasmoid
        property: "title"
        value: folderViewLayerComponent.fenceTitle
        restoreMode: Binding.RestoreBinding
    }

    Folder.LabelGenerator {
        id: labelGenerator

        folderModel: folderView.model
        rtl: (Qt.application.layoutDirection === Qt.RightToLeft)
        labelMode: Plasmoid.configuration.labelMode || (isContainment ? 0 : 1)
        labelText: Plasmoid.configuration.labelText
    }

    // org.kde.trans: a fence is a window onto one folder, and the stock label modes
    // read like a location bar - mode 1 renders a "friendly" path relative to the
    // closest Places entry, mode 2 the whole path. Neither is what a title should say,
    // so show only the last component of the URL and keep the two modes that carry a
    // meaning of their own: 0 (no label) and 3 (the user's own text).
    readonly property string fenceTitle: {
        const mode = Plasmoid.configuration.labelMode;

        if (mode === 0) {
            return "";
        }
        if (mode === 3) {
            return Plasmoid.configuration.labelText || "";
        }

        // FolderModel.url is a plain string, so the leaf of the path is cut out by hand.
        let location = folderView.url;
        location = (location === undefined || location === null) ? "" : String(location);

        const fragment = location.indexOf("#");
        if (fragment !== -1) {
            location = location.substring(0, fragment);
        }
        const query = location.indexOf("?");
        if (query !== -1) {
            location = location.substring(0, query);
        }
        while (location.length > 0 && location.endsWith("/")) {
            location = location.substring(0, location.length - 1);
        }

        const slash = location.lastIndexOf("/");
        let leaf = slash === -1 ? "" : location.substring(slash + 1);

        // org.kde.trans: a leading dot is filesystem bookkeeping, not something worth
        // putting in a title, so ".config" is titled "config". A name that is only a dot
        // keeps it, and a custom title (mode 3) is never touched.
        if (leaf.length > 1 && leaf.startsWith(".")) {
            leaf = leaf.substring(1);
        }

        // desktop:/ and friends have no usable leaf - fall back to whatever Plasma
        // makes of the URL ("Desktop", a pretty remote name, ...).
        return leaf.length > 0 ? leaf : labelGenerator.displayLabel;
    }

    Folder.ViewPropertiesMenu {
        id: viewPropertiesMenu

        showLayoutActions: !isPopup
        // org.kde.trans: icons can be dragged in this applet too (not only in a
        // containment), so the "Lock Icons" toggle has to be offered here as well.
        showLockAction: true
        showIconSizeActions: !root.useListViewMode

        lockedEnabled: !lockedByKiosk

        // org.kde.trans: every handler below mirrors a menu change into the applet
        // configuration. They are suppressed while _loadingConfig is true, otherwise the
        // initial restore in Component.onCompleted would persist whatever the properties
        // happened to read at load time - which turns a temporarily unreadable config
        // group into permanently reset settings.
        onArrangementChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.arrangement = arrangement;
            }
        }

        onAlignmentChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.alignment = alignment;
            }
        }

        onPreviewsChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.previews = previews;
            }
        }

        onLockedChanged: {
            if (!lockedByKiosk && !folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.locked = locked;
            }
        }

        onSortModeChanged: {
            // org.kde.trans: picking a real sort order deactivates the use-count
            // ranking, because the native model sorting has priority over it - only
            // "Unsorted" lets the fence order its icons by itself.
            if (sortMode !== -1 && iconState.sortMostUsed
                && !folderViewLayerComponent.applyingMostUsedSort) {
                mostUsedAction.checked = false;
                iconState.sortMostUsed = false;
                Plasmoid.configuration.sortMostUsed = "";
            }
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.sortMode = sortMode;
            }
        }

        onSortDescChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.sortDesc = sortDesc;
            }
        }

        onSortDirsFirstChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.sortDirsFirst = sortDirsFirst;
            }
        }

        onIconSizeChanged: {
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.iconSize = iconSize;
            }
        }

        Component.onCompleted: {
            arrangement = Plasmoid.configuration.arrangement;
            alignment = Plasmoid.configuration.alignment;
            previews = Plasmoid.configuration.previews;
            locked = Plasmoid.configuration.locked || lockedByKiosk;
            sortMode = Plasmoid.configuration.sortMode;
            sortDesc = Plasmoid.configuration.sortDesc;
            sortDirsFirst = Plasmoid.configuration.sortDirsFirst;
            iconSize = Plasmoid.configuration.iconSize;
        }
    }
    
    /*NEW*/
    PlasmaComponents.Label {
        id:warningicons
        text: i18n("Icons are hidden, double click to show again")
        visible: !plasmoid.configuration.iconsHidden && plasmoid.configuration.warningHidden
    }/*NEW*/

    PlasmaComponents.Label {
        anchors.fill: parent

        text: folderView.errorString

        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.Wrap
    }

    Connections {
        target: root

        function onExpandedChanged() {
            if (root.isPopup) {
                if (root.expanded) {
                    folderView.currentIndex = -1;
                    folderView.forceActiveFocus();
                    folderView.positionViewAtBeginning();
                } else {
                    goHome();

                    folderView.currentIndex = -1;
                    folderView.model.clearSelection();
                    folderView.cancelRename();
                }
            }
        }
    }

    function getPositions() {
        let allPositions;
        try {
            allPositions = JSON.parse(Plasmoid.configuration.positions);
        } catch (err) {
            allPositions = {};
            allPositions[resolution] = Plasmoid.configuration.positions;
        }
        return allPositions[resolution] || "";
    }

    function savePositions(positions) {
        let allPositions;
        try {
            allPositions = JSON.parse(Plasmoid.configuration.positions);
        } catch (err) {
            allPositions = {};
        }
        allPositions[resolution] = positions;
        Plasmoid.configuration.positions = JSON.stringify(allPositions, Object.keys(allPositions).sort());
    }

    Connections {
        target: Plasmoid.configuration

        function onArrangementChanged() {
            viewPropertiesMenu.arrangement = Plasmoid.configuration.arrangement;
        }

        function onAlignmentChanged() {
            viewPropertiesMenu.alignment = Plasmoid.configuration.alignment;
        }

        function onLockedChanged() {
            viewPropertiesMenu.locked = Plasmoid.configuration.locked;
        }

        function onSortModeChanged() {
            folderView.sortMode = Plasmoid.configuration.sortMode;
            viewPropertiesMenu.sortMode = Plasmoid.configuration.sortMode;
        }

        function onSortDescChanged() {
            viewPropertiesMenu.sortDesc = Plasmoid.configuration.sortDesc;
        }

        function onSortDirsFirstChanged() {
            viewPropertiesMenu.sortDirsFirst = Plasmoid.configuration.sortDirsFirst;
        }

        function onIconSizeChanged() {
            viewPropertiesMenu.iconSize = Plasmoid.configuration.iconSize;
        }

        function onPositionsChanged() {
            // org.kde.trans: `positions` in the applet's General group is written by the
            // C++ Folder.Positioner itself (JSON keyed by screen resolution) - the QML
            // Positioner in this Plasma version has no `positions` property, so assigning
            // to folderView.positions here would only raise a TypeError on every save.
        }
    }

    // org.kde.trans: the in-memory store for everything kept per icon (manual order,
    // use counters). It is read from the configuration once per plasmashell session
    // and wiped from disk again straight away - see ui/IconState.qml.
    IconState {
        id: iconState
        config: Plasmoid.configuration
    }

    // org.kde.trans: the use-count ranking lives next to the "Icons" submenu at the
    // root of the context menu. It cannot go inside the native "Sort By" submenu:
    // ViewPropertiesMenu builds that QMenu in C++ and QMenu::actions() is not
    // invokable from QML, so the submenu can neither be enumerated nor addressed.
    PlasmaCore.Action {
        id: mostUsedAction

        text: i18n("Sort by Most Used")
        icon.name: "view-sort-descending"
        checkable: true

        onToggled: {
            if (lockedByKiosk || folderViewLayerComponent._loadingConfig) {
                return;
            }
            iconState.sortMostUsed = checked;
            Plasmoid.configuration.sortMostUsed = checked ? "true" : "";

            // Ranking only has priority over the built-in sorting while that sorting is
            // "Unsorted", so switching here also switches the menu; the previous mode is
            // remembered and put back when the option is turned off again.
            folderViewLayerComponent.applyingMostUsedSort = true;
            if (checked) {
                Plasmoid.configuration.mostUsedPrevSort = String(viewPropertiesMenu.sortMode);
                viewPropertiesMenu.sortMode = -1;
            } else {
                var prev = parseInt(Plasmoid.configuration.mostUsedPrevSort, 10);
                viewPropertiesMenu.sortMode =
                    (prev === prev && prev !== -1) ? prev : 0 /* Name */;
                Plasmoid.configuration.mostUsedPrevSort = "";
            }
            folderViewLayerComponent.applyingMostUsedSort = false;

            folderView.applyPolicy();
        }
    }

    FolderView {
        id: folderView

        anchors.left: parent.left
        anchors.top: parent.top
        // org.kde.trans: the title bar is a separate band, not text floating over the
        // icons, so the grid starts one spacing below it.
        anchors.topMargin: folderViewLayerComponent.label !== null
            ? (folderViewLayerComponent.label.height
                + (folderViewLayerComponent.label.visible ? Kirigami.Units.smallSpacing : 0))
            : 0
        anchors.right: parent.right
        anchors.bottom: parent.bottom

        focus: true
        isRootView: true
        iconState: iconState

        url: Plasmoid.configuration.url
        // org.kde.trans: do not force-lock a plain (non-containment) applet - the
        // positioner persists icon positions in the applet's own config group, so manual
        // reordering works here too and is only disabled by "Lock Icons" or kiosk.
        locked: (Plasmoid.configuration.locked || lockedByKiosk)
        positionerApplet: Plasmoid
        filterMode: Plasmoid.configuration.filterMode
        filterPattern: Plasmoid.configuration.filterPattern
        filterMimeTypes: Plasmoid.configuration.filterMimeTypes
        showHiddenFiles: Plasmoid.configuration.showHiddenFiles

        flow: (Plasmoid.configuration.arrangement === 0) ? GridView.FlowLeftToRight : GridView.FlowTopToBottom
        layoutDirection: (Plasmoid.configuration.alignment === 0) ? Qt.LeftToRight : Qt.RightToLeft

        onSortModeChanged: {
            // org.kde.trans: suppressed during the initial restore, see _loadingConfig.
            if (!folderViewLayerComponent._loadingConfig) {
                Plasmoid.configuration.sortMode = sortMode;
            }
        }

        // onPositionsChanged: {
        //     saveTimer.restart()
        // }

        // onPerStripeChanged: {
        //     folderView.positions = getPositions();
        // }

        // Timer {
        //     id: saveTimer
        //     interval: Kirigami.Units.humanMoment
        //     // onTriggered: savePositions(folderView.positions)
        // }

        Component.onCompleted: {
            folderView.sortMode = Plasmoid.configuration.sortMode;
            // folderView.positions = getPositions();
        }
    }

    Component {
        id: labelComponent

        Item {
            id: label

            // If we bind height to visible, it will be invisible initially (since "visible"
            // propagates recursively) and that confuses the Label, hence the temp property.
            // readonly property bool active: (Plasmoid.configuration.labelMode !== 0)
            /*NEW*/
            readonly property bool active: (plasmoid.configuration.labelMode !== 0 && !warningicons.visible)
/*NEW*/

            readonly property bool showPin: root.isPopup && root.compactRepresentationItem && root.compactRepresentationItem.visible

            width: parent.width
            // org.kde.trans: the band has to be taller than the caption. labelHeight is a
            // fixed icon-size constant, and with font scaling or tall fonts the text's own
            // line height exceeds it, so the glyphs spilled out of the darker rectangle.
            // Grow the band to the rendered text plus a spacing above and below instead.
            height: active ? Math.max(labelHeight, Math.round(text.contentHeight) + Kirigami.Units.smallSpacing * 2) : 0

            visible: plasmoid.configuration.showTitle? active : false

            property Item windowPin: null
            property Item homeButton: null

            onVisibleChanged: {
                if (root.isPopup && !visible) {
                    root.hideOnWindowDeactivate = true;
                }
            }

            onShowPinChanged: {
                if (!windowPin && showPin) {
                    windowPin = windowPinComponent.createObject(label);
                } else if (windowPin) {
                    windowPin.destroy();
                    windowPin = null;
                }
            }

            Connections {
                target: folderView

                function onUrlChanged() {
                    if (!label.homeButton && folderView.url !== Plasmoid.configuration.url) {
                        label.homeButton = homeButtonComponent.createObject(label);
                    } else if (label.homeButton && folderView.url === Plasmoid.configuration.url) {
                        label.homeButton.destroy();
                    }
                }
            }

            // org.kde.trans: the band the title sits in, drawn a little less transparent
            // than the fence body so the two read as separate surfaces. The alpha is the
            // one that composites on top of the body rectangle in main.qml to exactly
            // 15% more opacity than the body itself (0 over an already opaque body).
            Rectangle {
                id: titleBarBackground

                anchors.fill: parent
                z: -1

                color: plasmoid.configuration.userdefinedback && !plasmoid.configuration.usethemebackcolor
                    ? (plasmoid.configuration.usercolor || "black")
                    : Kirigami.Theme.backgroundColor

                opacity: {
                    const body = plasmoid.configuration.userdefinedback
                        ? Math.max(0, Math.min(1, plasmoid.configuration.opacityslider / 100))
                        : 0;
                    if (body >= 1) {
                        return 0;
                    }
                    return 1 - (1 - Math.min(1, body + 0.15)) / (1 - body);
                }
            }

            PlasmaComponents.Label {
                id: text

                anchors {
                    left: label.homeButton ? label.homeButton.right : parent.left
                    right: label.windowPin ? label.windowPin.left : parent.right
                    margins: Kirigami.Units.smallSpacing
                }
                height: parent.height

                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideMiddle
                text: folderViewLayerComponent.fenceTitle
                font.underline: labelMouseArea.containsMouse
            }

            MouseArea {
                id: labelMouseArea
                anchors {
                    top: text.top
                    horizontalCenter: text.horizontalCenter
                }
                width: text.contentWidth
                height: text.contentHeight
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor

                onClicked: {
                    Folder.AppLauncher.openUrl(folderView.url)
                }
            }

            Component {
                id: windowPinComponent

                PlasmaComponents.ToolButton {
                    id: windowPin

                    anchors.right: parent.right

                    visible: label.showPin

                    width: root.isPopup ? Math.round(Kirigami.Units.gridUnit * 1.25) : 0
                    height: width
                    checkable: true
                    icon.name: "window-pin"
                    onCheckedChanged: root.hideOnWindowDeactivate = !checked
                }
            }

            Component {
                id: homeButtonComponent

                PlasmaComponents.ToolButton {
                    id: homeButton

                    anchors.left: parent.left

                    visible: root.isPopup && folderView.url !== Plasmoid.configuration.url

                    width: root.isPopup ? Math.round(Kirigami.Units.gridUnit * 1.25) : 0
                    height: width
                    icon.name: "go-home"

                    onClicked: goHome()
                }
            }

            Component.onCompleted: {
                if (root.showPin) {
                    windowPin = windowPinComponent.createObject(label);
                }
            }
        }
    }


    PlasmaCore.Action {
        id: viewPropertiesAction
        text: i18n("Icons")
        icon.name: "view-list-icons"
        menu: viewPropertiesMenu.menu
    }
    PlasmaCore.Action {
        id: actionSeparator
        isSeparator: true
    }

    Component.onCompleted: {
        if (!isContainment) {
            label = labelComponent.createObject(folderViewLayerComponent);
        }

        for (let i = 0, len = sharedActions.length; i < len; i++) {
            const actionName = sharedActions[i];
            const modelAction = folderView.model.action(actionName);
            Plasmoid.contextualActions.push(modelAction)
            if (actionName === "newMenu") {
                Plasmoid.contextualActions.push(viewPropertiesAction)
                // org.kde.trans: pushed in the same pass as the "Icons" entry, which is
                // the moment the Plasma menu adaptor picks the list up.
                Plasmoid.contextualActions.push(mostUsedAction)
            }
        }

        Plasmoid.contextualActions.push(actionSeparator);

        Plasmoid.contextualActionsAboutToShow.connect(updateContextualActions);
        Plasmoid.contextualActionsAboutToShow.connect(folderView.model.clearSelection);

        // org.kde.trans: pull the per-icon state of this session out of the
        // configuration and immediately drop the on-disk copy again. Everything that
        // survives a remount or a vanished share does so from memory now; after a
        // restart an icon that is no longer remembered simply sorts as a new one.
        iconState.load(Plasmoid.configuration);
        mostUsedAction.checked = iconState.sortMostUsed;

        Qt.callLater(folderView.applyPolicy);

        // org.kde.trans: from here on every change is a real user action, so the
        // configuration write-back handlers are enabled. The flag deliberately stays
        // set until the last load-time write above: writing `checked` on a QAction
        // emits toggled() synchronously, and that handler reaches into libfolderplugin,
        // whose menu actions are still being constructed while this component is being
        // finalized - dereferencing them there segfaults plasmashell.
        _loadingConfig = false;
    }
}
