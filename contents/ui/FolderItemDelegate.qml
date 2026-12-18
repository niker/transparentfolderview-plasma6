/*
    SPDX-FileCopyrightText: 2014-2015 Eike Hein <hein@kde.org>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick 2.15
import QtQuick.Window 2.15
import Qt5Compat.GraphicalEffects

import org.kde.plasma.plasmoid 2.0
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.extras as PlasmaExtras

import org.kde.kirigami 2.20 as Kirigami
import org.kde.ksvg 1.0 as KSvg
import org.kde.kquickcontrolsaddons 2.0
import org.kde.private.desktopcontainment.folder as Folder

Item {
    id: main

    property int index:          model.index
    property string name:        model.blank ? "" : model.display
    property string nameWrapped: model.blank ? "" : model.displayWrapped
    property bool blank:         model.blank
    property bool isDir:           loader.item ? loader.item.isDir : false
    property QtObject popupDialog: loader.item ? loader.item.popupDialog    : null
    property Item iconArea:        loader.item ? loader.item.iconArea       : null
    property Item label:           loader.item ? loader.item.label          : null
    property Item labelArea:       loader.item ? loader.item.labelArea      : null
    property Item actionsOverlay:  loader.item ? loader.item.actionsOverlay : null
    property Item hoverArea:       loader.item ? loader.item.hoverArea      : null
    property Item frame:           loader.item ? loader.item.frame          : null
    property Item toolTip:         loader.item ? loader.item.toolTip        : null
    Accessible.name: name
    Accessible.role: Accessible.Canvas

    // This MouseArea exists to intercept press and hold; preventing edit mode
    // from being triggered when pressing and holding on an icon (if there is one).
    MouseArea {
        anchors.fill: parent
        visible: !main.blank
    }

    function openPopup() {
        if (isDir) {
            loader.item.openPopup();
        }
    }

    function closePopup() {
        if (popupDialog) {
            popupDialog.requestDestroy();
            loader.item.popupDialog = null;
        }
    }

    // org.kde.trans: Plasma only renders a *.desktop file as an application when its own
    // KFileItem::checkDesktopFile() accepts it. Link entries, trash:/ shortcuts and entries
    // that are symlinks into ~/.local/share/applications fall back to the literal file name,
    // so we resolve Name/Icon from the file ourselves in exactly that case.
    function rawDisplay() {
        const display = main.blank ? "" : model.display;

        // delegates are recycled: while the model resets a role can read back undefined
        return typeof display === "string" ? display : "";
    }

    function fileNameOf(urlString) {
        if (!urlString) {
            return "";
        }

        let path = urlString;
        const hash = path.indexOf("#");

        if (hash !== -1) {
            path = path.substring(0, hash);
        }

        if (path.endsWith("/")) {
            path = path.slice(0, -1);
        }

        const slash = path.lastIndexOf("/");

        return (slash === -1) ? path : path.substring(slash + 1);
    }

    // Percent-decodes the path of a URL. Escapes are decoded in runs so the %XX triples of
    // one multi-byte character stay together; a malformed run is left untouched.
    function decodeUrlPath(path) {
        return path.replace(/(?:%[0-9A-Fa-f]{2})+/g, (run) => {
            try {
                return decodeURIComponent(run);
            } catch (e) {
                return run;
            }
        });
    }

    // Every spelling of the same local path that a file:// read might accept. Qt hands back
    // a percent-encoded URL on some builds and a decoded one on others, and a refused or
    // not-found local read comes back blank without throwing, so guessing one form is not
    // enough - try them all.
    function entryUrlCandidates(urlString) {
        const candidates = [];
        const seen = {};

        function add(candidate) {
            if (candidate && !seen[candidate]) {
                seen[candidate] = true;
                candidates.push(candidate);
            }
        }

        function addPathVariants(candidate) {
            add(candidate);

            const parts = /^(file:\/\/[^/]*)(\/.*)$/.exec(candidate);

            if (!parts) {
                return;
            }

            const head = parts[1];
            const decodedPath = decodeUrlPath(parts[2]);
            const decoded = head + decodedPath;

            add(decoded);

            if (decoded.indexOf("%") === -1 && / /.test(decoded)) {
                add(head + decodedPath.replace(/ /g, "%20"));
            }
        }

        // desktop:/ first: that scheme can never be read, and a refused local read comes back
        // blank instead of throwing, so trying it would only cost a round trip.
        const mapped = main.desktopEntryFileUrl(urlString);

        if (mapped !== "") {
            addPathVariants(mapped);
        }

        // model.url.toString() is normally percent-encoded already; if it carries raw spaces
        // (some KDirModel builds hand back the decoded path) the variants above cover both.
        addPathVariants(urlString);

        return candidates;
    }

    function desktopEntryText(urlString) {
        const candidates = entryUrlCandidates(urlString);

        main.entryDiagCandidates = candidates;
        main.entryDiagStatus = -1;
        main.entryDiagReady = -1;
        main.entryDiagCand = -1;

        for (let i = 0; i < candidates.length; ++i) {
            try {
                const xhr = new XMLHttpRequest();
                // synchronous on purpose: desktop-sized text files, resolved once per delegate
                xhr.open("GET", candidates[i], false);
                xhr.send();

                main.entryDiagStatus = xhr.status;
                main.entryDiagReady = xhr.readyState;

                // file:// reads report status 0 on most Qt builds, but not every build
                // reports 0 or 200 when it succeeds - trust the body, not the status.
                if (xhr.responseText && xhr.responseText.length > 0) {
                    main.entryDiagNote = "read";
                    main.entryDiagCand = i;
                    return xhr.responseText;
                }

                main.entryDiagNote = "blank";
            } catch (e) {
                // Qt >= 6.11 refuses a local-file GET outright and throws here.
                main.entryDiagNote = "throw:" + ((e && e.message) ? e.message : String(e));
                main.entryReadBlocked = true;
            }
        }

        return "";
    }

    // strips the backslash escapes of the freedesktop entry format
    function unescapeEntryValue(value) {
        return value.replace(/\\(.)/g, (match, ch) => {
            switch (ch) {
            case "s": return " ";
            case "n": return "\n";
            case "t": return "\t";
            case "r": return "\r";
            case "\\": return "\\";
            default: return match;
            }
        });
    }

    // returns ({ name: "", icon: "" }) when the entry carries nothing usable. Name and
    // Icon are resolved the way KLocalizedString does it: exact locale first, then bare
    // language, then the untranslated value; GenericName is a last-resort name fallback.
    function parseDesktopEntry(text) {
        const found = { name: "", icon: "" };

        if (!text) {
            return found;
        }

        let inMainGroup = false;
        const entries = {};
        const lines = text.split(/\r?\n/);

        for (let i = 0; i < lines.length; ++i) {
            const line = lines[i].trim();

            if (line.startsWith("[")) {
                inMainGroup = (line === "[Desktop Entry]");
                continue;
            }

            if (!inMainGroup || !line) {
                continue;
            }

            const eq = line.indexOf("=");

            if (eq === -1) {
                continue;
            }

            const key = line.substring(0, eq).trim();
            const value = line.substring(eq + 1).trim();

            if (!value) {
                continue;
            }

            const bracket = key.indexOf("[");
            const close = key.indexOf("]", bracket + 1);
            const base = (bracket === -1) ? key : key.substring(0, bracket);
            const lang = (bracket !== -1 && close > bracket) ? key.substring(bracket + 1, close) : "";

            if (base !== "Name" && base !== "Icon" && base !== "GenericName") {
                continue;
            }

            if (entries[base] === undefined) {
                entries[base] = {};
            }

            if (entries[base][lang] === undefined) {
                entries[base][lang] = unescapeEntryValue(value);
            }
        }

        const localeName = Qt.locale().name;
        const langs = [localeName, localeName.split("_")[0]].filter((v, i, a) => v && a.indexOf(v) === i);

        function pickLocalized(base) {
            const map = entries[base];

            if (map === undefined) {
                return "";
            }

            for (let i = 0; i < langs.length; ++i) {
                if (map[langs[i]] !== undefined) {
                    return map[langs[i]];
                }
            }

            return map[""] !== undefined ? map[""] : "";
        }

        found.name = pickLocalized("Name") || pickLocalized("GenericName");
        found.icon = pickLocalized("Icon");
        return found;
    }

    function itemUrlString() {
        if (main.blank || model.url === undefined || model.url === null) {
            return "";
        }

        return model.url.toString();
    }

    // org.kde.trans: this stays a live binding on purpose. On a cold Plasma start the
    // delegate can be created before its model row has a url; capturing the url once then
    // left every entry with an empty url, so no *.desktop file was resolved and the raw
    // file name stuck for the whole lifetime of the delegate.
    property string entryUrl: itemUrlString()

    // Where the view's root url resolves to (file:///home/user/Desktop for a desktop:/ fence).
    // FolderView binds it to the model; empty until the model has resolved its url.
    property string entryRootUrl: ""

    // XMLHttpRequest only speaks file/http/https, so a desktop:/ shortcut - exactly what the
    // desktop containment hands us - can never be read and stays untranslated. Plasma's own
    // DesktopSchemeHelper knows where desktop:/ lives on disk, which is the only way to find
    // out here: the model's resolvedUrl stays empty for a desktop:/ fence. Older Plasma does
    // not ship the helper at all and newer Plasma removed it again, so keep the root-url path
    // as a fallback and treat every step as optional.
    function desktopEntryFileUrl(urlString) {
        if (!urlString.startsWith("desktop:/")) {
            return "";
        }

        let relative = urlString.substring("desktop:".length);

        while (relative.startsWith("/")) {
            relative = relative.substring(1);
        }

        if (relative === "") {
            return "";
        }

        const helper = (typeof Folder !== "undefined" && Folder.DesktopSchemeHelper)
            ? Folder.DesktopSchemeHelper
            : null;

        if (helper && typeof helper.getFileUrl === "function") {
            try {
                // getFileUrl() answers with a plain local path, not a url, and only for the
                // primary desktop folder - exactly what a desktop:/ fence is rooted in.
                const localPath = helper.getFileUrl(urlString);

                if (typeof localPath === "string" && localPath.startsWith("/")) {
                    return "file://" + localPath.replace(/\/+/g, "/");
                }
            } catch (e) {
                // helper missing or refusing: fall through to the model's root url
            }
        }

        const root = main.entryRootUrl;

        if (!root.startsWith("file://")) {
            return "";
        }

        let base = root;

        while (base.endsWith("/")) {
            base = base.substring(0, base.length - 1);
        }

        return base + "/" + relative;
    }

    // Resolves Name/Icon from the entry itself. A *.desktop file is always parsed when we
    // can read it - Plasma only hands us the friendly name when its own KFileItem accepts
    // the entry, and when it does not, the display role gives us the file name with the
    // extension hidden, which no longer matches the file name and used to defeat the old
    // "is this the literal file name?" test.

    // TEMP DIAG: how the last read of the entry ended up ("read", "blank" or "throw:...").
    property string entryDiagNote: ""
    property bool entryDiagLogged: false
    property var entryDiagCandidates: []
    property int entryDiagStatus: -1
    property int entryDiagReady: -1
    property int entryDiagCand: -1
    property int resolveAttempt: 0

    // A local read that Qt outright refuses never becomes readable by trying again, so stop
    // retrying for the whole delegate once that happened.
    property bool entryReadBlocked: false

    // Whether Plasma resolved the entry itself. The display role is the application's own
    // (possibly localised) name as soon as KFileItem accepts the *.desktop file; it is then
    // neither the file name nor the file name without its suffix, and the icon comes from the
    // same parse - so there is nothing left to read from disk. Skipping the read matters on
    // Qt >= 6.11, where a local-file GET needs QML_XHR_ALLOW_FILE_READ=1 to be allowed at all.
    readonly property bool modelResolvedName: {
        const display = main.rawDisplay();
        const url = main.entryUrl;

        if (typeof url !== "string" || !url.endsWith(".desktop") || typeof display !== "string") {
            return false;
        }

        const fileName = main.fileNameOf(url);

        if (display === fileName) {
            return false;
        }

        const stripped = fileName.substring(0, fileName.length - ".desktop".length);

        return display !== stripped;
    }

    property var desktopEntry: resolveDesktopEntry()

    function resolveDesktopEntry()
    {
        if (!entryUrl.endsWith(".desktop")) {
            return { name: "", icon: "" };
        }

        if (main.modelResolvedName) {
            main.entryDiagNote = "model";
            entryDiag(entryUrl, "", { name: "", icon: "" });
            return { name: "", icon: "" };
        }

        const text = desktopEntryText(entryUrl);
        const found = parseDesktopEntry(text);
        entryDiag(entryUrl, text, found);
        return found;
    }

    // TEMP DIAG (test build): one PUT per resolve attempt into /tmp so a machine we cannot
    // debug remotely leaves evidence. A file:// PUT is blocked on Qt >= 6.11 just like the
    // GET is, so the same line also goes to the journal once per delegate - that channel
    // survives there. Strip before release.
    function entryDiag(urlString, text, found)
    {
        const line = JSON.stringify({
            file: fileNameOf(urlString),
            read: text.length,
            name: found.name,
            icon: found.icon,
            display: main.rawDisplay(),
            note: main.entryDiagNote,
            st: main.entryDiagStatus,
            rs: main.entryDiagReady,
            cand: main.entryDiagCand,
            url: urlString,
            cands: main.entryDiagCandidates.join(" | "),
            root: main.entryRootUrl,
            mapped: main.desktopEntryFileUrl(urlString),
            resolved: main.modelResolvedName,
            locale: Qt.locale().name
        });

        try {
            const put = new XMLHttpRequest();
            put.open("PUT", "file:///tmp/trans-entry.log", false);
            put.send(line + "\n");
        } catch (e) {
        }

        if (!main.entryDiagLogged && text.length === 0) {
            main.entryDiagLogged = true;
            console.warn("org.kde.trans entry:", line);
        }
    }

    // A read that failed must not stick: at (re)start kdeinit/kioslave may still be coming
    // up, so retry until the entry is readable and give up after a few attempts.
    Timer {
        id: entryRetry
        interval: 300
        repeat: true
        running: main.entryUrl.endsWith(".desktop") && !main.modelResolvedName
            && !main.entryReadBlocked && main.desktopEntry.name === ""
            && main.resolveAttempt < 10
        onTriggered: {
            main.resolveAttempt++;
            main.desktopEntry = main.resolveDesktopEntry();
        }
    }

    onEntryUrlChanged: {
        main.resolveAttempt = 0;
        main.entryReadBlocked = false;
        main.desktopEntry = main.resolveDesktopEntry();
    }

    // Last-resort label for an entry we could not read. Plasma hides the extension of a
    // *.desktop file only when its own KFileItem accepted it as an application; when it did
    // not, the display role is the bare file name. On Qt >= 6.11 the local-file read above
    // is refused outright, so that literal name is all we get: drop the suffix and show the
    // base name instead of "Hry.desktop". A parsed Name= always still wins over this.
    function fallbackEntryName() {
        const display = main.rawDisplay();
        const url = main.entryUrl;

        if (typeof url !== "string" || typeof display !== "string") {
            return "";
        }

        if (!url.endsWith(".desktop") || !display.endsWith(".desktop")) {
            return "";
        }

        const base = display.substring(0, display.length - ".desktop".length);
        return base.trim() === "" ? "" : base;
    }

    property string displayName: (desktopEntry.name !== "") ? desktopEntry.name
        : (fallbackEntryName() !== "" ? fallbackEntryName() : rawDisplay())

    // Icon of the entry. `model.decoration` is what the stock delegate hands to the
    // icon item - in this Plasma build it is a QIcon, not an icon name, so it must be
    // passed through untouched: flattening it to a string (or to "") leaves the icon
    // empty. Only for a *.desktop entry that Plasma did not parse do we substitute the
    // Icon= field of the file, which is a plain name/path and renders fine.
    function displayIconValue() {
        if (main.blank) {
            return "";
        }
        if (desktopEntry.icon !== "") {
            return desktopEntry.icon;
        }
        // view-attached delegate model, read exactly like the stock delegate does
        return model.decoration;
    }

    property var displayIcon: displayIconValue()

    Loader {
        id: loader

        // On the desktop we pad our cellSize to avoid a gap at the right/bottom of the screen.
        // The padding per item is quite small and causes the delegate to be positioned on fractional pixels
        // leading to blurry rendering. The Loader is offset to account for this.
        x: -main.x % 1
        y: -main.y % 1
        width: parent.width
        height: parent.height

        visible: status === Loader.Ready

        active: !model.blank

        sourceComponent: delegateImplementation

        asynchronous: true
    }

    Component {
        id: delegateImplementation

        Item {
            id: impl

            anchors.fill: parent

            // org.kde.trans: the box this delegate really paints into (the picture and
            // its label), in coordinates of the cell. A grid cell is padded and taller
            // than that box; the folder view uses this to decide what a drop was aimed
            // at, so that the dead strip of a cell does not behave like the icon.
            readonly property rect visualRect: frameLoader
                ? main.mapFromItem(frameLoader, 0, 0,
                    frameLoader.width, frameLoader.height)
                : Qt.rect(0, 0, main.width, main.height)

            property bool blank: model.blank
            property bool selected: model.blank ? false : model.selected
            property bool isDir: model.blank ? false : model.isDir
            property bool hovered: (main.GridView.view.hoveredItem === main)
            property QtObject popupDialog: null
            property Item iconArea: icon
            property Item label: label
            property Item labelArea: label
            property Item actionsOverlay: actions
            property Item hoverArea: toolTip
            property Item frame: frameLoader
            property Item toolTip: toolTip
            property Item selectionButton: null
            property Item popupButton: null

            readonly property bool iconAndLabelsShouldlookSelected: impl.hovered

            // When a drop happens, a new item is created, and is set to selected
            // grabToImagebefore it gets the final width, making grabToImage fail because it's still 0x0
            onSelectedChanged: Qt.callLater(updateDragImage)
            function updateDragImage() {
                if (selected && !blank) {
                    frameLoader.grabToImage(result => {
                        dir.addItemDragImage(positioner.map(index), main.x + frameLoader.x, main.y + frameLoader.y, frameLoader.width, frameLoader.height, result.image);
                    });
                }
            }

            Connections {
                target: model

                function onSelectedChanged() {
                    if (dir.usedByContainment && model.selected) {
                        gridView.currentIndex = model.index;
                    }
                }
            }

            onHoveredChanged: {
                if (hovered) {
                    // In list view, it behaves more like a menu, and menus always activate their items on a single click
                    if (Plasmoid.configuration.selectionMarkers && (Qt.styleHints.singleClickActivation || root.useListViewMode)) {
                        selectionButton = selectionButtonComponent.createObject(actions);
                    }

                    if (model.isDir) {
                        if (!main.GridView.view.isRootView || root.containsDrag) {
                            hoverActivateTimer.restart();
                        }

                        if (Plasmoid.configuration.popups && !root.useListViewMode) {
                            popupButton = popupButtonComponent.createObject(actions);
                        }
                    }
                } else if (!hovered) {
                    if (popupDialog != null) {
                        closePopup();
                    }

                    if (selectionButton) {
                        selectionButton.destroy();
                        selectionButton = null;
                    }

                    if (popupButton) {
                        popupButton.destroy();
                        popupButton = null;
                    }
                }
            }

            function openPopup() {
                if (folderViewDialogComponent.status === Component.Ready) {
                    impl.popupDialog = folderViewDialogComponent.createObject(impl);
                    impl.popupDialog.visualParent = icon;
                    impl.popupDialog.url = model.linkDestinationUrl;
                    impl.popupDialog.visible = true;
                }
            }

            PlasmaCore.ToolTipArea {
                id: toolTip

                active: (Plasmoid.configuration.toolTips || label.truncated)
                        && popupDialog === null
                        && !model.blank
                interactive: false
                location: root.useListViewMode ? (Plasmoid.location === PlasmaCore.Types.LeftEdge ? PlasmaCore.Types.LeftEdge : PlasmaCore.Types.RightEdge) : Plasmoid.location

                onContainsMouseChanged:  {
                    if (containsMouse && !model.blank) {
                        if (toolTip.active) {
                            toolTip.icon = main.displayIcon;
                            toolTip.mainText = main.displayName;

                            if (model.size !== undefined) {
                                toolTip.subText = model.type + "\n" + model.size;
                            } else {
                                toolTip.subText = model.type;
                            }
                        }

                        main.GridView.view.hoveredItem = main;
                    }
                }

                states: [
                    State { // icon view
                        when: !root.useListViewMode

                        AnchorChanges {
                            target: toolTip
                            anchors.horizontalCenter: parent.horizontalCenter
                        }

                        PropertyChanges {
                            target: toolTip
                            y: frameLoader.y + icon.y
                            width: Math.max(icon.paintedWidth, label.paintedWidth)
                            height: (label.y + label.paintedHeight) - y
                        }
                    },
                    State { // list view
                        when: root.useListViewMode

                        AnchorChanges {
                            target: toolTip
                            anchors.horizontalCenter: undefined
                        }

                        PropertyChanges {
                            target: toolTip
                            x: frameLoader.x
                            y: frameLoader.y
                            width: frameLoader.width
                            height: frameLoader.height
                        }
                    }
                ]
            }

            Loader {
                id: frameLoader

                x: root.useListViewMode ? 0 : Kirigami.Units.smallSpacing
                y: root.useListViewMode ? 0 : Kirigami.Units.smallSpacing

                property Item iconShadow: null
                property string prefix: ""

                sourceComponent: frameComponent
                active: impl.iconAndLabelsShouldlookSelected || model.selected
                asynchronous: true

                width: {
                    if (root.useListViewMode) {
                        if (main.GridView.view.overflowing) {
                            return parent.width - Kirigami.Units.smallSpacing;
                        } else {
                            return parent.width;
                        }
                    }

                    return parent.width - (Kirigami.Units.smallSpacing * 2);
                }

                height: root.useListViewMode
                                ? parent.height
                                // the smallSpacings are for padding
                                : icon.height + (Kirigami.Units.gridUnit * label.lineCount) + (Kirigami.Units.smallSpacing * 3)

                Kirigami.Icon {
                    id: icon

                    z: 2

                    states: [
                        State { // icon view
                            when: !root.useListViewMode

                            AnchorChanges {
                                target: icon
                                anchors.top: parent.top
                                anchors.horizontalCenter: parent.horizontalCenter
                            }
                        },
                        State { // list view
                            when: root.useListViewMode

                            AnchorChanges {
                                target: icon
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    ]

                    anchors {
                        topMargin: Kirigami.Units.smallSpacing
                        leftMargin: Kirigami.Units.smallSpacing
                    }

                    width: root.useListViewMode ? main.GridView.view.iconSize : (parent.width - 2 * Kirigami.Units.smallSpacing)
                    height: main.GridView.view.iconSize

                    opacity: {
                        if (root.useListViewMode && selectionButton) {
                            return 0.3;
                        }

                        if (model.isHidden) {
                            return 0.6;
                        }

                        return 1.0;
                    }

                    animated: false

                    // org.kde.trans: fall back to the Icon field of an unparsed .desktop entry
                    source: main.displayIcon
                }

                PlasmaExtras.ShadowedLabel {
                    id: label

                    z: 2 // So it's always above the highlight effect

                    states: [
                        State { // icon view
                            when: !root.useListViewMode

                            AnchorChanges {
                                target: label
                                anchors.top: icon.bottom
                                anchors.horizontalCenter: parent.horizontalCenter
                            }
                            PropertyChanges {
                                target: label
                                anchors.topMargin: Kirigami.Units.smallSpacing
                                width: parent.width - Kirigami.Units.smallSpacing
                                maximumLineCount: Plasmoid.configuration.textLines
                                horizontalAlignment: Text.AlignHCenter
                            }
                        },
                        State { // list view
                            when: root.useListViewMode

                            AnchorChanges {
                                target: label
                                anchors.left: icon.right
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            PropertyChanges {
                                target: label
                                anchors.leftMargin: Kirigami.Units.smallSpacing * 2
                                anchors.rightMargin: Kirigami.Units.smallSpacing * 2
                                width: parent.width - icon.width - (Kirigami.Units.smallSpacing * 4)
                                maximumLineCount: 1
                                horizontalAlignment: Text.AlignLeft
                            }
                        }
                    ]

                    color: {
                        if (!root.useListViewMode) {
                            // In this situation there's a shadow or a background rect, both of which are always black
                            return "white";
                        }

                        if (model.selected) {
                            return Kirigami.Theme.highlightedTextColor;
                        }

                        return Kirigami.Theme.textColor;

                    }
                    renderShadow: (!editor || editor.targetItem !== main) && !root.useListViewMode
                    opacity: model.isHidden ? 0.6 : 1

                    text: main.displayName
                    font.italic: model.isLink
                    wrapMode: (maximumLineCount === 1) ? Text.NoWrap : Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                }

                Component {
                    id: frameComponent

                    PlasmaExtras.Highlight {
                        // Workaround for a bug where the frameComponent does not
                        // get unloaded when items are dragged to a different
                        // place on the desktop.
                        visible: this === frameLoader.item
                        hovered: impl.iconAndLabelsShouldlookSelected
                        pressed: model.selected
                        active: Window.active
                    }
                }

                Component {
                    id: selectionButtonComponent

                    FolderItemActionButton {
                        element: model.selected ? "remove" : "add"

                        onClicked: {
                            dir.toggleSelected(positioner.map(index));
                            main.GridView.view.currentIndex = index;
                        }
                    }
                }

                Component {
                    id: popupButtonComponent

                    FolderItemActionButton {
                        visible: main.GridView.view.isRootView && (popupDialog == null)

                        element: "open"

                        onClicked: {
                            dir.setSelected(positioner.map(index));
                            main.GridView.view.currentIndex = index;
                            openPopup();
                        }
                    }
                }

                Component {
                    id: iconShadowComponent

                    DropShadow {
                        anchors.fill: icon

                        z: 1

                        verticalOffset: 1

                        radius: 5.0
                        samples: radius * 2 + 1
                        spread: 0.05

                        color: "black"

                        opacity: model.isHidden ? 0.3 : 0.6

                        source: icon
                    }
                }
            }

            Column {
                id: actions

                visible: {
                    if (main.GridView.view.isRootView && root.containsDrag) {
                        return false;
                    }

                    if (!main.GridView.view.isRootView && main.GridView.view.dialog && main.GridView.view.dialog.containsDrag) {
                        return false;
                    }

                    if (popupDialog) {
                        return false;
                    }

                    return true;
                }

                anchors {
                    left: frameLoader.left
                    top: frameLoader.top
                    leftMargin: root.useListViewMode ? (icon.x + (icon.width / 2)) - (width / 2) : 0
                    topMargin: root.useListViewMode ? (icon.y + (icon.height / 2)) - (height / 2) : 0
                }

                width: implicitWidth
                height: implicitHeight
            }

            Component.onCompleted: {
                if (Plasmoid.isContainment && main.GridView.view.isRootView && root.GraphicsInfo.api === GraphicsInfo.OpenGL) {
                    frameLoader.iconShadow = iconShadowComponent.createObject(frameLoader);
                }
            }
        }
    }
}
