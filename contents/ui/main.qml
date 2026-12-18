/*
    SPDX-FileCopyrightText: 2011-2013 Sebastian Kügler <sebas@kde.org>
    SPDX-FileCopyrightText: 2011-2019 Marco Martin <mart@kde.org>
    SPDX-FileCopyrightText: 2014-2015 Eike Hein <hein@kde.org>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick 2.15
import QtQuick.Layouts 1.15

import org.kde.plasma.plasmoid 2.0
import org.kde.plasma.core as PlasmaCore
import org.kde.ksvg 1.0 as KSvg
import org.kde.kquickcontrolsaddons 2.0 as KQuickControlsAddons
import org.kde.kirigami 2.20 as Kirigami

// import org.kde.private.desktopcontainment.desktop 0.1 as Desktop
import org.kde.private.desktopcontainment.folder as Folder

import org.kde.plasma.private.containmentlayoutmanager 1.0 as ContainmentLayoutManager

import "code/FolderTools.js" as FolderTools

ContainmentItem {
    id: root

    switchWidth: { switchSize(); }
    switchHeight: { switchSize(); }

    // Only exists because the default CompactRepresentation doesn't:
    // - open on drag
    // - allow defining a custom drop handler
    // TODO remove once it gains that feature (perhaps optionally?)
    compactRepresentation: (isFolder && !isContainment) ? compactRepresentation : null

    /*NEW...*/
    //objectName: isFolder ? "folder" : "desktop"
    objectName:"folder"
    Plasmoid.backgroundHints: Plasmoid.configuration.userdefinedback ? PlasmaCore.Types.NoBackground :PlasmaCore.Types.ShadowBackground | PlasmaCore.Types.ConfigurableBackground
    
    Rectangle {
            id: fondo
            x: root,x
            y: root,y
            visible: Plasmoid.configuration.userdefinedback
            color: Plasmoid.configuration.usethemebackcolor? Kirigami.Theme.backgroundColor : Plasmoid.configuration.usercolor
//             color: "gray"
            width: root.width
            height: root.height
//             radius: width/2.
            opacity: Plasmoid.configuration.opacityslider/100.
    } 
    
    /*...NEW*/

    width: isPopup ? undefined : preferredWidth(false) // Initial size when adding to e.g. desktop.
    height: isPopup ? undefined : preferredHeight(false) // Initial size when adding to e.g. desktop.

    function switchSize() {
        // Support expanding into the full representation on very thick vertical panels.
        if (isPopup && Plasmoid.formFactor === PlasmaCore.Types.Vertical) {
            return Kirigami.Units.gridUnit * 8;
        }

        return 0;
    }

    LayoutMirroring.enabled: Qt.application.layoutDirection === Qt.RightToLeft
    LayoutMirroring.childrenInherit: true

    /*NEW*/property bool isFolder:true// (Plasmoid.pluginName === "org.kde.plasma.folder")
    property bool isContainment: Plasmoid.isContainment
    property bool isPopup: (Plasmoid.location !== PlasmaCore.Types.Floating)
    /*NEW*/property bool useListViewMode: /*isPopup && */Plasmoid.configuration.viewMode /*=== 0*/

    property Component appletAppearanceComponent
    property Item toolBox

    property int handleDelay: 800
    property real haloOpacity: 0.5

    property int iconSize: Kirigami.Units.iconSizes.small
    property int iconWidth: iconSize
    property int iconHeight: iconWidth

    readonly property int hoverActivateDelay: 750 // Magic number that matches Dolphin's auto-expand folders delay.

    readonly property Loader folderViewLayer: fullRepresentationItem.folderViewLayer
    readonly property ContainmentLayoutManager.AppletsLayout appletsLayout: fullRepresentationItem.appletsLayout

    // Plasmoid.title is set by a Binding {} in FolderViewLayer
    toolTipSubText: ""
    Plasmoid.icon: (!Plasmoid.configuration.useCustomIcon && folderViewLayer.ready) ? symbolicizeIconName(folderViewLayer.view.model.iconName) : Plasmoid.configuration.icon

    onIconHeightChanged: updateGridSize()

    // We want to do this here rather than in the model because we don't always want
    // symbolic icons everywhere, but we do know that we always want them in this
    // specific representation right here
    function symbolicizeIconName(iconName) {
        const symbolicSuffix = "-symbolic";
        if (iconName.endsWith(symbolicSuffix)) {
            return iconName;
        }

        return iconName + symbolicSuffix;
    }

    function updateGridSize() {
        // onIconHeightChanged can be triggered before this component is complete and all the children are created
        if (!toolBoxSvg) {
            return;
        }
        appletsLayout.cellWidth = root.iconWidth + toolBoxSvg.elementSize("left").width + toolBoxSvg.elementSize("right").width;
        appletsLayout.cellHeight = root.iconHeight + toolBoxSvg.elementSize("top").height + toolBoxSvg.elementSize("bottom").height;
        appletsLayout.defaultItemWidth = appletsLayout.cellWidth * 6;
        appletsLayout.defaultItemHeight = appletsLayout.cellHeight * 6;
    }

    // ---------------------------------------------------------------------------
    // org.kde.trans: re-assert the geometry Plasma failed to restore.
    //
    // AppletsLayout does apply a saved geometry verbatim (GridLayoutManager::restoreItem
    // has no clamp), but only for applets whose QML item already exists while its own
    // componentComplete() runs. A folder view loads asynchronously, so its container is
    // usually created later through the appletAdded signal and therefore takes the
    // no-saved-geometry fallback in AppletsLayout::createContainerForApplet(): a cell
    // aligned size that is never smaller than the parent layout's minimumItemWidth/Height
    // (192px on the desktop). Corona::startupCompleted then triggers an unconditional
    // save(), which writes that inflated size back - so a fence sized by hand silently
    // becomes 192px tall and stays there.
    //
    // The parent layout owns our rectangle, and QML cannot read its config group: the
    // ItemGeometries-* entries belong to the containment, while Plasmoid.configuration
    // only maps our own [Applets][id] group. So we keep our own copy of the geometry in
    // the hidden `savedGeometry` config entry and re-assert it on the container after
    // startup. Reading the containment's config file instead is a dead end - Qt.getenv()
    // does not exist in this Qt build.
    // ---------------------------------------------------------------------------

    // our own BasicAppletContainer, resolved lazily by findOwnContainer()
    property var geometryContainer: null
    property bool geometryHealed: false
    property int geometryAttempts: 0
    property int geometryReasserts: 0

    // how many seconds we are willing to wait for the container and the layout to appear
    readonly property int geometrySettleAttempts: 12

    // Plasma runs its own layout save at corona::startupCompleted, which is after our
    // first heal. Until that has passed a size deviation is Plasma's inflation, not the
    // user resizing us, so we push our record back instead of adopting the new size.
    property bool geometryGrace: true
    readonly property int geometryGraceMs: 8000


    function isOwnContainer(item) {
        try {
            return item.key === "Applet-" + Plasmoid.id || item.applet === root;
        } catch (e) {
            return false;
        }
    }

    function findOwnContainer() {
        // The ItemContainer that owns our rectangle is created by AppletsLayout: it exposes
        // `key` ("Applet-<id>", appletslayout.cpp L761) and `applet` (our own PlasmoidItem).
        // Measured on this host the visualParent chain stops at our own item, while the plain
        // Item parent chain reaches it in one step:
        //   ContainmentItem -> BasicAppletContainer(Applet-<id>) -> AppletsLayout -> ...
        // so both chains are walked.
        const seen = [];

        for (let chain = 0; chain < 2; ++chain) {
            let item = root;

            for (let depth = 0; depth < 8 && item !== null && item !== undefined; ++depth) {
                if (seen.indexOf(item) !== -1) {
                    break;
                }
                seen.push(item);

                if (root.isOwnContainer(item)) {
                    return item;
                }

                item = chain === 0 ? item.parent : item.visualParent;
            }
        }

        return null;
    }

    // "x,y,w,h" of our own record, or null when we have none yet
    function storedGeometry() {
        const match = /^(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)$/
            .exec(String(Plasmoid.configuration.savedGeometry ?? ""));

        if (match === null) {
            return null;
        }

        return Qt.rect(Number(match[1]), Number(match[2]), Number(match[3]), Number(match[4]));
    }

    function storeGeometry(rect) {
        var next = [
            Math.round(rect.x),
            Math.round(rect.y),
            Math.round(rect.width),
            Math.round(rect.height)
        ].join(",");

        // org.kde.trans: never write an unchanged value. Healing used to store on every
        // startup pass; each write dirties the applet config and invites a save during
        // Plasma's own layout save, which is where sibling settings were clobbered.
        if (next === String(Plasmoid.configuration.savedGeometry ?? "")) {
            return;
        }

        Plasmoid.configuration.savedGeometry = next;
    }

    // the parent containment's AppletsLayout, reachable through our container
    function ownLayout(container) {
        return (container?.layout?.restoreItem instanceof Function) ? container.layout : null;
    }

    function healGeometry() {
        ++root.geometryAttempts;

        if (root.geometryContainer === null) {
            try {
                root.geometryContainer = root.findOwnContainer();
            } catch (e) {
                root.geometryContainer = null;
            }
        }

        const container = root.geometryContainer;

        if (container === null) {
            if (root.geometryAttempts >= root.geometrySettleAttempts) {
                root.geometryHealed = true;
            }

            return;
        }

        const layout = root.ownLayout(container);
        const stored = root.storedGeometry();
        const live = Qt.rect(container.x, container.y, container.width, container.height);

        if (stored === null) {
            // first run without a record: adopt whatever size we have been given
            layout?.restoreItem(container);
            root.storeGeometry(live);
            root.geometryHealed = true;

            return;
        }

        const sameSize = Math.abs(container.width - stored.width) <= 1
            && Math.abs(container.height - stored.height) <= 1;

        if (sameSize) {
            // Plasma restored it correctly, leave the fence alone
            root.storeGeometry(live);
            root.geometryHealed = true;

            return;
        }

        // org.kde.trans: find out who actually owns a record for this applet. Push our
        // value in first, then let the parent layout overwrite the rect from its own
        // config. If the rect moves again Plasma does have an entry for us, and it is the
        // fresher one: it is rewritten whenever the user resizes the fence, while our copy
        // only follows tracked changes. Adopting it is what stops a stale record from
        // dragging a resized fence back to its old geometry at every login.
        container.x = stored.x;
        container.y = stored.y;
        container.width = stored.width;
        container.height = stored.height;

        layout?.restoreItem(container);

        const after = Qt.rect(container.x, container.y, container.width, container.height);

        // The size AppletsLayout falls back to when it has nothing saved is never smaller
        // than its own minimum, and that fallback is exactly the inflation this code exists
        // to fight - so a value sitting on that floor still loses to our record.
        const floorW = layout?.minimumItemWidth ?? -1;
        const floorH = layout?.minimumItemHeight ?? -1;
        const looksInflated = (floorW >= 0 && after.width <= floorW + 1)
            || (floorH >= 0 && after.height <= floorH + 1);

        if (Math.abs(after.width - stored.width) > 1
                || Math.abs(after.height - stored.height) > 1) {
            if (looksInflated) {
                container.x = stored.x;
                container.y = stored.y;
                container.width = stored.width;
                container.height = stored.height;
            } else {
                root.storeGeometry(after);
            }
        }

        root.geometryHealed = true;
    }

    // remember the size the user settles on, so the next session gets it back
    function trackGeometry() {
        if (root.geometryContainer === null) {
            root.geometryContainer = root.findOwnContainer();
        }

        const container = root.geometryContainer;

        if (container === null) {
            return;
        }

        const stored = root.storedGeometry();
        const live = Qt.rect(container.x, container.y, container.width, container.height);

        if (stored !== null
                && Math.abs(live.x - stored.x) <= 1 && Math.abs(live.y - stored.y) <= 1
                && Math.abs(live.width - stored.width) <= 1
                && Math.abs(live.height - stored.height) <= 1) {
            return;
        }

        if (stored !== null && root.geometryGrace && root.geometryReasserts < 6) {
            // still inside the grace window: this is Plasma inflating us, not the user
            ++root.geometryReasserts;
            container.x = stored.x;
            container.y = stored.y;
            container.width = stored.width;
            container.height = stored.height;
            return;
        }

        root.storeGeometry(live);
    }

    Timer {
        id: geometryGraceTimer
        interval: root.geometryGraceMs
        running: !root.isPopup && root.geometryHealed && root.geometryGrace
        onTriggered: {
            root.geometryGrace = false;
        }
    }

    Timer {
        id: geometryHealTimer
        interval: 1000
        repeat: true
        running: !root.isPopup && !root.geometryHealed
        onTriggered: {
            try {
                root.healGeometry();
            } catch (e) {
                root.geometryAttempts++;
            }
        }
    }

    // org.kde.trans: the record only helps if it follows the user. trackGeometry() used to
    // have no caller at all, so savedGeometry froze at whatever the fence measured when it
    // was first healed and healGeometry() pushed that stale value over Plasma's fresh
    // restore on every later login - a fence you had just resized came back smaller and
    // somewhere else after re-logging. AppletsLayout emits no resize signal, so polling
    // the container we already hold is the only hook available.
    Timer {
        id: geometryTrackTimer
        interval: 2000
        running: !root.isPopup && root.geometryHealed
        onTriggered: {
            try {
                root.trackGeometry();
            } catch (e) {
            }
        }
    }

    function addLauncher(desktopUrl) {
        if (!isFolder) {
            return;
        }

        folderViewLayer.view.linkHere(desktopUrl);
    }

    function preferredWidth(minimum) {
        if (isContainment || !folderViewLayer.ready) {
            return -1;
        } else if (useListViewMode) {
            return (minimum ? folderViewLayer.view.cellHeight * 4 : Kirigami.Units.gridUnit * 16);
        }

        return (folderViewLayer.view.cellWidth * (minimum ? 1 : 3)) + (Kirigami.Units.gridUnit * 2);
    }

    function preferredHeight(minimum) {
        let height;
        if (isContainment || !folderViewLayer.ready) {
            return -1;
        } else if (useListViewMode) {
            height = (folderViewLayer.view.cellHeight * (minimum ? 1 : 15)) + Kirigami.Units.smallSpacing;
        } else {
            height = (folderViewLayer.view.cellHeight * (minimum ? 1 : 2)) + Kirigami.Units.gridUnit;
        }

        if (Plasmoid.configuration.labelMode !== 0) {
            height += folderViewLayer.item.labelHeight;
        }

        return height;
    }

    function isDrag(fromX, fromY, toX, toY) {
        const length = Math.abs(fromX - toX) + Math.abs(fromY - toY);
        return length >= Qt.styleHints.startDragDistance;
    }

    onFocusChanged: {
        if (focus && isFolder) {
            folderViewLayer.item.forceActiveFocus();
        }
    }

    onExternalData: (mimetype, data) => {
        Plasmoid.configuration.url = data
    }

    component ShortDropBehavior : Behavior {
        NumberAnimation {
            duration: Kirigami.Units.shortDuration
            easing.type: Easing.InOutQuad
        }
    }

    component LongDropBehavior : Behavior {
        NumberAnimation {
            duration: Kirigami.Units.longDuration
            easing.type: Easing.InOutQuad
        }
    }

    KSvg.FrameSvgItem {
        id: highlightItemSvg

        visible: false

        imagePath: isPopup ? "widgets/viewitem" : ""
        prefix: "hover"
    }

    KSvg.FrameSvgItem {
        id: listItemSvg

        visible: false

        imagePath: isPopup ? "widgets/viewitem" : ""
        prefix: "normal"
    }

    KSvg.Svg {
        id: toolBoxSvg
        imagePath: "widgets/toolbox"
        property int rightBorder: elementSize("right").width
        property int topBorder: elementSize("top").height
        property int bottomBorder: elementSize("bottom").height
        property int leftBorder: elementSize("left").width
    }

    // FIXME: the use and existence of this property is a workaround
    preloadFullRepresentation: true
    fullRepresentation: FolderViewDropArea {
        id: dropArea

        anchors {
            fill: parent
            leftMargin: (isContainment && root.availableScreenRect) ? root.availableScreenRect.x : 0
            topMargin: (isContainment && root.availableScreenRect) ? root.availableScreenRect.y : 0

            rightMargin: (isContainment && root.availableScreenRect && parent)
                ? (parent.width - root.availableScreenRect.x - root.availableScreenRect.width) : 0

            bottomMargin: (isContainment && root.availableScreenRect && parent)
                ? (parent.height - root.availableScreenRect.y - root.availableScreenRect.height) : 0
        }

        LongDropBehavior on anchors.topMargin { }
        LongDropBehavior on anchors.leftMargin { }
        LongDropBehavior on anchors.rightMargin { }
        LongDropBehavior on anchors.bottomMargin { }

        property alias folderViewLayer: folderViewLayer
        property alias appletsLayout: appletsLayout

        Layout.minimumWidth: preferredWidth(!isPopup)
        Layout.minimumHeight: preferredHeight(!isPopup)

        Layout.preferredWidth: preferredWidth(false)
        Layout.preferredHeight: preferredHeight(false)

        Layout.maximumWidth: isPopup ? preferredWidth(false) : -1
        Layout.maximumHeight: isPopup ? preferredHeight(false) : -1

        preventStealing: true

        onDragEnter: event => {
            if (isContainment && Plasmoid.immutable && !(isFolder && FolderTools.isFileDrag(event))) {
                event.ignore();
            }

            // Don't allow any drops while listing.
            if (isFolder && folderViewLayer.view.status === Folder.FolderModel.Listing) {
                event.ignore();
            }

            // Firefox tabs are regular drags. Since all of our drop handling is asynchronous
            // we would accept this drop and have Firefox not spawn a new window. (Bug 337711)
            if (event.mimeData.formats.indexOf("application/x-moz-tabbrowser-tab") !== -1) {
                event.ignore();
            }
        }

        onDragMove: event => {
            // TODO: We should reject drag moves onto file items that don't accept drops
            // (cf. QAbstractItemModel::flags() here, but DeclarativeDropArea currently
            // is currently incapable of rejecting drag events.

            // Trigger autoscroll.
            if (isFolder && FolderTools.isFileDrag(event)) {
                handleDragMove(folderViewLayer.view, mapToItem(folderViewLayer.view, event.x, event.y));
            } else if (isContainment) {
                appletsLayout.showPlaceHolderAt(
                    Qt.rect(event.x - appletsLayout.minimumItemWidth / 2,
                    event.y - appletsLayout.minimumItemHeight / 2,
                    appletsLayout.minimumItemWidth,
                    appletsLayout.minimumItemHeight)
                );
            }
        }

        onDragLeave: event => {
            // Cancel autoscroll.
            if (isFolder) {
                handleDragEnd(folderViewLayer.view);
            }

            if (isContainment) {
                appletsLayout.hidePlaceHolder();
            }
        }

        onDrop: event => {
            if (isFolder && FolderTools.isFileDrag(event)) {
                handleDragEnd(folderViewLayer.view);
                folderViewLayer.view.drop(root, event, mapToItem(folderViewLayer.view, event.x, event.y));
            } else if (isContainment) {
                root.processMimeData(event.mimeData,
                    event.x - appletsLayout.placeHolder.width / 2,
                    event.y - appletsLayout.placeHolder.height / 2);
                event.accept(event.proposedAction);
                appletsLayout.hidePlaceHolder();
            }
        }

        Component {
            id: compactRepresentation
            CompactRepresentation { folderView: folderViewLayer.view }
        }

        Connections {
            target: Plasmoid.containment.corona
            ignoreUnknownSignals: true

            function onEditModeChanged() {
                appletsLayout.editMode = Plasmoid.containment.corona.editMode;
            }
        }

        ContainmentLayoutManager.AppletsLayout {
            id: appletsLayout
            anchors.fill: parent
            relayoutLock: width !== root.availableScreenRect.width || height !== root.availableScreenRect.height
            // NOTE: use root.availableScreenRect and not own width and height as they are updated not atomically
            configKey: "ItemGeometries-" + Math.round(root.screenGeometry.width) + "x" + Math.round(root.screenGeometry.height)
            fallbackConfigKey: root.availableScreenRect.width > root.availableScreenRect.height ? "ItemGeometriesHorizontal" : "ItemGeometriesVertical"

            containment: Plasmoid
            containmentItem: root
            editModeCondition: Plasmoid.immutable
                    ? ContainmentLayoutManager.AppletsLayout.Locked
                    : ContainmentLayoutManager.AppletsLayout.AfterPressAndHold

            // Sets the containment in edit mode when we go in edit mode as well
            onEditModeChanged: Plasmoid.containment.corona.editMode = editMode;

            // org.kde.trans: stock Plasma only uses this floor when it has no saved
            // geometry for an applet (AppletsLayout::createContainerForApplet takes the
            // !geometryWasSaved branch) - gridUnit*3 is 192px, which is exactly the band of
            // empty space a one-row fence came back with. A restored geometry is applied
            // verbatim, so this only ever affects fences created without one; 32px keeps
            // such a fence tight while still being grabbable.
            minimumItemWidth: 32
            minimumItemHeight: minimumItemWidth

            cellWidth: Kirigami.Units.iconSizes.small
            cellHeight: cellWidth

            eventManagerToFilter: folderViewLayer.item?.view.view ?? null

            appletContainerComponent: ContainmentLayoutManager.BasicAppletContainer {
                id: appletContainer

                editModeCondition: Plasmoid.immutable
                    ? ContainmentLayoutManager.ItemContainer.Locked
                    : ContainmentLayoutManager.ItemContainer.AfterPressAndHold

                configOverlaySource: "ConfigOverlay.qml"

                onUserDrag: (newPosition, dragCenter) => {
                    const pos = mapToItem(root.parent, dragCenter.x, dragCenter.y);
                    const newCont = root.containmentItemAt(pos.x, pos.y);

                    if (newCont && newCont.plasmoid !== Plasmoid) {
                        const newPos = newCont.mapFromApplet(Plasmoid, pos.x, pos.y);

                        newCont.Plasmoid.addApplet(appletContainer.applet.plasmoid, Qt.rect(newPos.x, newPos.y, appletContainer.applet.width, appletContainer.applet.height));
                        appletsLayout.hidePlaceHolder();
                    }
                }

                ShortDropBehavior on x { }
                ShortDropBehavior on y { }
            }

            placeHolder: ContainmentLayoutManager.PlaceHolder {}

            Loader {
                id: folderViewLayer

                anchors.fill: parent

                property bool ready: status === Loader.Ready
                property Item view: item?.view ?? null
                property QtObject model: item?.model ?? null

                focus: true

                active: isFolder
                asynchronous: false

                source: "FolderViewLayer.qml"

                onFocusChanged: {
                    if (!focus && model) {
                        model.clearSelection();
                    }
                }

                Connections {
                    target: folderViewLayer.view

                    // `FolderViewDropArea` is not a FocusScope. We need to forward manually.
                    function onPressed() {
                        folderViewLayer.forceActiveFocus();
                    }
                }
            }
        }

        PlasmaCore.Action {
            id: configAction
            text: i18n("Configure Desktop and Wallpaper…")
            icon.name: "preferences-desktop-wallpaper"
            shortcut: "alt+d,alt+s"
            onTriggered: Plasmoid.containment.configureRequested(Plasmoid)
        }

        Component.onCompleted: {
            if (!Plasmoid.isContainment) {
                return;
            }

            Plasmoid.setInternalAction("configure", configAction)
            updateGridSize();
        }
    }
}
