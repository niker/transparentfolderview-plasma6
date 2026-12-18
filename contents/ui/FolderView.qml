/*
    SPDX-FileCopyrightText: 2014-2015 Eike Hein <hein@kde.org>
    SPDX-FileCopyrightText: 2023 Harald Sitter <sitter@kde.org>

    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick 2.15
import QtQuick.Layouts 1.15
import QtQml 2.15

import org.kde.plasma.plasmoid 2.0
import org.kde.kirigami 2.20 as Kirigami
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.kquickcontrolsaddons 2.0

import org.kde.private.desktopcontainment.folder as Folder
import "code/FolderTools.js" as FolderTools

FocusScope {
    id: main

    signal pressed()

    property QtObject model: dir
    property Item rubberBand: null

    property alias view: gridView
    property alias isRootView: gridView.isRootView
    property alias currentIndex: gridView.currentIndex
    property alias url: dir.url
    property alias status: dir.status
    property alias perStripe: positioner.perStripe
    property alias positionerApplet: positioner.applet
    // property alias positions: positioner.positions
    property alias errorString: dir.errorString
    property alias dragging: dir.dragging
    property alias dragInProgressAnywhere: dir.dragInProgressAnywhere
    property alias locked: dir.locked
    property alias sortMode: dir.sortMode
    property alias filterMode: dir.filterMode
    property alias filterPattern: dir.filterPattern
    property alias filterMimeTypes: dir.filterMimeTypes
    property alias showHiddenFiles: dir.showHiddenFiles
    property alias flow: gridView.flow
    property alias layoutDirection: gridView.layoutDirection
    property alias cellWidth: gridView.cellWidth
    property alias cellHeight: gridView.cellHeight
    property alias overflowing: gridView.overflowing
    property alias scrollLeft: gridView.scrollLeft
    property alias scrollRight: gridView.scrollRight
    property alias scrollUp: gridView.scrollUp
    property alias scrollDown: gridView.scrollDown
    property alias hoveredItem: gridView.hoveredItem
    property var history: []
    property var lastPosition: null
    property bool goingBack: false
    property Item backButton: null
    property var dialog: null
    property Item editor: null
    
    /*NEW*/property bool iconos: plasmoid.configuration.iconsHidden//true
        Binding {
        target: plasmoid.configuration
        property: "iconsHidden"
        value: iconos
    }

    property int previouslySelectedItemIndex: -1

    // org.kde.trans: per-icon state for the Fences-style layout (manual order and
    // use counters), owned by FolderViewLayer and kept in memory for the whole
    // plasmashell session. See ui/IconState.qml.
    property var iconState: null

    // org.kde.trans: turning the ranking on (or off), and opening an icon, have to
    // re-rank right away. The native model only reacts to sortMode changes and
    // `iconState` is bound once, so a property-change handler on it never fires -
    // IconState emits its own signal instead.
    Connections {
        target: main.iconState

        function onChanged() {
            // The first emission is iconState.load() during startup; the listing is
            // not populated then and every later pass starts on its own anyway.
            if (!folderViewCompleted) {
                return;
            }
            settlePolicy();
        }
    }

    property bool folderViewCompleted: false

    // Re-ranks the view a moment after an icon was opened, so that the "Most
    // used" mode can settle without twitching on every click.
    // org.kde.trans: applyOrder() with no argument is a no-op - it rebuilds the
    // current order and reports no change. The ranking has to go through the
    // policy, which is what reads the use counters.
    Timer {
        id: rankTimer
        interval: Kirigami.Units.humanMoment
        onTriggered: settlePolicy()
    }

    // The URL of the item shown at view index `viewIndex`, as a string.
    // org.kde.trans: FolderModel has no urlForIndex() - that method belongs to
    // PlacesModel (placesmodel.h), so asking the model for it yields a TypeError and
    // an empty list. The delegate already resolves the same value from `model.url`
    // (its own `entryUrl`), which is exactly what Positioner.indexForUrl() accepts.
    function delegateUrl(viewIndex) {
        var item = gridView.itemAtIndex(viewIndex);
        if (!item || item.blank === true) {
            return "";
        }
        var u = item.entryUrl;
        if (u === undefined || u === null) {
            return "";
        }
        u = String(u);
        return (u === "undefined") ? "" : u;
    }

    // The box a delegate really paints into: the cell of a grid is taller than the
    // picture plus its label, and it is padded, so testing the whole cell made the
    // reorder zones look tiny - a drop in the dead strip under a label still counted
    // as "on the icon". Falls back to the cell when the delegate cannot say.
    function visualRectOf(item) {
        var r = item ? item.visualRect : undefined;
        return (r === undefined || r === null) ? Qt.rect(item.x, item.y, item.width,
            item.height) : r;
    }

    // True when the point (cx, cy) lies inside the painted box of `item`.
    function inVisualRect(item, cx, cy) {
        var r = visualRectOf(item);
        return (cx >= r.x && cx < r.x + r.width
                && cy >= r.y && cy < r.y + r.height);
    }

    // The grid slot whose painted icon covers the point (cx, cy), given in coordinates
    // of gridView.contentItem. -1 when the point falls in the space between icons or
    // outside the view: only realized delegates are considered, which is exactly what
    // the user can aim at.
    function slotAtPoint(cx, cy) {
        for (var k = 0; k < gridView.count; ++k) {
            var item = gridView.itemAtIndex(k);
            if (!item || item.blank === true) {
                continue;
            }
            if (inVisualRect(item, cx, cy)) {
                return k;
            }
        }
        return -1;
    }

    // Where a drop on the icon in slot `slot` belongs: 0 = before it, 1 = on top of
    // it (no reorder - let Plasma open the file with the icon), 2 = after it. The
    // hovered cell is split along the axis the icons flow in, so aiming for the narrow
    // gap between two icons is enough to reorder instead of launching.
    function thirdForDrop(item, cx, cy, horizontal) {
        var r = visualRectOf(item);
        var rel = horizontal ? (cx - r.x) / Math.max(1, r.width)
                             : (cy - r.y) / Math.max(1, r.height);
        // The two reorder zones are deliberately wider than the "open it" zone: the
        // delegate cell is broader than the picture inside it, so a plain third felt
        // like a narrow stripe while the middle - which triggers Plasma's native file
        // action - covered most of the icon.
        if (rel < 0.45) {
            return 0;
        }
        return (rel > 0.55) ? 2 : 1;
    }

    // A debug list of the rows the model currently reports as selected, as
    // "slot:row:name" - the delegate highlight follows exactly this state.
    function selectedList(tag) {
        var s = "";
        for (var i = 0; i < gridView.count; ++i) {
            var item = gridView.itemAtIndex(i);
            if (!item || item.blank === true) {
                continue;
            }
            var row = positioner.map(item.index);
            if (dir.isSelected(row)) {
                s += " " + i + ":" + row + ":"
                   + String(item.entryUrl).split("/").pop();
            }
        }
        console.log("[TRANSDBG] " + tag + " sel=" + s);
        return s;
    }

    // org.kde.trans: a *policy* pass (the "Most used" re-rank, or the manual-order
    // restore) is not a drag - nobody grabbed an icon whose new slot should stay
    // highlighted. Positioner::move() returns the landing slot and applyOrder()
    // assigns it to gridView.currentIndex, and the currentIndex handler feeds that row
    // into the model selection, so every re-rank left icons selected after a shuffle
    // that was really the fence's own doing. The user asked for nothing to be selected
    // when the ranking moves things, which is also what clicking empty desktop does:
    // the containment's own mouse handler sets currentIndex to -1 and clears the
    // selection.
    function clearSelectionEntirely() {
        gridView.currentIndex = -1;
        dir.clearSelection();
    }

    // The icons touched by the most recent programmatic reorder. move() finishes with
    // m_folderModel->updateSelection(sourceRows, true) (positioner.cpp:524), so exactly
    // these rows can come back highlighted from our own doing.
    property var movedUrls: []

    // What is selected right now, split by who put it there. "n" counts the highlighted
    // delegates; "foreign" is true when at least one of them is not an icon we moved.
    // Since move() only ever selects its own source rows, a foreign row can only be the
    // user - a click, or a rubber band in progress - and the clearing window must let go
    // of the fence the moment that happens.
    function selectionState() {
        var known = main.movedUrls.length > 0;
        var mine = {};
        for (var m = 0; m < main.movedUrls.length; ++m) {
            var mu = String(main.movedUrls[m]);
            mine[mu] = true;
            mine[mu.split("/").pop()] = true;
        }

        var n = 0;
        var foreign = false;
        for (var i = 0; i < gridView.count; ++i) {
            var item = gridView.itemAtIndex(i);
            if (!item || item.blank === true) {
                continue;
            }
            if (!dir.isSelected(positioner.map(item.index))) {
                continue;
            }
            ++n;
            if (known) {
                var eu = String(item.entryUrl);
                if (!mine[eu] && !mine[eu.split("/").pop()]) {
                    foreign = true;
                }
            }
        }
        return { n: n, foreign: foreign };
    }

    // After a manual reorder only the dragged icon stays selected. The native drop
    // handler marks every row it touched as selected, which left both swapped icons
    // highlighted.
    function normalizeSelection(url) {
        if (url.length === 0) {
            return;
        }
        var row = -1;
        for (var i = 0; i < gridView.count; ++i) {
            if (delegateUrl(i) === url) {
                row = positioner.map(gridView.itemAtIndex(i).index);
                break;
            }
        }
        // The idiom the containment itself uses when an icon is clicked: wipe the whole
        // model selection and put one row back. updateSelection(rows, false) reads like
        // the documented way to un-select a list of rows, but it demonstrably changed
        // nothing - the journal kept reporting the two rows the drop handler had marked
        // as selected still selected after every call.
        dir.clearSelection();

        if (row !== -1) {
            dir.setSelected(row);
        }

        console.log("[TRANSDBG] NORM row=" + row);
        selectedList("NORM-after");
    }

    // Slot index to hand to IconState.moveInOrder(), which splices the entry out and
    // re-inserts it at the index the list must have afterwards. The source slot still
    // holds the dragged icon, so every target behind it has to shift down by one.
    function insertIndexForTarget(from, slot, edge) {
        var target = (edge === 0) ? slot : slot + 1;
        return (slot > from) ? target - 1 : target;
    }

    // The realized, non-blank delegates as { slot, url } pairs, in the order the
    // positioner currently lays them out. `slot` is the *grid* index - the number
    // Positioner::move() speaks - while the position in the list is the compact
    // index of the item among the real ones. The two are only the same while the
    // stored grid has no hole: rowCount() is lastRow()+1, so one blank cell in the
    // middle makes gridView.count larger than the number of items and every compact
    // index behind the hole sits left of its slot. Feeding compact indices to
    // move() was what landed a hop two slots away from where it was asked for.
    function collectSlots() {
        var entries = [];
        for (var i = 0; i < gridView.count; ++i) {
            var u = delegateUrl(i);
            if (u.length > 0) {
                entries.push({ slot: i, url: u });
            }
        }
        return entries;
    }

    // The URLs shown by the view, in the order the positioner currently lays them out.
    function collectUrls() {
        var urls = [];
        var entries = collectSlots();
        for (var i = 0; i < entries.length; ++i) {
            if (urls.indexOf(entries[i].url) === -1) {
                urls.push(entries[i].url);
            }
        }
        return urls;
    }

    // True when `urls` is known to be the whole folder, so that state of anything
    // missing from it may really be dropped. A GridView only realizes the delegates
    // inside its viewport (cacheBuffer helps but does not promise anything) and the
    // model may still be listing, so "the view shows 3 of 4" and "the folder has 3
    // items" look identical from here. Both save sites used to trust the view alone,
    // which is what kept shrinking manualOrder on disk by one icon per start.
    function listingIsComplete(urls) {
        if (!viewIsSettled()) {
            return false;
        }
        // FolderModel::Status: Ready = 0, Listing = 1 (see positioner.cpp, which
        // defers every move while status() == Listing). A model that is still
        // listing simply has not told us about the tail of the folder yet.
        try {
            if (typeof dir.status === "number" && dir.status !== 0) {
                return false;
            }
        } catch (err) {
            // No status exposed: fall through to the counts below.
        }
        try {
            if (typeof dir.count === "number" && Number.isFinite(dir.count)
                && dir.count > urls.length) {
                return false;
            }
        } catch (err) {
        }
        return true;
    }

    // True once every real (non-blank) item of the view has a delegate, i.e. once
    // collectUrls() can see all of them. A GridView only realises the delegates that
    // are inside its viewport, so right after a listing or a layout change the count
    // is short and an order computed from it would drop the tail - which is what left
    // stale entries behind (a duplicated icon, or an empty cell in the middle).
    function viewIsSettled() {
        var wanted = 0;
        for (var i = 0; i < gridView.count; ++i) {
            var item = gridView.itemAtIndex(i);
            if (item && item.blank !== true) {
                ++wanted;
            }
        }
        // A slot without a realized delegate means the listing is only partly
        // materialised: comparing just the realised items with collectUrls() made a
        // two-delegate view of a four-icon folder look complete, and ordering then
        // rewrote the whole order - and the saved state - from those two icons.
        for (var k = 0; k < gridView.count; ++k) {
            if (!gridView.itemAtIndex(k)) {
                return false;
            }
        }
        return wanted > 0 && collectUrls().length === wanted;
    }

    // Rewrites the grid so that it is a dense sequence: item i always sits in slot
    // i, there are never empty cells in the middle. The C++ positioner stores the
    // sparse grid it was given, so this is what turns it back into a list.
    //
    // The stored shape is decided by Positioner (positioner.cpp):
    //   positions = { "<WxH>": [numStripes, perStripe,
    //                            url, stripe, pos, url, stripe, pos, ...] }
    // headerSize 2, bucketSize 3 (PositionsConstants), the key of each bucket is the
    // string form of FolderModel::UrlRole - exactly what delegateUrl() returns - and
    // stripe/pos are derived from the *view* index with perStripe. Anything else
    // (a list of strings, a count header, col/row tuples) fails the size check in
    // loadAndApplyPositionsConfig(), which then resets the header and applies no
    // order at all - that is why the manual order was never restored.
    function writeCompactPositions() {
        if (!positioner.applet) {
            return;
        }
        var cfg = positioner.applet.configuration;
        if (!cfg) {
            return;
        }

        // perStripe must be the value the positioner itself uses, because it is what
        // turns a view index into (stripe, pos) and what the header advertises.
        var perStripe = positioner.perStripe;
        if (!(perStripe > 0)) {
            return;
        }

        var urls = collectUrls();
        var n = urls.length;
        if (n < 1) {
            return;
        }

        var list = [String(1 + Math.floor((n - 1) / perStripe)), String(perStripe)];
        for (var i = 0; i < n; ++i) {
            list.push(urls[i], String(Math.floor(i / perStripe)), String(i % perStripe));
        }

        var res = resolutionKey();
        if (res.length === 0) {
            // Without the resolution the C++ positioner cannot read the grid back,
            // so writing it under a made-up key would only add noise.
            return;
        }

        var all = {};
        try {
            var old = cfg.positions;
            if (typeof old === "string" && old.indexOf("{") === 0) {
                old = JSON.parse(old);
            } else {
                old = null; // a value written in an older, unreadable shape
            }
            if (old && typeof old === "object") {
                for (var key in old) {
                    var v = old[key];
                    if (key !== res && v instanceof Array && v.length >= 2
                        && (v.length - 2) % 3 === 0) {
                        all[key] = v;
                    }
                }
            }
        } catch (err) {
        }
        all[res] = list;
        cfg.positions = JSON.stringify(all);
    }

    // Moves rows until the view matches `desired` (a list of URLs), using only
    // pairwise swaps. See applyOrder() for why single moves are unusable.
    function applyOrder(desired) {
        if (!positioner.enabled || !positioner.applet) {
            return;
        }
        var slots = collectSlots();
        var urls = [];
        for (var s0 = 0; s0 < slots.length; ++s0) {
            urls.push(slots[s0].url);
        }
        var n = urls.length;
        if (n < 2) {
            return;
        }

        var list = urls.slice();
        var target = [];
        var used = {};
        if (desired && desired.length) {
            for (var d = 0; d < desired.length; ++d) {
                if (list.indexOf(desired[d]) !== -1 && !used[desired[d]]) {
                    target.push(desired[d]);
                    used[desired[d]] = true;
                }
            }
        }
        for (var k = 0; k < n; ++k) {
            if (!used[list[k]]) {
                target.push(list[k]);
            }
        }

        // Positioner::move() takes flat (from, to) pairs of proxy slots. Read through,
        // positioner.cpp:404-531 applies a *complete bijection* over the occupied slots
        // exactly once per call: `sourceRows` is snapshotted before anything is written
        // (L421-437), so every pair carries the row that originally sat at its source;
        // a target that is itself one of the "from"s is accepted as-is, which is what
        // keeps the shove-forward branch at L467 from firing; and a vacated slot is only
        // dropped when no other pair targets it (L500). Listing every occupied slot once
        // as a source and once as a destination lands the whole permutation in a single
        // call: an icon that stays put is, by definition of a bijection, not another
        // icon's destination, so every occupied destination still resolves to a slot
        // listed in fromIndices.
        //
        // The pass used to pair up only *disjoint* swaps and leave everything else to
        // policyTimer. A rotation has no disjoint pair to offer: dragging the last of 80
        // icons to the top converged one swap per pass, a few hundred ms apart, which is
        // the ~20 s shuffle this replaces. One call means one layout pass, so all the
        // delegates move together instead of queueing behind each other.
        var slotOf = {};
        for (var s1 = 0; s1 < n; ++s1) {
            slotOf[list[s1]] = slots[s1].slot;
        }

        var moves = [];
        var moved = [];
        for (var i2 = 0; i2 < n; ++i2) {
            var from = slotOf[target[i2]];
            if (from === undefined) {
                // No real grid slot for that url: leave it alone rather than risk a
                // one-sided move, which the positioner answers by shoving the icon to
                // the next blank cell far away.
                continue;
            }
            if (from === slots[i2].slot) {
                // Already in place. Leaving the identity pairs out is not cosmetic:
                // move() selects every slot handed to it as a source, so emitting them
                // highlighted the whole fence on every pass and handed the clearing
                // window several seconds of selection to fight - the blinking that made
                // icons unselectable after a move.
                continue;
            }
            moves.push(from, slots[i2].slot);
            moved.push(target[i2]);
        }
        main.movedUrls = moved;

        var changed = false;
        if (moves.length) {
            iconState.reordering = true;
            var rc = -1;
            try {
                // rc is deliberately not fed to gridView.currentIndex: move() returns
                // only the first destination of the batch, and the currentIndex handler
                // pushes that row into the model selection - an arbitrary icon left
                // highlighted after a shuffle nobody asked for.
                rc = positioner.move(moves);
                changed = true;
            } catch (err) {
                main.holeDiag("ao|throw " + err);
            }
            iconState.reordering = false;
            // A whole-permutation batch is n pairs; anything smaller means the view and
            // the wanted order really did differ in only a couple of places. rc -1 is not
            // a failure: the positioner defers the batch while FolderModel is listing and
            // replays it from sourceStatusChanged().
            main.holeDiag("ao|n" + n + " moves" + (moves.length / 2) + " rc" + rc);
        }

        // Always rewrite, even when the order was already right: the stored grid
        // may still be a sparse one from before.
        gridView.forceLayout();
        writeCompactPositions();
        return changed;
    }

    // Applies the policy of the current mode: ranked by use count, or by the
    // manual order, with unknown items appended at the end.
    // Waits until the view has really realized every delegate before re-ranking.
    // A GridView only creates delegates for the visible area and only after a
    // layout pass, so collectUrls() is often shorter than the model right after a
    // listing; ordering then compares lists of different lengths and does nothing.
    // org.kde.trans: the resolution key Positioner uses for its `positions` map is
    // "<floor(w)>x<floor(h)>" of FolderModel::screenGeometry (positioner.cpp:
    // updateResolution()). It must be taken from the model and not from the QML
    // context root: inside this file `root` is the *containing* applet (main.qml),
    // whose screenGeometry can differ from - or be missing next to - the one the
    // C++ side keys its grid by, which would leave the saved order under a key
    // nobody ever loads.
    function resolutionKey() {
        var candidates = [dir.screenGeometry, main.screenGeometry, Plasmoid.screenGeometry];
        for (var i = 0; i < candidates.length; ++i) {
            var g = candidates[i];
            if (g && Number.isFinite(g.width) && Number.isFinite(g.height)
                && g.width >= 1 && g.height >= 1) {
                return Math.floor(g.width) + "x" + Math.floor(g.height);
            }
        }
        return "";
    }

    // org.kde.trans: declared on `main`, NOT on `root`. In this file `root` is the
    // outer applet object, and assigning an unknown property to it raises
    // "Cannot assign to non-existent property" which aborts settlePolicy() before
    // policyTimer.restart() - that silently disabled every reordering pass.
    property int policyTries: 0

    // How many single swaps the current settling run has already performed. Bounds
    // the converge loop in applyPolicy() so a positioner that never settles cannot
    // spin the timer forever.
    property int policySwaps: 0

    function settlePolicy() {
        main.policyTries = 0;
        main.policySwaps = 0;
        policyTimer.restart();
    }

    // org.kde.trans: how long the removal pass below has been waiting for the view
    // to realize every delegate, and how many holes it has already closed.
    property int removalTries: 0
    property int holeTries: 0
    property bool probed: false

    // org.kde.trans: TEMPORARY diagnostic channel (see the holeDiag entry in
    // contents/config/main.xml). Records one compact line per decision of the
    // delete-reflow path, newest last, capped so the config file stays sane.
    function holeDiag(msg) {
        // org.kde.trans: silent unless the entry already exists on disk (seed it by
        // hand to debug). Unconditional writes made every move/delete a config save,
        // and a save racing Plasma's containment renumbering is a prime suspect for
        // the historic "adding a fence reset the other fences" clobber.
        if (String(Plasmoid.configuration.holeDiag ?? "") === "") {
            return;
        }
        try {
            var prev = String(Plasmoid.configuration.holeDiag ?? "");
            var line = Date.now() + ":" + msg;
            var next = (prev.length > 1400 ? prev.slice(prev.length - 1400) + "|" : prev)
                + line;
            Plasmoid.configuration.holeDiag = next;
        } catch (err) {
        }
    }

    // org.kde.trans: TEMPORARY diagnostic channel (see the modelDiag entry in
    // contents/config/main.xml). Describes the MODEL, not our view: how many rows
    // Plasma's FolderModel exposes and which of them are blanks.
    function modelDiag(msg) {
        // org.kde.trans: silent unless the entry already exists on disk, see holeDiag.
        if (String(Plasmoid.configuration.modelDiag ?? "") === "") {
            return;
        }
        try {
            var prev = String(Plasmoid.configuration.modelDiag ?? "");
            var line = Date.now() + ":" + msg;
            var next = (prev.length > 3000 ? prev.slice(prev.length - 3000) + "|" : prev)
                + line;
            Plasmoid.configuration.modelDiag = next;
        } catch (err) {
        }
    }

    // One-line description of the model as it stands right now.
    function dumpModel(tag) {
        var s = "";
        try {
            // QAbstractItemModel has no `count`, and FolderModel does not expose
            // rowCount() to QML either (calling it threw, which aborted the whole
            // dump and left it empty). The view bound to the model is the only
            // reliable row count; Positioner::isBlank() says which of those rows
            // are real cells holding no icon - an interior one is the visible gap.
            var n = Number(gridView.count ?? -1);
            s = "v" + n + " en" + (positioner && positioner.enabled ? 1 : 0);
            for (var i = 0; i < n && i < 12; ++i) {
                var u = "";
                try {
                    u = String(delegateUrl(i) ?? "");
                } catch (err) {
                    u = "throw" + err;
                }
                var b = "?";
                try {
                    if (positioner && typeof positioner.isBlank === "function") {
                        b = positioner.isBlank(i) ? "B" : "-";
                    }
                } catch (err) {
                    b = "!" + err;
                }
                s += " " + i + b + ":" + String(u).split("/").pop();
            }
            // One-shot: say which accessors actually exist, so the dump is
            // interpretable rather than just empty.
            if (!main.probed) {
                main.modelDiag("acc|rowCount" + (typeof dir.rowCount)
                    + ",index" + (typeof dir.index) + ",data" + (typeof dir.data)
                    + ",hasChildren" + (typeof dir.hasChildren)
                    + ",colCount" + (typeof dir.columnCount));
            }
        } catch (err) {
            s = "dumpThrow " + err;
        }
        main.modelDiag(tag + "|n" + Number(dir.count ?? -1) + "|" + s.trim());
    }

    // One-shot inventory of the model's QML-exposed members that could plausibly
    // drop a blank row. Written once, so the answer is always in the config.
    function probeModelApi() {
        try {
            var hits = [];
            var re = /^(is|set|reload|sort|row|pos|blank|compact|insert|remove|move|count|status)/i;
            for (var k in dir) {
                if (re.test(k)) {
                    hits.push(k);
                }
            }
            main.modelDiag("api|" + hits.sort().join(","));
            // Explicit probe: `for in` on a C++ model only lists what the engine
            // enumerates, so ask for the interesting names one by one.
            var want = ["setRowLayout", "rowLayout", "sortMode", "setSortMode",
                "sortRole", "setSortRole", "sortDescending", "setSortDescending",
                "setSortLocaleAware", "setHiddenFiles", "reload", "setBlank",
                "removeBlankRows", "isBlank", "move", "removeRow", "removeRows",
                "setData", "setHeaderData", "itemDelegates", "setItemDelegate"];
            var have = [];
            for (var n = 0; n < want.length; ++n) {
                if (typeof dir[want[n]] !== "undefined") {
                    have.push(want[n]);
                }
            }
            main.modelDiag("want|" + have.join(","));
        } catch (err) {
            main.modelDiag("api|throw " + err);
        }
    }

    // The index of the first empty cell that still has a real icon directly behind
    // it - the hole a delete or a drag-out leaves behind, because the positioner keeps
    // every other icon exactly where it was. -1 means the grid is dense.
    function firstHole() {
        var blank = -1;
        for (var i = 0; i < gridView.count; ++i) {
            if (!gridView.itemAtIndex(i)) {
                // org.kde.trans: a delegate the GridView has not realized yet says
                // nothing about holes. The old code gave up here, and because the
                // blank cell a delete leaves has no delegate at all, firstHole()
                // answered "no hole" forever and the gap never closed.
                continue;
            }
            if (delegateUrl(i).length === 0) {
                if (blank === -1) {
                    blank = i;
                }
            } else if (blank !== -1) {
                // Adjacency matters. A blank run that ends on another blank is a
                // trailing vacancy, not a hole: handing its first cell to
                // Positioner::move() as a target moves the last icon into a cell the
                // view does not treat as free, and the pass left r.txt at stripe 0
                // position 3 with a fresh hole at position 2 while the straggler in
                // stripe 1 stayed put. Only a blank with an icon directly behind it
                // is the hole a delete leaves.
                return blank;
            }
        }
        main.holeDiag("fh|count" + gridView.count + "|blank" + blank + "|=\"" + (blank === -1 ? "none" : "hole") + "\"");
        return -1;
    }

    // Closes exactly one hole: the first icon behind the hole steps into it, so the
    // vacancy walks one cell to the right per pass and converges on the end of the
    // grid. Moving the *last* icon instead only teleports the gap to wherever that
    // icon was. Positioner::
    // move() (pos-master.cpp:470) leaves a blank destination alone - that is how
    // dragging an icon into an empty desktop cell works - while a destination that
    // already holds an icon is pushed on to the next free slot, so only a blank slot
    // may be handed to it as a target.
    function closeOneHole() {
        if (!positioner.applet) {
            main.holeDiag("co|noApplet");
            return false;
        }
        var hole = firstHole();
        if (hole === -1) {
            return false;
        }
        var last = -1;
        for (var i = hole + 1; i < gridView.count; ++i) {
            if (!gridView.itemAtIndex(i)) {
                // Unrealized slot: it cannot be a move source in this pass.
                continue;
            }
            if (delegateUrl(i).length > 0) {
                last = i;
                break;
            }
        }
        if (last === -1) {
            main.holeDiag("co|hole" + hole + "|noSource");
            return false;
        }
        iconState.reordering = true;
        var movedIdx = -1;
        try {
            movedIdx = positioner.move([last, hole]);
        } catch (err) {
            main.holeDiag("co|throw " + err);
        }
        iconState.reordering = false;
        // Positioner::move() defers while FolderModel is still listing
        // (pos-master.cpp:412) and returns -1; sourceStatusChanged() replays the
        // queued moves as soon as the model leaves Listing (pos-master.cpp:579).
        // Assigning -1 would clear the selection for a move that has not landed.
        if (movedIdx >= 0) {
            gridView.currentIndex = movedIdx;
        }
        main.holeDiag("co|move " + last + "->" + hole + "|idx" + movedIdx);
        gridView.forceLayout();
        writeCompactPositions();
        return true;
    }

    // org.kde.trans: the gap a delete leaves is not a blank row. Measured live: with
    // one file removed the GridView holds exactly one delegate per surviving file
    // (count 4 for 4 files, no delegate with an empty url), because the survivors keep
    // the absolute slots saved by Positioner::savePositionsConfig() - sourceRowsRemoved()
    // (pos-master.cpp:789) replays loadAndApplyPositionsConfig() and puts them straight
    // back on their old cells. So the view index space is dense while the *grid* has an
    // empty cell, which is why firstHole() - a scan over view indices - reports "no
    // hole" and closeOneHole() has nothing to move.
    //
    // The only code that rebuilds the slot map densely is Positioner::initMaps(), and
    // sourceLayoutChanged() (pos-master.cpp:813) calls it only when sortMode() != -1.
    // That is exactly why switching to "ByName" fixes the gap and why "Unsorted" and
    // "Most used" never do. Positioner::reset() (pos-master.cpp:391) is the Q_INVOKABLE
    // door to the same rebuild: initMaps() over the current row count, then
    // updatePositionsList() + savePositionsConfig(), which rewrites the saved geometry
    // as 0..n-1. reset() also drops the manual arrangement, so the pruned order is
    // re-applied through applyOrder() - Positioner::move() defers while the model is
    // still listing and replays itself, so no wait is needed here.
    // org.kde.trans: the cell each delegate is actually painted in, derived from its
    // coordinates - the only trustworthy picture of where an icon sits. View indices
    // are dense after a delete (one delegate per surviving file), so they say nothing;
    // the cells do.
    function cellOfViewIndex(i) {
        var it = gridView.itemAtIndex(i);
        if (!it || !(gridView.cellWidth > 0) || !(gridView.cellHeight > 0)) {
            return null;
        }
        return { col: Math.round(it.x / gridView.cellWidth),
                 row: Math.floor(it.y / gridView.cellHeight) };
    }

    // Cells inside an occupied row that hold no icon, ordered left-to-right from the
    // top. A blank delegate (the cell a delete vacates) and a cell no delegate covers
    // at all both count; trailing vacancies after the last icon do not.
    function vacancyCells() {
        var out = [];
        if (!gridView || gridView.count < 1) {
            return out;
        }
        var cw = gridView.cellWidth, ch = gridView.cellHeight;
        if (!(cw > 0) || !(ch > 0)) {
            return out;
        }
        var rows = {}, anyIcon = false;
        for (var i = 0; i < gridView.count; ++i) {
            var it = gridView.itemAtIndex(i);
            if (!it) {
                continue;
            }
            var col = Math.round(it.x / cw), row = Math.floor(it.y / ch);
            if (col < 0 || row < 0) {
                continue;
            }
            if (!rows[row]) {
                rows[row] = {};
            }
            if (it.blank === true || delegateUrl(i).length === 0) {
                rows[row][col] = "blank";
            } else {
                rows[row][col] = "icon";
                anyIcon = true;
            }
        }
        if (!anyIcon) {
            return out;
        }
        // A vacancy is any cell inside a row's icon span that holds no icon - a
        // blank delegate, or no delegate at all. Cells after the last icon of a
        // row are spare room, not gaps, so they are deliberately excluded.
        var rowKeys = Object.keys(rows).map(function (r) { return parseInt(r, 10); });
        rowKeys.sort(function (a, b) { return a - b; });
        for (var k = 0; k < rowKeys.length; ++k) {
            var r = rowKeys[k], first = -1, last = -1;
            for (var c = 0; c <= 512; ++c) {
                if (rows[r][c] === "icon") {
                    if (first < 0) {
                        first = c;
                    }
                    last = c;
                }
            }
            if (first < 0) {
                continue;
            }
            for (var g = first; g <= last; ++g) {
                if (rows[r][g] !== "icon") {
                    out.push({ row: r, col: g });
                }
            }
        }
        return out;
    }

    // How many cells GridView puts in one row. move() addresses cells by their
    // flattened view index, so a target column has to be converted with this.
    function cellsPerRow() {
        if (!gridView || !(gridView.width > 0) || !(gridView.cellWidth > 0)) {
            return 1;
        }
        return Math.max(1, Math.floor(gridView.width / gridView.cellWidth));
    }

    function reflowAfterRemoval() {
        if (!positioner.enabled || !positioner.applet) {
            main.holeDiag("re|skip pos" + positioner.enabled);
            return false;
        }
        var before = collectSlots().length;
        dumpCells("pre");

        // Two independent things can be wrong and the old code tested only one of
        // them: hasVisualGap() looks for an empty cell *between* two icons, while the
        // cell a delete leaves is usually at the end of the row and shows up as the
        // GridView holding more delegates than there are files (measured live: 4
        // cells for 3 files, cell 3 blank, so hasVisualGap() said "clean" and this
        // function bailed out without moving anything).
        var vacancies = vacancyCells();
        if (!hasVisualGap() && vacancies.length === 0) {
            if (gridView.count > before) {
                main.holeDiag("re|blankOnly c" + gridView.count + " n" + before);
            } else {
                main.holeDiag("re|clean n" + before);
                return false;
            }
        }

        // Positioner::reset() only rebuilds the slot map and rewrites `positions`
        // (pos-master.cpp:813) - it never moves a delegate, so the cell the deleted
        // icon occupied stayed empty on screen even though the saved grid looked
        // dense. Only Positioner::move() relocates icons, which is why switching the
        // sort mode (a full source relayout) was the only thing that ever closed it.
        //
        // Ask for every needed shift at once: each icon in front of which a vacancy
        // sits moves left by the number of vacancies before it. move() takes one flat
        // [from,to,...] batch of proxy rows, shoves an occupant aside unless the
        // destination is blank (pos-master.cpp:467) and defers the whole batch while
        // FolderModel is still listing (pos-master.cpp:412), replaying it from
        // sourceStatusChanged() (pos-master.cpp:579) as soon as the listing ends.
        var batch = [];
        for (var i = 0; i < gridView.count && i < 256; ++i) {
            if (delegateUrl(i).length === 0) {
                continue;
            }
            var cell = cellOfViewIndex(i);
            if (!cell) {
                continue;
            }
            var left = 0;
            for (var v = 0; v < vacancies.length; ++v) {
                if (vacancies[v].row === cell.row && vacancies[v].col < cell.col) {
                    ++left;
                } else if (vacancies[v].row < cell.row) {
                    ++left;
                }
            }
            if (left > 0) {
                // move() speaks proxy rows, and a proxy row is the cell flattened
                // with the model's own row count - not with the number of columns
                // that fit in the viewport. cellsPerRow() was 10 here while the
                // model had 5 rows, so every target landed nine rows down.
                var stride = Math.max(1, Number(gridView.count));
                var toCol = cell.col - left;
                var to = cell.row * stride + toCol;
                if (toCol >= 0 && to !== i) {
                    // Positioner::move() refuses an occupied destination by walking
                    // `to` forward until it finds a blank row (pos-master.cpp:475).
                    // A delete compacts the model itself, so a target that already
                    // holds an icon needs no move at all - asking would scatter the
                    // icon to the far end of the grid instead of shifting it left.
                    if (delegateUrl(to).length === 0) {
                        batch.push(i, to);
                    } else {
                        main.holeDiag("re|busy " + i + "->" + to);
                    }
                }
            }
        }
        var moved = false;
        if (batch.length >= 2) {
            iconState.reordering = true;
            var rc = -1;
            try {
                rc = positioner.move(batch);
            } catch (err) {
                main.holeDiag("re|throw " + err);
            }
            iconState.reordering = false;
            if (rc >= 0) {
                gridView.currentIndex = rc;
            }
            main.holeDiag("re|batch " + (batch.length / 2) + " rc" + rc);
            moved = true;
            gridView.forceLayout();
            writeCompactPositions();
        }

        // Nothing matched the cell model (an older Plasma without move(), a view that
        // has not laid out yet): fall back to the one-hole-at-a-time walk.
        if (!moved) {
            for (var pass = 0; pass < 64; ++pass) {
                if (!closeOneHole()) {
                    break;
                }
                moved = true;
            }
        }
        main.holeDiag("re|moves " + (moved ? "yes" : "no")
            + " n" + collectSlots().length);
        if (!moved) {
            // Nothing could be moved (an older Plasma without move(), or a hole with
            // no icon behind it): fall back to the dense rebuild of the slot map.
            try {
                positioner.reset();
                if (iconState && iconState.manualOrder.length > 1) {
                    applyOrder(iconState.manualOrder);
                    main.holeDiag("re|order " + iconState.manualOrder.length);
                }
                gridView.forceLayout();
                writeCompactPositions();
            } catch (err) {
                main.holeDiag("re|throw " + err);
            }
        }
        repairChangedPositions();
        // true = "a blank cell may still be on screen", which makes the removal
        // timer run another bounded pass; false = the delegate count matches the
        // file count and there is nothing left to compact.
        return gridView.count > collectSlots().length;
    }

    // org.kde.trans: `changedPositions` is the per-URL override map the C++
    // Folder.Positioner writes next to `positions`. A delete leaves entries for the
    // vanished URL behind, and those stale slots are what keep an icon painted one
    // cell to the right of its (already dense) model row - the visible gap. Drop the
    // overrides that no longer describe a legal cell; the fresh dense layout written
    // by writeCompactPositions() then wins.
    function repairChangedPositions() {
        // Instrumented entry: the map demonstrably holds a hole after a delete
        // while this function logged nothing at all, so either it was never
        // reached or one of its guards returned silently. Say which.
        main.holeDiag("cp|in ap" + (positioner.applet ? 1 : 0)
            + " cfg" + (positioner.applet && positioner.applet.configuration ? 1 : 0));
        if (!positioner.applet || !positioner.applet.configuration) {
            return;
        }
        var cfg = positioner.applet.configuration;
        var raw = "";
        try {
            raw = cfg.changedPositions;
            main.holeDiag("cp|raw " + String(raw).length);
        } catch (err) {
            main.holeDiag("cp|throw " + err);
            return;
        }
        if (!raw || String(raw).length < 3) {
            return;
        }
        var map = null;
        try {
            map = JSON.parse(raw);
        } catch (err) {
            map = null;
        }
        if (!map || typeof map !== "object") {
            cfg.changedPositions = "";
            main.holeDiag("cp|unparsable cleared");
            return;
        }
        var perStripe = positioner.perStripe > 0 ? positioner.perStripe : 1;
        var live = collectUrls();
        var stripes = 1 + Math.floor((live.length - 1) / perStripe);
        var keys = Object.keys(map);
        var dropped = 0;
        for (var k = 0; k < keys.length; ++k) {
            var url = keys[k];
            var v = map[url];
            var ok = false;
            if (url.length > 0 && v instanceof Array && v.length >= 3) {
                var res = String(v[0]);
                var stripe = parseInt(v[1], 10);
                var pos = parseInt(v[2], 10);
                ok = res === resolutionKey()
                    && live.indexOf(url) !== -1
                    && isFinite(stripe) && isFinite(pos)
                    && stripe >= 0 && stripe < stripes
                    && pos >= 0 && pos < perStripe;
            }
            if (!ok) {
                delete map[url];
                ++dropped;
            }
        }
        // A delete only ever drops its own entry from this map, so the survivors
        // keep their old absolute slots and the map grows a hole - measured live:
        // slots 1,2,3 with slot 0 free while `positions` was dense 0,1,2,3. That
        // hole is what reappears as a gap when the fence is restored, because the
        // Positioner restores every URL to its own recorded slot. Renumber each
        // stripe densely in the existing order: the manual order survives, the
        // hole does not.
        var stripesMap = {};
        for (var kk = 0; kk < keys.length; ++kk) {
            if (!(map[keys[kk]] instanceof Array)) {
                continue;
            }
            var sv = parseInt(map[keys[kk]][1], 10);
            var sid = isFinite(sv) ? String(sv) : "0";
            if (!stripesMap[sid]) {
                stripesMap[sid] = [];
            }
            stripesMap[sid].push(keys[kk]);
        }
        var renumbered = 0;
        var stripeIds = Object.keys(stripesMap);
        for (var s1 = 0; s1 < stripeIds.length; ++s1) {
            var group = stripesMap[stripeIds[s1]];
            group.sort(function (a, b) {
                return (parseInt(map[a][2], 10) || 0) - (parseInt(map[b][2], 10) || 0);
            });
            for (var g1 = 0; g1 < group.length; ++g1) {
                if (parseInt(map[group[g1]][2], 10) !== g1) {
                    map[group[g1]][2] = String(g1);
                    ++renumbered;
                }
            }
        }
        if (dropped > 0 || renumbered > 0) {
            var kept = Object.keys(map);
            cfg.changedPositions = kept.length ? JSON.stringify(map) : "";
            main.holeDiag("cp|drop" + dropped + " keep" + kept.length
                + " renum" + renumbered);
        }
    }

    // org.kde.trans: temporary diagnostic - the real delegate geometry, which is
    // the only trustworthy picture of what the user actually sees.
    function dumpCells(tag) {
        if (!gridView) {
            main.holeDiag("cells|" + tag + " noView");
            return;
        }
        var cw = gridView.cellWidth, ch = gridView.cellHeight;
        var parts = [tag, "c" + gridView.count, "cw" + Math.round(cw),
            "ch" + Math.round(ch), "w" + Math.round(gridView.width)];
        for (var i = 0; i < gridView.count && i < 8; ++i) {
            var it = gridView.itemAtIndex(i);
            var mi = (it && it.modelIndex !== undefined) ? String(it.modelIndex.row) : "-";
            var bl = (it && it.blank === true) ? "B" : "-";
            parts.push(i + ":" + (it ? Math.round(it.x) + "," + Math.round(it.y)
                + "c" + Math.round(it.x / (cw > 0 ? cw : 1)) + bl + "m" + mi : "null"));
        }
        main.holeDiag("cells|" + parts.join(" "));
    }

    // org.kde.trans: true when a cell inside an occupied row holds no icon. The
    // delegates report view coordinates, so a cell is (round(x / cellWidth),
    // floor(y / cellHeight)). A delete leaves the survivors on their old absolute
    // slots, which makes the GridView dense in VIEW indices while the grid itself
    // still has an empty cell - firstHole() cannot see that, this can.
    function hasVisualGap() {
        if (!gridView || gridView.count < 2) {
            return false;
        }
        var cw = gridView.cellWidth, ch = gridView.cellHeight;
        if (!(cw > 0) || !(ch > 0) || !(gridView.width > 0)) {
            return false;
        }
        var cols = Math.max(1, Math.floor(gridView.width / cw));
        var rows = {};
        for (var i = 0; i < gridView.count; ++i) {
            var it = gridView.itemAtIndex(i);
            if (!it) {
                continue;
            }
            // A delegate with `blank === true` is a real, visible cell holding no
            // icon - that is exactly what a delete leaves behind. Counting only the
            // delegates with URLs hid the vacated cell and made the grid look dense.
            var col = Math.round(it.x / cw);
            var row = Math.floor(it.y / ch);
            if (col < 0 || col >= cols || row < 0) {
                continue;
            }
            if (!rows[row]) {
                rows[row] = {};
            }
            rows[row][col] = (it.blank === true) ? "blank" : "icon";
        }
        var rowKeys = Object.keys(rows).map(function (r) { return parseInt(r, 10); });
        rowKeys.sort(function (a, b) { return a - b; });
        if (rowKeys.length === 0) {
            return false;
        }
        var lastRow = rowKeys[rowKeys.length - 1];
        for (var k = 0; k < rowKeys.length; ++k) {
            var r = rowKeys[k];
            var occ = [];
            for (var c2 = 0; c2 < cols; ++c2) {
                if (rows[r][c2] === "icon") {
                    occ.push(c2);
                }
            }
            if (!occ.length) {
                // A whole row of blanks above the last one is a gap.
                if (r !== lastRow) {
                    main.holeDiag("vg|gap emptyrow" + r);
                    return true;
                }
                continue;
            }
            var left = occ[0], right = occ[occ.length - 1];
            for (var c = 0; c < left; ++c) {
                if (rows[r][c] === "blank") {
                    main.holeDiag("vg|gap left " + r + "," + c);
                    return true;
                }
            }
            for (var c3 = left + 1; c3 <= right; ++c3) {
                if (!rows[r][c3] || rows[r][c3] === "blank") {
                    main.holeDiag("vg|gap " + r + "," + c3);
                    return true;
                }
            }
            // The final row may be partial - that is where new icons land, so only
            // a blank to the LEFT of its icons counts.
            if (r === lastRow) {
                for (var c4 = 0; c4 < left; ++c4) {
                    if (rows[r][c4] === "blank") {
                        main.holeDiag("vg|gap tail " + r + "," + c4);
                        return true;
                    }
                }
            }
        }
        return false;
    }

    // org.kde.trans: a delete, or a drag-out to another fence or to Dolphin, is a
    // model row removal - not a new listing - so onListingCompleted never fires and
    // nothing re-densified the grid: the vacated cell stayed reserved forever and
    // every later drag mapped onto indices that still contained the hole. The rows
    // arrive one at a time and the view needs a moment, so react once, after a
    // quiet period, and only when the listing is provably complete.
    Timer {
        id: removalTimer
        // The view needs a moment after a row disappears, but it rarely needs half a
        // second: the pass is safe to run early because Positioner::move() defers the
        // batch while FolderModel is still listing and replays it by itself. The retry
        // budget below is what actually waits the model out.
        interval: 200
        onTriggered: {
            var urls = collectUrls();
            main.holeDiag("tick|n" + urls.length + "|st" + dir.status
                + "|sm" + main.sortMode + "|pos" + positioner.enabled
                + "|ready" + (iconState ? iconState.ready : "null")
                + "|tries" + main.removalTries + "/" + main.holeTries);
            main.dumpModel("tick");
            // org.kde.trans: two failed gates, one fix. listingIsComplete() routes
            // through viewIsSettled(), which wants a delegate for every slot -
            // impossible while the blank cell a delete leaves still exists. Gating on
            // dir.status === Ready instead was worse: after an external delete the
            // FolderModel sits in Listing (status 1) for as long as the gap is
            // visible, so the pass retried 12 times and never moved anything.
            // The gate is simply dropped. Positioner::move() (pos-master.cpp:412)
            // returns -1 and appends the move to m_deferMovePositions while the model
            // is Listing, and sourceStatusChanged() (pos-master.cpp:579) replays it
            // through move() the moment the listing finishes - so asking for the move
            // now is safe and self-applying.
            if (urls.length < 1) {
                main.holeDiag("tick|notReady st" + dir.status + "|n" + urls.length);
                if (main.removalTries < 12) {
                    ++main.removalTries;
                    removalTimer.restart();
                }
                return;
            }
            main.removalTries = 0;
            if (!iconState || !iconState.ready) {
                main.holeDiag("tick|notReady iconState");
                return;
            }
            // Drop the vanished URLs from the in-memory order and counters first:
            // applyOrder() compares sequences of real icons, so an entry for a file
            // that is gone would otherwise keep the order one long forever.
            iconState.forget(urls, listingIsComplete(urls));
            // Deliberately no applyOrder(manualOrder) here. applyOrder() only ever
            // compares real icons (collectSlots() skips blanks), so with the vanished
            // entry pruned the target sequence already equals the view: it would be a
            // no-op move pass, and calling it outside applyPolicy() would select the
            // rows without arming the selection-clearing window that applyPolicy()
            // owns. The real compaction is closeOneHole() below; the ordinary policy
            // pass re-applies the pruned order by itself.
            if (positioner.applet && positioner.applet.configuration) {
                iconState.save(positioner.applet.configuration, urls,
                    listingIsComplete(urls));
            }
            // reflowAfterRemoval() batches every left-shift the current layout asks
            // for, then reports whether a delegate cell is still empty. A blank only
            // becomes visible after the view re-lays out, so the re-arm below catches
            // what the first pass could not see; holeTries bounds it.
            var moreToDo = reflowAfterRemoval();
            main.holeDiag("tick|more=" + moreToDo + " tries" + main.holeTries);
            if (moreToDo) {
                if (main.holeTries < 25) {
                    ++main.holeTries;
                    removalTimer.restart();
                }
            } else {
                main.holeTries = 0;
            }
        }
    }

    // The icon of the last manual reorder, and how often its selection has been
    // re-asserted since then.
    property string lastMovedUrl: ""
    property int normTries: 0

    // org.kde.trans: true while the bounded window below should leave *nothing*
    // selected (a ranking reshuffle) instead of re-asserting the dragged icon.
    property bool clearingSelection: false

    // How many times the window below has dropped a selection. The two variants need
    // different lengths, so they get their own counters: re-asserting *one* row after a
    // manual drop wins after a few hundred ms, while dropping a *whole* selection has to
    // outlast every pass of a ranking reshuffle.
    property int clearTries: 0

    // Consecutive clearing ticks that found the fence already clean. Two of them is the
    // signal that the last move() has had its say and the window has nothing left to do.
    property int clearQuiet: 0

    // The native drop handler selects every row it touched, and it runs after our own
    // cleanup: the journal showed the two swapped icons being re-selected roughly
    // 400 ms after the drop had left exactly one icon selected. Clearing the stale
    // rows once therefore loses to C++, so the single selection is re-asserted for a
    // short bounded window - long enough for the last word to be ours, short enough
    // not to fight a click the user makes right after the drop.
    Timer {
        id: normTimer
        interval: 150
        repeat: true
        onTriggered: {
            ++main.normTries;
            // An empty url makes normalizeSelection() clear the model selection and
            // put no row back - the "nothing selected" variant of the same window.
            if (main.clearingSelection) {
                ++main.clearTries;
                var st = main.selectionState();

                // The user has selected something we did not move - a click or a rubber
                // band. The fence is theirs again; drop the window at once rather than
                // blinking their selection away for the rest of a fixed timer.
                if (st.foreign) {
                    main.holeDiag("cw|user " + st.n);
                    main.clearingSelection = false;
                    normTimer.stop();
                    return;
                }

                // Positioner::move() ends with m_folderModel->updateSelection(sourceRows,
                // true), so the rows it moved come back selected and have to be dropped.
                // What used to hold this window open for seconds was a fixed try count:
                // it cleared an already empty selection over and over, which is what made
                // icons impossible to select right after a move. Clear only when there is
                // something to clear, and close once the view has stayed clean long enough
                // for the last move() to have landed.
                if (st.n === 0 && gridView.currentIndex === -1) {
                    ++main.clearQuiet;
                    if (!policyTimer.running && main.clearQuiet >= 2) {
                        main.holeDiag("cw|quiet " + main.clearTries);
                        main.clearingSelection = false;
                        normTimer.stop();
                        return;
                    }
                } else {
                    main.clearQuiet = 0;
                    main.clearSelectionEntirely();
                }

                // Safety net: a re-rank that keeps re-selecting must not hold the fence
                // hostage forever. ~6 s at this interval, normally never reached.
                if (main.clearTries >= 40) {
                    main.holeDiag("cw|cap");
                    main.clearingSelection = false;
                    normTimer.stop();
                }
            } else {
                normalizeSelection(main.lastMovedUrl);
            }

            if (main.normTries >= 5 && !main.clearingSelection) {
                normTimer.stop();
            }
        }
    }

    Timer {
        id: policyTimer
        // Each pass now performs a whole batch of disjoint swaps, so the passes only
        // need to be spaced far enough apart for the delegates to re-lay out.
        interval: 30
        onTriggered: {
            if (viewIsSettled()) {
                applyPolicy();
                return;
            }
            if (main.policyTries < 25) {
                ++main.policyTries;
                policyTimer.restart();
            }
            // Reaching the retry limit means the view never realised every delegate.
            // Applying the policy to a partial listing is what corrupts the order and
            // the saved state, so give up instead - the C++ positioner already loaded
            // the stored grid on its own.
        }
    }

    function applyPolicy() {
        var changed = false;

        if (!iconState || !iconState.ready || !positioner.enabled) {
            return;
        }
        // Every delegate must exist: a partial list would be taken for the whole
        // folder and reorder - and re-save - everything from it.
        if (!viewIsSettled()) {
            return;
        }
        var urls = collectUrls();
        if (urls.length < 2) {
            return;
        }

        if (iconState.sortMostUsed) {
            // Nothing has been opened in this session yet: there is no ranking to
            // apply, and handing the list to an ordering pass is what made the icons
            // shuffle for no reason.
            var anyUse = false;
            for (var ui = 0; ui < urls.length; ++ui) {
                if (iconState.useCount(urls[ui]) > 0) {
                    anyUse = true;
                    break;
                }
            }
            if (!anyUse) {
                return;
            }
            // QJSEngine's Array.prototype.sort is not stable, so a comparator that
            // returns 0 on equal counts could hand back the exact reverse of the list.
            // The target then differed from the view on every pass, each pass swapped
            // once and the next pass swapped it back: r2.md and Baldur's Gate 3 traded
            // places forever. The original position breaks every tie.
            var pos = {};
            for (var pi = 0; pi < urls.length; ++pi) {
                pos[urls[pi]] = pi;
            }
            var ranked = urls.slice();
            ranked.sort(function (a, b) {
                var ca = iconState.useCount(a);
                var cb = iconState.useCount(b);
                if (ca !== cb) {
                    return cb - ca;
                }
                return pos[a] - pos[b];
            });
            changed = applyOrder(ranked);
        } else {
            iconState.syncOrder(urls);
            changed = applyOrder(iconState.manualOrder);
        }

        // A policy shuffle selects the rows it moved (see clearSelectionEntirely());
        // drop them as soon as the pass has been applied, and keep dropping them for
        // a short window because the C++ side gets the last word on the model
        // selection - exactly the race the normTimer window was built for after a
        // manual drop.
        if (changed) {
            main.clearingSelection = true;
            main.clearQuiet = 0;
            // Deliberately NOT resetting normTries/clearTries here: a reshuffle is a
            // chain of these passes, and restarting the counter on every pass is what
            // kept the window permanently open - it then cleared the selection of any
            // manual drop that happened to land in the middle of it.
            main.clearSelectionEntirely();
            normTimer.restart();
        }

        // One pass now realises the whole permutation, so this re-arm is only a settle
        // check: the next pass finds the order already right and stops by itself.
        // Deep permutations used to need one pass per swap here, which is what made a
        // long fence shuffle for tens of seconds.
        if (changed) {
            if (main.policySwaps < 200) {
                ++main.policySwaps;
                policyTimer.restart();
            }
        } else {
            main.policySwaps = 0;
            // The permutation is in place; let the clearing window run its remaining
            // tries so the selection made by the last move() is dropped as well.
        }
    }

    // org.kde.trans: remembers that an icon was opened, for the "Most used" mode.
    function noteUseViewIndex(viewIndex) {
        if (!iconState || !iconState.ready) {
            return;
        }
        var u = delegateUrl(viewIndex);
        if (u.length > 0) {
            iconState.noteUse(u);
        }
        if (iconState.sortMostUsed) {
            rankTimer.restart();
        }
    }

    function noteUseCurrentViewIndex() {
        if (gridView.currentIndex !== -1) {
            noteUseViewIndex(gridView.currentIndex);
        }
    }

    function positionViewAtBeginning() {
        gridView.positionViewAtBeginning();
    }

    function rename() {
        if (gridView.currentIndex !== -1) {
            var renameAction = folderView.model.action("rename");
            if (renameAction && !renameAction.enabled) {
                return;
            }

            if (!editor) {
                editor = editorComponent.createObject(listener);
            }

            editor.targetItem = gridView.currentItem;
        }
    }

    function cancelRename() {
        if (editor) {
            editor.targetItem = null;
        }
    }

    function linkHere(sourceUrl) {
        dir.linkHere(sourceUrl);
    }

    function handleDragMove(x, y) {
        var child = childAt(x, y);

        if (child !== null && child === backButton) {
            hoveredItem = null;
            backButton.handleDragMove();
        } else {
            if (backButton && backButton.containsDrag) {
                backButton.endDragMove();
            }

            var pos = mapToItem(gridView.contentItem, x, y);
            var item = gridView.itemAt(pos.x, pos.y);

            if (item && item.isDir) {
                hoveredItem = item;
            } else {
                hoveredItem = null;
            }
        }
    }

    function endDragMove() {
        if (backButton && backButton.active) {
            backButton.endDragMove();
        } else if (hoveredItem && !hoveredItem.popupDialog) {
            hoveredItem = null;
        }
    }

    function dropItemAt(pos) {
        var item = gridView.itemAt(pos.x, pos.y);

        if (item) {
            if (item.blank) {
                return -1;
            }

            var hOffset = Math.abs(Math.min(gridView.contentX, gridView.originX));
            var hPos = mapToItem(item.hoverArea, pos.x + hOffset, pos.y);

            if ((hPos.x < 0 || hPos.y < 0 || hPos.x > item.hoverArea.width || hPos.y > item.hoverArea.height)) {
                return -1;
            } else {
                return positioner.map(item.index);
            }
        }

        return -1;
    }

    function drop(target, event, pos) {
        var dropPos = mapToItem(gridView.contentItem, pos.x, pos.y);
        var dropIndex = gridView.indexAt(dropPos.x, dropPos.y);
        var dragPos = mapToItem(gridView.contentItem, listener.dragX, listener.dragY);
        var dragIndex = gridView.indexAt(dragPos.x, dragPos.y);

        if (listener.dragX === -1 || dragIndex !== dropIndex) {
            dir.drop(target, event, dropItemAt(dropPos), root.isContainment && !Plasmoid.immutable);
        }
    }

    Connections {
        target: dir
        function onPopupMenuAboutToShow(dropJob, mimeData, x, y) {
            if (root.isContainment && !Plasmoid.immutable) {
                root.processMimeData(mimeData, x, y, dropJob);
            }
        }
    }

    Connections {
        target: root
        function onExpandedChanged() {
            if (root.expanded && dir.status === Folder.FolderModel.Ready && !gridView.model) {
                gridView.model = positioner;
            }
        }
    }

    Binding {
        target: Plasmoid
        property: "busy"
        value: !gridView.model && dir.status === Folder.FolderModel.Listing
        restoreMode: Binding.RestoreBinding
    }

    function makeBackButton() {
        return Qt.createQmlObject("BackButtonItem {}", main);
    }

    function doCd(row) {
        history.push({ url: url, index: gridView.currentIndex, yPosition: gridView.visibleArea.yPosition});
        updateHistory();
        dir.cd(row);
        gridView.currentIndex = -1;
    }

    function doBack() {
        goingBack = true;
        gridView.currentIndex = -1;
        lastPosition = history.pop();
        url = lastPosition.url;
        updateHistory();
    }

    // QML doesn't detect change in the array(history) property, so update it explicitly.
    function updateHistory() {
        history = history;
    }

    Connections {
        target: root

        function onIsPopupChanged() {
            if (backButton === null && root.useListViewMode) {
                backButton = makeBackButton();
            } else if (backButton !== null) {
                backButton.destroy();
            }
        }
    }

    Folder.EventGenerator {
        id: eventGenerator
    }

    MouseEventListener {
        id: listener

        anchors {
            topMargin: backButton !== null ? backButton.height : undefined
            fill: parent
        }

        property alias hoveredItem: gridView.hoveredItem

        property Item pressedItem: null
        property int pressX: -1
        property int pressY: -1
        property int dragX: -1
        property int dragY: -1
        property var cPress: null
        property bool doubleClickInProgress: false
        /*NEW*/property bool doubleOnNothing: false

        acceptedButtons: {
            if (hoveredItem === null && main.isRootView) {
                return root.isPopup ? (Qt.LeftButton | Qt.MiddleButton | Qt.BackButton) : Qt.LeftButton;
            }

            return root.isPopup ? (Qt.LeftButton | Qt.MiddleButton | Qt.RightButton | Qt.BackButton)
                : (Qt.LeftButton | Qt.RightButton);
        }

        hoverEnabled: true

        onPressXChanged: {
            cPress = mapToItem(gridView.contentItem, pressX, pressY);
        }

        onPressYChanged: {
            cPress = mapToItem(gridView.contentItem, pressX, pressY);
        }

        onPressed: mouse => {
            // Ignore press events outside the viewport (i.e. on scrollbars).
            if (!scrollArea.viewport.contains(Qt.point(mouse.x, mouse.y))) {
                return;
            }

            scrollArea.focus = true;

            if (mouse.buttons & Qt.BackButton) {
                if (root.isPopup && dir.resolvedUrl !== dir.resolve(Plasmoid.configuration.url)) {
                    doBack();
                    mouse.accepted = true;
                }

                return;
            }

            if (editor && childAt(mouse.x, mouse.y) !== editor) {
                editor.commit();
            }

            if (mouse.source === Qt.MouseEventSynthesizedByQt) {
                var index = gridView.indexAt(mouse.x, mouse.y);
                var indexItem = gridView.itemAtIndex(index);
                if (indexItem && indexItem.iconArea) {
                    gridView.currentIndex = index;
                    hoveredItem = indexItem;
                } else {
                    hoveredItem = null;
                }
                if (gridView.hoveredItem && gridView.hoveredItem.toolTip.active) {
                    gridView.hoveredItem.toolTip.hideToolTip();
                }
            }

            pressX = mouse.x;
            pressY = mouse.y;

            if (!hoveredItem || hoveredItem.blank) {
                if (!gridView.ctrlPressed) {
                    gridView.currentIndex = -1;
                    previouslySelectedItemIndex = -1;
                    dir.clearSelection();
                }

                if (mouse.buttons & Qt.RightButton) {
                    clearPressState();
                    dir.openContextMenu(main, mouse.modifiers);
                    mouse.accepted = true;
                }
            } else {
                pressedItem = hoveredItem;

                var pos = mapToItem(hoveredItem.actionsOverlay, mouse.x, mouse.y);

                if (!(pos.x <= hoveredItem.actionsOverlay.width && pos.y <= hoveredItem.actionsOverlay.height)) {
                    if (gridView.shiftPressed && gridView.currentIndex !== -1) {
                        positioner.setRangeSelected(gridView.anchorIndex, hoveredItem.index);
                    } else {
                        // Deselecting everything else when one item is clicked is handled in onReleased in order to distinguish between drag and click
                        if (!gridView.ctrlPressed && !dir.isSelected(positioner.map(hoveredItem.index))) {
                            previouslySelectedItemIndex = -1;
                            dir.clearSelection();
                        }

                        if (gridView.ctrlPressed) {
                            dir.toggleSelected(positioner.map(hoveredItem.index));
                        } else {
                            dir.setSelected(positioner.map(hoveredItem.index));
                        }
                    }

                    gridView.currentIndex = hoveredItem.index;

                    if (mouse.buttons & Qt.RightButton) {
                        if (pressedItem.toolTip && pressedItem.toolTip.active) {
                            pressedItem.toolTip.hideToolTip();
                        }

                        clearPressState();

                        dir.openContextMenu(hoveredItem, mouse.modifiers);
                        mouse.accepted = true;
                    }
                }
            }

            main.pressed();
        }

        onCanceled: pressCanceled()

        onReleased: mouse => {
            if (hoveredItem && !hoveredItem.blank && mouse.button !== Qt.RightButton) {
                var pos = mapToItem(hoveredItem.actionsOverlay, mouse.x, mouse.y);
                if (!(pos.x <= hoveredItem.actionsOverlay.width && pos.y <= hoveredItem.actionsOverlay.height)
                    && (!(gridView.shiftPressed && gridView.currentIndex !== -1) && !gridView.ctrlPressed)) {
                        dir.clearSelection();
                        dir.setSelected(positioner.map(hoveredItem.index));
                }
            }
            pressCanceled();
        }

        onPressAndHold: mouse => {
            if (mouse.source === Qt.MouseEventSynthesizedByQt) {
                if (pressedItem) {
                    if (pressedItem.toolTip && pressedItem.toolTip.active) {
                        pressedItem.toolTip.hideToolTip();
                    }
                }
                // clearPressState();
                if (hoveredItem) {
                    dir.openContextMenu(hoveredItem, mouse.modifiers);
                }
            }clearPressState();
        }

        onClicked: mouse => {
            clearPressState();
            
/*NEW...*/            
            if(hoveredItem == null){
                if(doubleOnNothing){
                    doubleOnNothing=false
                    if(plasmoid.configuration.doubleclickhide && !isPopup){
                        iconos = !iconos
                    }
                }else{
                    doubleOnNothing=true
                    doubleOnNothingTimer.interval = Qt.styleHints.mouseDoubleClickInterval;
                    doubleOnNothingTimer.start();
                }
                
            }
/*...NEW*/

            if (mouse.button === Qt.RightButton ||
                (editor && childAt(mouse.x, mouse.y) === editor)) {
                return;
            }

            if (!hoveredItem || hoveredItem.blank || gridView.currentIndex === -1 || gridView.ctrlPressed || gridView.shiftPressed) {
                // Bug 357367: Replay mouse event, so containment actions assigned to left mouse button work.
                eventGenerator.sendMouseEvent(root, Folder.EventGenerator.MouseButtonPress, mouse.x, mouse.y, mouse.button, mouse.buttons, mouse.modifiers);
                return;
            }

            var pos = mapToItem(hoveredItem, mouse.x, mouse.y);

            // Moving from an item to its preview popup dialog doesn't unset hoveredItem
            // even though the cursor has left it, so we need to check whether the click
            // actually occurred inside the item we expect it in before going ahead. If it
            // didn't, clean up (e.g. dismissing the dialog as a side-effect of unsetting
            // hoveredItem) and abort.
            if (pos.x < 0 || pos.x > hoveredItem.width || pos.y < 0 || pos.y > hoveredItem.height) {
                hoveredItem = null;
                previouslySelectedItemIndex = -1;
                dir.clearSelection();

                return;
            // If the hoveredItem is clicked while having a preview popup dialog open,
            // only dismiss the dialog and abort.
            } else if (hoveredItem.popupDialog) {
                hoveredItem.closePopup();

                return;
            }

            pos = mapToItem(hoveredItem.actionsOverlay, mouse.x, mouse.y);

            if (!(pos.x <= hoveredItem.actionsOverlay.width && pos.y <= hoveredItem.actionsOverlay.height)) {

                // Clicked on the label of an already-selected item: rename it
                if (pos.x > hoveredItem.labelArea.x
                    && pos.x <= hoveredItem.labelArea.x + hoveredItem.labelArea.width
                    && pos.y > hoveredItem.labelArea.y
                    && pos.y <= hoveredItem.labelArea.y + hoveredItem.labelArea.height
                    && previouslySelectedItemIndex === gridView.currentIndex
                    && gridView.currentIndex !== -1
                    && !Qt.styleHints.singleClickActivation
                    && Plasmoid.configuration.renameInline
                    && !doubleClickInProgress
                ) {
                    rename();
                    return;
                }

                // Single-click mode or list view and single-clicked on the item or
                // double-click mode and double-clicked on the item: open it
                if (Qt.styleHints.singleClickActivation || root.useListViewMode || doubleClickInProgress || mouse.source === Qt.MouseEventSynthesizedByQt) {
                    noteUseCurrentViewIndex();
                    var func = root.useListViewMode && mouse.button === Qt.LeftButton && hoveredItem.isDir ? doCd : dir.run;
                    func(positioner.map(gridView.currentIndex));
                    previouslySelectedItemIndex = gridView.currentIndex;
                    hoveredItem = null;
                } else {
                    // None of the above: select it
                    doubleClickInProgress = true;
                    doubleClickTimer.interval = Qt.styleHints.mouseDoubleClickInterval;
                    doubleClickTimer.start();
                    previouslySelectedItemIndex = gridView.currentIndex;
                }
            }
        }

        onPositionChanged: mouse => {
            gridView.ctrlPressed = (mouse.modifiers & Qt.ControlModifier);
            gridView.shiftPressed = (mouse.modifiers & Qt.ShiftModifier);

            var cPos = mapToItem(gridView.contentItem, mouse.x, mouse.y);
            var item = gridView.itemAt(cPos.x, cPos.y);
            var leftEdge = Math.min(gridView.contentX, gridView.originX);

            if (!item || item.blank) {
                if (gridView.hoveredItem && !root.containsDrag && (!dialog || !dialog.containsDrag) && !gridView.hoveredItem.popupDialog) {
                    gridView.hoveredItem = null;
                }
            } else {
                var fPos = mapToItem(item.frame, mouse.x, mouse.y);

                if (fPos.x < 0 || fPos.y < 0 || fPos.x > item.frame.width || fPos.y > item.frame.height) {
                    gridView.hoveredItem = null;
                }
            }

            // Trigger autoscroll.
            if (pressX !== -1) {
                gridView.scrollLeft = (mouse.x <= 0 && gridView.contentX > leftEdge);
                gridView.scrollRight = (mouse.x >= gridView.width
                    && gridView.contentX < gridView.contentItem.width - gridView.width);
                gridView.scrollUp = (mouse.y <= 0 && gridView.contentY > 0);
                gridView.scrollDown = (mouse.y >= gridView.height
                    && gridView.contentY < gridView.contentItem.height - gridView.height);
            }

            // Update rubberband geometry.
            if (main.rubberBand) {
                var rB = main.rubberBand;

                if (cPos.x < cPress.x) {
                    rB.x = Math.max(leftEdge, cPos.x);
                    rB.width = Math.abs(rB.x - cPress.x);
                } else {
                    rB.x = cPress.x;
                    var ceil = Math.max(gridView.width, gridView.contentItem.width) + leftEdge;
                    rB.width = Math.min(ceil - rB.x, Math.abs(rB.x - cPos.x));
                }

                if (cPos.y < cPress.y) {
                    rB.y = Math.max(0, cPos.y);
                    rB.height = Math.abs(rB.y - cPress.y);
                } else {
                    rB.y = cPress.y;
                    var ceil = Math.max(gridView.height, gridView.contentItem.height);
                    rB.height = Math.min(ceil - rB.y, Math.abs(rB.y - cPos.y));
                }

                // Ensure rubberband is at least 1px in size or else it will become
                // invisible and not match any items.
                rB.width = Math.max(1, rB.width);
                rB.height = Math.max(1, rB.height);

                gridView.rectangleSelect(rB.x, rB.y, rB.width, rB.height);

                return;
            }

            // Drag initiation.
            if (pressX !== -1 && root.isDrag(pressX, pressY, mouse.x, mouse.y)) {
                if (pressedItem !== null && dir.isSelected(positioner.map(pressedItem.index))) {
                    pressedItem.toolTip.hideToolTip();
                    dragX = mouse.x;
                    dragY = mouse.y;
                    gridView.verticalDropHitscanOffset = pressedItem.iconArea.y + (pressedItem.iconArea.height / 2);
                    dir.dragSelected(mouse.x, mouse.y);
                    dragX = -1;
                    dragY = -1;
                    clearPressState();
                } else {
                    // Disable rubberband in popup list view mode or while renaming
                    if (root.useListViewMode || (editor && editor.targetItem)) {
                        return;
                    }

                    dir.pinSelection();
                    main.rubberBand = rubberBandObject.createObject(gridView.contentItem, {x: cPress.x, y: cPress.y});
                    gridView.interactive = false;
                }
            }
        }

        Component {
            id: rubberBandObject

            // Folder.RubberBand {
            // Stock Plasma 6 desktopcontainment styling restored: the fork dropped
            // these properties, which left a default white sharp-cornered Rectangle.
            Rectangle {
                id: rubberBand

                width: 0
                height: 0
                z: 99999

                SystemPalette {
                    id: sysPalette
                    colorGroup: SystemPalette.Active
                }

                radius: Kirigami.Units.cornerRadius
                border.color: sysPalette.highlight
                color: Qt.alpha(border.color, 0.3)

                function intersects(rect) {
                    return x + width >= rect.x && y + height >= rect.y && rect.x + rect.width >= x && rect.y + rect.height >= y;
                }

                function close() {
                    opacityAnimation.restart();
                }

                OpacityAnimator {
                    id: opacityAnimation
                    target: rubberBand
                    to: 0
                    from: 1
                    duration: Kirigami.Units.shortDuration

                    // This easing curve has an elognated start, which works
                    // better than a standard easing curve for the rubberband
                    // animation, which fades out fast and is generally of a
                    // small area.
                    easing {
                        bezierCurve: [0.4, 0.0, 1, 1]
                        type: Easing.Bezier
                    }

                    onFinished: {
                        rubberBand.visible = false;
                        rubberBand.enabled = false;
                        rubberBand.destroy();
                    }
                }
            }
        }

        onContainsMouseChanged: {
            if (!containsMouse && !main.rubberBand) {
                clearPressState();

                if (gridView.hoveredItem && !gridView.hoveredItem.popupDialog) {
                    gridView.hoveredItem = null;
                }
            }
        }

        onHoveredItemChanged: {
            doubleClickInProgress = false;

            if (!hoveredItem) {
                hoverActivateTimer.stop();
            }
        }

        function pressCanceled() {
            if (main.rubberBand) {
                main.rubberBand.close();
                main.rubberBand = null;

                gridView.interactive = true;
                gridView.cachedRectangleSelection = null;
                dir.unpinSelection();
            }

            clearPressState();
            gridView.cancelAutoscroll();
        }

        function clearPressState() {
            pressedItem = null;
            pressX = -1;
            pressY = -1;
        }

        Timer {
            id: doubleClickTimer

            onTriggered: {
                listener.doubleClickInProgress = false;
            }
        }
        
        /*NEW...*/
        
        Timer {
            id: doubleOnNothingTimer

            onTriggered: {
                 listener.doubleOnNothing= false
//                 iconos= iconos?false:true
            }
        }
        /*...NEW*/

        Timer {
            id: hoverActivateTimer

            interval: root.hoverActivateDelay

            onTriggered: {
                if (!hoveredItem) {
                    return;
                }

                if (root.useListViewMode) {
                    doCd(index);
                } else if (Plasmoid.configuration.popups) {
                    hoveredItem.openPopup();
                }
            }
        }

        FocusScope {
            id: scrollArea

            anchors.fill: parent

            focus: true

            property bool ready: false
            readonly property int viewportWidth: scrollArea.ready && viewport ? Math.ceil(viewport.width) : 0
            readonly property int viewportHeight: scrollArea.ready && viewport ? Math.ceil(viewport.height) : 0
            readonly property Flickable viewport: gridView

            Component.onCompleted: {
                scrollArea.ready = true;
            }

            GridView {
                id: gridView
                clip: true
                anchors.fill: parent

                property bool isRootView: false

                property int iconSize: makeIconSize()
                property int verticalDropHitscanOffset: 0

                property Item hoveredItem: null

                property int anchorIndex: 0
                property bool ctrlPressed: false
                property bool shiftPressed: false

                property bool overflowing: {
                    // widthRatio or heightRatio may be 0 when it's not actually
                    // overflowing, so account for that.
                    let widthOverflow =  visibleArea.widthRatio > 0.0 && visibleArea.widthRatio < 1.0
                    let heightOverflow = visibleArea.heightRatio > 0.0 && visibleArea.heightRatio < 1.0
                    return widthOverflow || heightOverflow
                }

                property bool scrollLeft: false
                property bool scrollRight: false
                property bool scrollUp: false
                property bool scrollDown: false

                property var cachedRectangleSelection: null

                currentIndex: -1

                keyNavigationWraps: false
                boundsBehavior: Flickable.StopAtBounds

                // org.kde.trans: manual ordering needs the URL of *every* row, and a
                // GridView only realises delegates inside the viewport plus this buffer.
                // Desktop fences are small; without a buffer the order (and the saved
                // manualOrder) was computed from the two or three realised delegates.
                cacheBuffer: 8000
                focus: true

                PlasmaComponents.ScrollBar.vertical: PlasmaComponents.ScrollBar {
                    id: verticalScrollBar
                }
                PlasmaComponents.ScrollBar.horizontal: PlasmaComponents.ScrollBar {}

                function calcExtraSpacing(cellSize, containerSize) {
                    var availableColumns = Math.floor(containerSize / cellSize);
                    var extraSpacing = 0;
                    if (availableColumns > 0) {
                        var allColumnSize = availableColumns * cellSize;
                        var extraSpace = Math.max(containerSize - allColumnSize, 0);
                        extraSpacing = extraSpace / availableColumns;
                    }
                    return Math.floor(extraSpacing);
                }

                cellWidth: {
                    if (root.useListViewMode) {
                        return gridView.width - (verticalScrollBar.visible ? verticalScrollBar.width : 0);
                    } else {
                        var iconWidth = iconSize + (2 * Kirigami.Units.gridUnit) + (2 * Kirigami.Units.smallSpacing);
                        if (root.isContainment && isRootView && scrollArea.viewportWidth > 0) {
                            var minIconWidth = Math.max(iconWidth, Kirigami.Units.iconSizes.small * ((Plasmoid.configuration.labelWidth * 2) + 4));
                            var extraWidth = calcExtraSpacing(minIconWidth, scrollArea.viewportWidth);
                            return minIconWidth + extraWidth;
                        } else {
                            return iconWidth;
                        }
                    }
                }

                cellHeight: {
                    if (root.useListViewMode) {
                        return Math.ceil((Math.max(Kirigami.Units.iconSizes.sizeForLabels, iconSize)
                            + Math.max(highlightItemSvg.margins.top + highlightItemSvg.margins.bottom,
                            listItemSvg.margins.top + listItemSvg.margins.bottom)) / 2) * 2;
                    } else {
                        // the smallSpacings are for padding
                        var iconHeight = iconSize + (Kirigami.Units.gridUnit * Plasmoid.configuration.textLines) + (Kirigami.Units.smallSpacing * 3);
                        if (root.isContainment && isRootView && scrollArea.viewportHeight > 0) {
                            var extraHeight = calcExtraSpacing(iconHeight, scrollArea.viewportHeight);
                            return iconHeight + extraHeight;
                        } else {
                            return iconHeight;
                        }
                    }
                }

                delegate: FolderItemDelegate {
                    /*NEW...*/
                    id: foldericonos
                    visible: iconos

                    // org.kde.trans: XMLHttpRequest cannot read a desktop:/ url at all, and that
                    // is what the desktop containment hands us. The model knows where desktop:/
                    // lives, so pass the resolved root down to rebuild a readable file:// url.
                    entryRootUrl: dir.resolvedUrl ? dir.resolvedUrl.toString() : ""
                    /*...NEW*/
                    width: gridView.cellWidth
                    height: gridView.cellHeight
                }

                onContentXChanged: {
                    if (hoveredItem) {
                        hoverActivateTimer.stop();
                    }

                    cancelRename();

                    dir.setDragHotSpotScrollOffset(contentX, contentY);

                    if (contentX === 0) {
                        scrollLeft = false;
                    }

                    if (contentX === contentItem.width - width) {
                        scrollRight = false;
                    }

                    // Update rubberband geometry.
                    if (main.rubberBand) {
                        var rB = main.rubberBand;

                        if (scrollLeft) {
                            rB.x = Math.min(gridView.contentX, gridView.originX);
                            rB.width = listener.cPress.x;
                        }

                        if (scrollRight) {
                            var lastCol = gridView.contentX + gridView.width;
                            rB.width = lastCol - rB.x;
                        }

                        gridView.rectangleSelect(rB.x, rB.y, rB.width, rB.height);
                    }
                }

                onContentYChanged: {
                    if (hoveredItem) {
                        hoverActivateTimer.stop();
                    }

                    cancelRename();

                    dir.setDragHotSpotScrollOffset(contentX, contentY);

                    if (contentY === 0) {
                        scrollUp = false;
                    }

                    if (contentY === contentItem.height - height) {
                        scrollDown = false;
                    }

                    // Update rubberband geometry.
                    if (main.rubberBand) {
                        var rB = main.rubberBand;

                        if (scrollUp) {
                            rB.y = 0;
                            rB.height = listener.cPress.y;
                        }

                        if (scrollDown) {
                            var lastRow = gridView.contentY + gridView.height;
                            rB.height = lastRow - rB.y;
                        }

                        gridView.rectangleSelect(rB.x, rB.y, rB.width, rB.height);
                    }
                }

                onScrollLeftChanged: {
                    if (scrollLeft && gridView.visibleArea.widthRatio < 1.0) {
                        smoothX.enabled = true;
                        contentX = (gridView.flow === GridView.FlowLeftToRight) ? gridView.contentX : gridView.originX;
                    } else {
                        contentX = contentX;
                        smoothX.enabled = false;
                    }
                }

                onScrollRightChanged: {
                    if (scrollRight && gridView.visibleArea.widthRatio < 1.0) {
                        smoothX.enabled = true;
                        contentX = ((gridView.flow === GridView.FlowLeftToRight) ? gridView.contentX : gridView.originX)
                            + (contentItem.width - width);
                    } else {
                        contentX = contentX;
                        smoothX.enabled = false;
                    }
                }

                onScrollUpChanged: {
                    if (scrollUp && gridView.visibleArea.heightRatio < 1.0) {
                        smoothY.enabled = true;
                        contentY = 0;
                    } else {
                        contentY = contentY;
                        smoothY.enabled = false;
                    }
                }

                onScrollDownChanged: {
                    if (scrollDown && gridView.visibleArea.heightRatio < 1.0) {
                        smoothY.enabled = true;
                        contentY = contentItem.height - height;
                    } else {
                        contentY = contentY;
                        smoothY.enabled = false;
                    }
                }

                onCurrentIndexChanged: {
                    positionViewAtIndex(currentIndex, GridView.Contain);
                }

                onCachedRectangleSelectionChanged: {
                    if (cachedRectangleSelection === null) {
                        return;
                    }

                    if (cachedRectangleSelection.length) {
                        // Set current index to start of selection.
                        // cachedRectangleSelection is pre-sorted.
                        currentIndex = cachedRectangleSelection[0];
                    }

                    dir.updateSelection(cachedRectangleSelection.map(row => positioner.map(row)),
                        gridView.ctrlPressed);
                }

                function makeIconSize() {
                    if (root.useListViewMode) {
                        return Kirigami.Units.iconSizes.small;
                    }

                    return FolderTools.iconSizeFromTheme(Plasmoid.configuration.iconSize);
                }

                function updateSelection(modifier) {
                    if (modifier & Qt.ShiftModifier) {
                        positioner.setRangeSelected(anchorIndex, currentIndex);
                    } else {
                        dir.clearSelection();
                        dir.setSelected(positioner.map(currentIndex));
                        if (currentIndex === -1) {
                            previouslySelectedItemIndex = -1;
                        }
                        previouslySelectedItemIndex = currentIndex;
                    }
                }

                function cancelAutoscroll() {
                    scrollLeft = false;
                    scrollRight = false;
                    scrollUp = false;
                    scrollDown = false;
                }

                function rectangleSelect(x, y, width, height) {
                    var rows = (gridView.flow === GridView.FlowLeftToRight);
                    var axis = rows ? gridView.width : gridView.height;
                    var step = rows ? cellWidth : cellHeight;
                    var perStripe = Math.floor(axis / step);
                    var stripes = Math.ceil(gridView.count / perStripe);
                    var cWidth = gridView.cellWidth - (2 * Kirigami.Units.smallSpacing);
                    var cHeight = gridView.cellHeight - (2 * Kirigami.Units.smallSpacing);
                    var midWidth = gridView.cellWidth / 2;
                    var midHeight = gridView.cellHeight / 2;
                    var indices = [];

                    for (var s = 0; s < stripes; s++) {
                        for (var i = 0; i < perStripe; i++) {
                            var index = (s * perStripe) + i;

                            if (index >= gridView.count) {
                                break;
                            }

                            if (positioner.isBlank(index)) {
                                continue;
                            }

                            var itemX = ((rows ? i : s) * gridView.cellWidth);
                            var itemY = ((rows ? s : i) * gridView.cellHeight);

                            if (gridView.effectiveLayoutDirection === Qt.RightToLeft) {
                                itemX -= (rows ? gridView.contentX : gridView.originX);
                                itemX += cWidth;
                                itemX = (rows ? gridView.width : gridView.contentItem.width) - itemX;
                            }

                            // Check if the rubberband intersects this cell first to avoid doing more
                            // expensive work.
                            if (main.rubberBand.intersects(Qt.rect(itemX + Kirigami.Units.smallSpacing, itemY + Kirigami.Units.smallSpacing,
                                cWidth, cHeight))) {
                                var item = gridView.contentItem.childAt(itemX + midWidth, itemY + midHeight);

                                // If this is a visible item, check for intersection with the actual
                                // icon or label rects for better feel.
                                if (item && item.iconArea) {
                                    var iconRect = Qt.rect(itemX + item.iconArea.x, itemY + item.iconArea.y,
                                        item.iconArea.width, item.iconArea.height);

                                    if (main.rubberBand.intersects(iconRect)) {
                                        indices.push(index);
                                        continue;
                                    }

                                    var labelRect = Qt.rect(itemX + item.labelArea.x, itemY + item.labelArea.y,
                                        item.labelArea.width, item.labelArea.height);

                                    if (main.rubberBand.intersects(labelRect)) {
                                        indices.push(index);
                                        continue;
                                    }
                                } else {
                                    // Otherwise be content with the cell intersection.
                                    indices.push(index);
                                }
                            }
                        }
                    }

                    gridView.cachedRectangleSelection = indices;
                }

                function runOrCdSelected() {
                    if (currentIndex !== -1 && dir.hasSelection()) {
                        noteUseCurrentViewIndex();
                        if (root.useListViewMode && currentItem.isDir) {
                            doCd(positioner.map(currentIndex));
                        } else {
                            dir.runSelected();
                        }
                    }
                }

                Behavior on contentX { id: smoothX; enabled: false; SmoothedAnimation { velocity: 700 } }
                Behavior on contentY { id: smoothY; enabled: false; SmoothedAnimation { velocity: 700 } }

                Keys.onReturnPressed: event => {
                    if (event.modifiers === Qt.AltModifier) {
                        dir.openPropertiesDialog();
                    } else {
                        runOrCdSelected();
                    }
                }

                Keys.onEnterPressed: event => Keys.returnPressed(event)

                Keys.onMenuPressed: event => {
                    if (currentIndex !== -1 && dir.hasSelection() && currentItem) {
                        dir.setSelected(positioner.map(currentIndex));
                        dir.openContextMenu(currentItem.frame, event.modifiers);
                    } else {
                        // Otherwise let the containment handle it.
                        event.accepted = false;
                    }
                }

                Keys.onEscapePressed: event => {
                    if (!editor || !editor.targetItem) {
                        previouslySelectedItemIndex = -1;
                        dir.clearSelection();
                        event.accepted = false;
                    }
                }

                Folder.ShortCut {
                    Component.onCompleted: {
                        installAsEventFilterFor(gridView);
                    }

                    onDeleteFile: {
                        dir.deleteSelected();
                    }

                    onRenameFile: {
                        rename();
                    }

                    onMoveToTrash: {
                        const action = dir.action("trash");
                        if (action && action.enabled) {
                            action.trigger();
                        }
                    }

                    onCreateFolder: {
                        model.createFolder();
                    }
                }

                Keys.onPressed: event => {
                    event.accepted = true;

                    if (event.key === Qt.Key_Control) {
                        ctrlPressed = true;
                    } else if (event.key === Qt.Key_Shift) {
                        shiftPressed = true;

                        if (currentIndex !== -1) {
                            anchorIndex = currentIndex;
                        }
                    } else if (event.key === Qt.Key_Home) {
                        currentIndex = 0;
                        updateSelection(event.modifiers);
                    } else if (event.key === Qt.Key_End) {
                        currentIndex = count - 1;
                        updateSelection(event.modifiers);
                    } else if (event.matches(StandardKey.Copy)) {
                        dir.copy();
                    } else if (event.matches(StandardKey.Paste)) {
                        dir.paste();
                    } else if (event.matches(StandardKey.Cut)) {
                        dir.cut();
                    } else if (event.matches(StandardKey.Undo)) {
                        dir.undo();
                    } else if (event.matches(StandardKey.Refresh)) {
                        dir.refresh();
                    } else if (event.matches(StandardKey.SelectAll)) {
                        positioner.setRangeSelected(0, count - 1);
                    } else {
                        event.accepted = false;
                    }
                }

                Keys.onReleased: event => {
                    if (event.key === Qt.Key_Control) {
                        ctrlPressed = false;
                    } else if (event.key === Qt.Key_Shift) {
                        shiftPressed = false;
                        anchorIndex = 0;
                    }
                }

                Keys.onLeftPressed: event => {
                    if (root.isPopup && root.useListViewMode) {
                        if (dir.resolvedUrl !== dir.resolve(Plasmoid.configuration.url)) {
                            doBack();
                        }
                    } else if (positioner.enabled) {
                        var newIndex = positioner.nearestItem(currentIndex,
                            FolderTools.effectiveNavDirection(gridView.flow, gridView.effectiveLayoutDirection, Qt.LeftArrow));

                        if (newIndex !== -1) {
                            currentIndex = newIndex;
                            updateSelection(event.modifiers);
                        }
                    } else {
                        var oldIndex = currentIndex;

                        moveCurrentIndexLeft();

                        if (oldIndex === currentIndex) {
                            return;
                        }

                        updateSelection(event.modifiers);
                    }
                }

                Keys.onRightPressed: event => {
                    if (root.isPopup && root.useListViewMode) {
                        if (currentIndex !== -1 && dir.hasSelection() && currentItem.isDir) {
                            doCd(positioner.map(currentIndex));
                        }
                    } else if (positioner.enabled) {
                        var newIndex = positioner.nearestItem(currentIndex,
                            FolderTools.effectiveNavDirection(gridView.flow, gridView.effectiveLayoutDirection, Qt.RightArrow));

                        if (newIndex !== -1) {
                            currentIndex = newIndex;
                            updateSelection(event.modifiers);
                        }
                    } else {
                        var oldIndex = currentIndex;

                        moveCurrentIndexRight();

                        if (oldIndex === currentIndex) {
                            return;
                        }

                        updateSelection(event.modifiers);
                    }
                }

                Keys.onUpPressed: event => {
                    if (positioner.enabled) {
                        var newIndex = positioner.nearestItem(currentIndex,
                            FolderTools.effectiveNavDirection(gridView.flow, gridView.effectiveLayoutDirection, Qt.UpArrow));

                        if (newIndex !== -1) {
                            currentIndex = newIndex;
                            updateSelection(event.modifiers);
                        }
                    } else {
                        var oldIndex = currentIndex;

                        moveCurrentIndexUp();

                        if (oldIndex === currentIndex) {
                            return;
                        }

                        updateSelection(event.modifiers);
                    }
                }

                Keys.onDownPressed: event => {
                    if (positioner.enabled) {
                        var newIndex = positioner.nearestItem(currentIndex,
                            FolderTools.effectiveNavDirection(gridView.flow, gridView.effectiveLayoutDirection, Qt.DownArrow));

                        if (newIndex !== -1) {
                            currentIndex = newIndex;
                            updateSelection(event.modifiers);
                        }
                    } else {
                        var oldIndex = currentIndex;

                        moveCurrentIndexDown();

                        if (oldIndex === currentIndex) {
                            return;
                        }

                        updateSelection(event.modifiers);
                    }
                }

                Keys.onBackPressed: event => {
                    if (root.isPopup && dir.resolvedUrl !== dir.resolve(Plasmoid.configuration.url)) {
                        doBack();
                    }
                }

                Connections {
                    target: Plasmoid.configuration

                    function onIconSizeChanged() {
                        gridView.iconSize = gridView.makeIconSize();
                    }
                    
                    /*NEW...*/
                    onDoubleclickhideChanged:{
                        if(!plasmoid.configuration.doubleclickhide){iconos= true}
                        
                    }
                    /*...NEW*/

                    function onViewModeChanged() {
                        gridView.iconSize = gridView.makeIconSize();
                    }

                    function onUrlChanged() {
                        history = [];
                        updateHistory();
                    }
                }
            }

            Kirigami.InlineMessage {
                width: parent.width / 2.0
                anchors.horizontalCenter: parent.horizontalCenter
                type: Kirigami.MessageType.Warning
                text: i18nc("@info",
                    "There are a lot of files and folders on the desktop. This can cause bugs and performance issues. Please consider moving some of them elsewhere.")
                // Note: the trigger amount is intentionally lower than the screen mapping cap. We want to warn ahead of hitting our caps.
                visible: isRootView && gridView.count > 2048
            }
        }

        Folder.WheelInterceptor {
            anchors.fill: parent

            enabled: root.isContainment && !gridView.overflowing
            destination: root
        }

        Folder.FolderModel {
            id: dir

            usedByContainment: root.isContainment && main.isRootView
            sortDesc: Plasmoid.configuration.sortDesc
            sortDirsFirst: Plasmoid.configuration.sortDirsFirst
            // org.kde.trans: this plasmoid always renders a desktop-style folder view
            // (file:///... rather than desktop:/), so .desktop entries must always be parsed
            // into applications - name, icon and Exec - like on the stock Plasma desktop.
            parseDesktopFiles: true
            previews: Plasmoid.configuration.previews
            previewPlugins: Plasmoid.configuration.previewPlugins
            applet: Plasmoid

            onListingCompleted: {
                if (!gridView.model && root.expanded) {
                    gridView.model = positioner;
                    gridView.currentIndex = isPopup ? 0 : -1;
                } else if (goingBack) {
                    goingBack = false;
                    gridView.currentIndex = Math.min(lastPosition.index, gridView.count - 1);
                    setSelected(positioner.map(gridView.currentIndex));
                    gridView.contentY = lastPosition.yPosition * gridView.contentHeight;
                }

                // org.kde.trans: a fresh listing means new or vanished items. Fold the
                // new ones into the manual order (at the end) and compact the grid, then
                // drop the state of anything that is gone from the disk copy only.
                if (root.expanded && iconState && iconState.ready && positioner.enabled) {
                    settlePolicy();
                    var listed = collectUrls();
                    if (positioner.applet && positioner.applet.configuration) {
                        iconState.save(positioner.applet.configuration, listed,
                            listingIsComplete(listed));
                    }
                    // org.kde.trans: heal a hole that an older build left in the saved
                    // grid - a delete before this hook existed reserved the cell for
                    // good, and nothing else ever closes it again. The stale per-URL
                    // overrides are dropped first, because they are what pins the
                    // surviving icons one cell to the right of their dense model row.
                    repairChangedPositions();
                    if (hasVisualGap()) {
                        main.holeTries = 0;
                        removalTimer.restart();
                    }
                }
            }

            // org.kde.trans: rowsRemoved is the only signal a delete or a drag-out
            // produces (there is no listing completed for it), so this is where the
            // grid has to be compacted again.
            onRowsRemoved: {
                main.holeDiag("rowsRemoved|exp" + root.expanded
                    + "|pos" + positioner.enabled
                    + "|ready" + (iconState ? iconState.ready : "null")
                    + "|sm" + main.sortMode);
                main.dumpModel("rowsRemoved");
                main.dumpCells("atRemove");
                if (root.expanded && positioner.enabled && iconState && iconState.ready) {
                    main.holeTries = 0;
                    removalTimer.restart();
                }
            }

            onMove: (x, y, urls) => {
                // org.kde.trans: manual reordering is only meaningful while the view is
                // unsorted and the positioner is live; in sorted modes the layout is
                // derived from the sort order and must not be overridden. "Most used"
                // now also runs with the positioner enabled (so a delete there reflows),
                // but it stays a ranked view - a drag must not record a manual order.
                if (!positioner.enabled || dir.locked || !iconState || iconState.reordering
                        || main.sortMode !== -1 || iconState.sortMostUsed) {
                    return;
                }

                var rows = (gridView.flow === GridView.FlowLeftToRight);
                var axis = rows ? gridView.width : gridView.height;
                var step = rows ? cellWidth : cellHeight;
                var perStripe = Math.floor(axis / step);
                var dropPos = mapToItem(gridView.contentItem, x, y);

                var n = gridView.count;
                var moved = [];
                var lastUrl = "";

                for (var i = 0; i < urls.length; i++) {
                    var from = positioner.indexForUrl(urls[i]);

                    if (from === -1) {
                        continue;
                    }

                    var offset = dir.dragCursorOffset(positioner.map(from));

                    if (offset.x === -1) {
                        continue;
                    }

                    var itemX = dropPos.x + offset.x + (listener.dragX % cellWidth) + (cellWidth / 2);
                    var itemY = dropPos.y + offset.y + (listener.dragY % cellHeight) + gridView.verticalDropHitscanOffset;

                    if (gridView.effectiveLayoutDirection === Qt.RightToLeft) {
                        itemX -= (rows ? gridView.contentX : gridView.originX);
                        itemX = (rows ? gridView.width : gridView.contentItem.width) - itemX;
                    }

                    // org.kde.trans: aim at the icons themselves instead of at an
                    // imagined grid. The hovered cell is split into thirds along the
                    // flow axis: left/top third inserts before the icon, right/bottom
                    // third after it, the middle third is left to Plasma so that the
                    // file opens with the icon underneath - which is what a drop in the
                    // middle always meant. Only when nothing was hovered does the plain
                    // cell arithmetic pick the slot, clamped to the dense sequence.
                    var hit = slotAtPoint(dropPos.x, dropPos.y);
                    var edge = 1;
                    var to = 0;

                    if (hit !== -1) {
                        edge = thirdForDrop(gridView.itemAtIndex(hit), dropPos.x,
                            dropPos.y, rows);

                        // Dropped on the icon itself: no reorder, Plasma opens the
                        // file with the icon underneath.
                        if (edge === 1) {
                            continue;
                        }
                        to = insertIndexForTarget(from, hit, edge);
                    } else {
                        var col = Math.floor(itemX / gridView.cellWidth);
                        var row = Math.floor(itemY / gridView.cellHeight);
                        to = (row * perStripe) + col;
                    }

                    if (to < 0) {
                        to = 0;
                    }
                    if (to > n - 1) {
                        to = n - 1;
                    }

                    if (from !== to) {
                        // String(): the drop hands over QUrl values. A QUrl object never
                        // equals the URL strings kept in manualOrder, so the bookkeeping
                        // silently appended a copy instead of moving the entry - the drop
                        // then looked like it had no effect at all.
                        moved.push({ url: String(urls[i]), from: from, to: to });
                        lastUrl = String(urls[i]);
                    }
                }

                if (moved.length) {
                    iconState.reordering = true;

                    if (!iconState.sortMostUsed) {
                        for (var m = 0; m < moved.length; ++m) {
                            iconState.moveInOrder(moved[m].url, moved[m].to);
                        }
                    }

                    // "Most used" owns the sequence while it is switched on: the manual
                    // order must not be rebuilt from a drop here, because the ranking pass
                    // immediately wants the ranked sequence back. Rebuilding it in both
                    // places made the two owners fight each other - applyOrder(manualOrder)
                    // swapped two icons back, the next ranked pass swapped them again, and
                    // the pair flickered in place about every 150 ms until "Most used" was
                    // switched off. Both code paths now aim at the same (ranked) target.
                    if (iconState.sortMostUsed) {
                        iconState.reordering = false;
                        settlePolicy();
                    } else if (viewIsSettled()) {
                        // Rebuild the whole sequence from scratch instead of applying the
                        // free-grid moves the positioner would produce - that is what keeps
                        // the layout gapless. Done synchronously: the journal trail showed
                        // the drop arriving in onMove and the deferred pass running with
                        // the view still in its old order, so waiting for policyTimer lost
                        // the drop.
                        applyOrder(iconState.manualOrder);
                        gridView.forceLayout();

                        if (positioner.applet && positioner.applet.configuration) {
                            var dropped = collectUrls();
                            iconState.save(positioner.applet.configuration, dropped,
                                listingIsComplete(dropped));
                        }

                        iconState.reordering = false;

                        // Follow-up pass once the delegates have really re-laid out; it is
                        // a no-op when the sequence written above already matches.
                        settlePolicy();
                    } else {
                        // The drop landed while the view was only partly realised (right
                        // after a listing, or just after a move reset the delegates).
                        // applyPolicy() runs the same bookkeeping once every delegate
                        // exists; ordering from a partial list would shuffle the grid and
                        // persist an order built from a couple of icons.
                        iconState.reordering = false;
                        settlePolicy();
                    }
                }

                // The C++ drop handler runs after this signal and selects the rows it
                // moved, so the cleanup has to wait for it.
                if (moved.length) {
                    main.lastMovedUrl = lastUrl;
                    main.normTries = 0;
                    main.clearTries = 0;
                    main.clearQuiet = 0;
                    // A real drag: the dragged icon must end up selected, so this path
                    // takes over from a clearing window that may still be running.
                    main.clearingSelection = false;
                    Qt.callLater(normalizeSelection, lastUrl);
                    normTimer.restart();
                }

                previouslySelectedItemIndex = -1;
            }
        }

        Folder.Positioner {
            id: positioner

            // org.kde.trans: the positioner also persists icon positions for a plain
            // applet (it writes to the applet's own config group via `applet`), so it is
            // not limited to containments. It has to stay active while "Most used"
            // ranks the view too, otherwise a delete there never reflows.
            enabled: isRootView && (sortMode === -1 || iconState.sortMostUsed)

            folderModel: dir

            perStripe: Math.floor((gridView.flow === GridView.FlowLeftToRight)
                ? (gridView.width / gridView.cellWidth)
                : (gridView.height / gridView.cellHeight))
        }

        Folder.ItemViewAdapter {
            id: viewAdapter

            adapterView: gridView
            adapterModel: positioner
            adapterIconSize: gridView.iconSize * 2
            adapterVisibleArea: Qt.rect(gridView.contentX, gridView.contentY, gridView.contentWidth, gridView.contentHeight)

            Component.onCompleted: {
                gridView.movementStarted.connect(viewAdapter.viewScrolled);
                dir.viewAdapter = viewAdapter;
            }
        }

        Component {
            id: editorComponent

            RenameEditor {
                id: editor

                visible: false

                onCommit: {
                    if (targetItem) {
                        dir.rename(positioner.map(targetItem.index), text);
                        targetItem = null;
                    }
                }

                onVisibleChanged: {
                    if (root.visible) {
                        focus = true;
                    } else {
                        scrollArea.focus = true;
                    }
                }
            }
        }

        Component.onCompleted: {
            dir.requestRename.connect(rename);
        }
    }

    Component.onCompleted: {
        if (backButton === null && root.useListViewMode) {
            backButton = makeBackButton();
        }
        // org.kde.trans: from here on an IconState change is a real user action.
        folderViewCompleted = true;
        if (!main.probed) {
            main.probed = true;
            main.probeModelApi();
        }
    }
}
