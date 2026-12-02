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

        // Positioner::move() (positioner.cpp:404) treats its list as pairs of
        // (from, to) proxy *slots*. A pair swaps cleanly only when both of its slots
        // also appear among the "from"s of the same call: the shove branch
        // `if (!fromIndices.contains(to) && !isBlank(to))` is what turns a one-sided
        // move into an icon that disappears, and KDE's own autotests show move({1,2,2,1})
        // as an exact swap while move({0,10}) leaves a blank behind. updateMaps() is a
        // plain insert of proxy->source, so a pair whose two slots are both listed as
        // "from"s simply exchanges the two rows - and any number of *disjoint* pairs can
        // therefore go into one call: every pair's slots stay in fromIndices, no pair
        // touches a slot another pair already claimed, and the whole batch lands in one
        // layout pass instead of one swap per 120 ms. A slot may take part in at most
        // one pair per pass, which is what `used` below enforces; the rest converge on
        // the next pass.
        var moves = [];
        var current = list.slice();
        var usedSlots = {};
        for (var i2 = 0; i2 < n; ++i2) {
            if (current[i2] === target[i2]) {
                continue;
            }
            var from = current.indexOf(target[i2]);
            if (from <= i2) {
                continue;
            }
            var slotTo = slots[i2].slot;
            var slotFrom = slots[from].slot;
            if (slotTo === slotFrom || usedSlots[slotTo] || usedSlots[slotFrom]) {
                // A slot already scheduled in this call, or a source that is not a
                // real grid slot: leave it to the next pass rather than risk a
                // one-sided move.
                continue;
            }
            usedSlots[slotTo] = true;
            usedSlots[slotFrom] = true;
            moves.push(slotTo, slotFrom, slotFrom, slotTo);
            var tmp = current[i2];
            current[i2] = current[from];
            current[from] = tmp;
        }

        var changed = false;
        if (moves.length) {
            iconState.reordering = true;
            try {
                gridView.currentIndex = positioner.move(moves);
                changed = true;
            } catch (err) {
            }
            iconState.reordering = false;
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
            return false;
        }
        iconState.reordering = true;
        try {
            gridView.currentIndex = positioner.move([last, hole]);
        } catch (err) {
        }
        iconState.reordering = false;
        gridView.forceLayout();
        writeCompactPositions();
        return true;
    }

    // org.kde.trans: a delete, or a drag-out to another fence or to Dolphin, is a
    // model row removal - not a new listing - so onListingCompleted never fires and
    // nothing re-densified the grid: the vacated cell stayed reserved forever and
    // every later drag mapped onto indices that still contained the hole. The rows
    // arrive one at a time and the view needs a moment, so react once, after a
    // quiet period, and only when the listing is provably complete.
    Timer {
        id: removalTimer
        interval: 400
        onTriggered: {
            var urls = collectUrls();
            // org.kde.trans: listingIsComplete() routes through viewIsSettled(), which
            // wants a delegate for every slot - impossible while the blank cell a
            // delete leaves still exists, so the pass retried 12 times and gave up.
            // Gate on the model instead: it has to be done listing, and the view has
            // to show at least one real icon.
            var listingReady = true;
            try {
                if (typeof dir.status === "number" && dir.status !== 0) {
                    listingReady = false; // anything but FolderModel::Ready
                }
            } catch (err) {
            }
            if (!listingReady || urls.length < 1) {
                if (main.removalTries < 12) {
                    ++main.removalTries;
                    removalTimer.restart();
                }
                return;
            }
            main.removalTries = 0;
            if (!iconState || !iconState.ready) {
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
            // One move per pass: the delegates have to re-lay out before the next
            // hole can be seen, so close them one at a time until the grid is dense.
            if (closeOneHole()) {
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
                main.clearSelectionEntirely();
                // Positioner::move() ends with m_folderModel->updateSelection(sourceRows,
                // true), and a re-rank is a chain of these passes spread over hundreds of
                // ms, so the fixed 5-try window expired while later passes were still
                // selecting - that is why both moved icons stayed highlighted. Keep dropping
                // the selection while the settling loop is still running, plus a short grace
                // period for the selection made by its very last move().
                if (!policyTimer.running && main.clearTries >= 8) {
                    main.clearingSelection = false;
                    normTimer.stop();
                    return;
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
            // Deliberately NOT resetting normTries/clearTries here: a reshuffle is a
            // chain of these passes, and restarting the counter on every pass is what
            // kept the window permanently open - it then cleared the selection of any
            // manual drop that happened to land in the middle of it.
            main.clearSelectionEntirely();
            normTimer.restart();
        }

        // Every pass performs exactly one swap (the move pair stock uses), so a
        // permutation deeper than one swap needs more passes. Schedule the next one as
        // soon as the delegates have re-laid out; it stops by itself because each pass
        // fixes one more slot and reports changed=false once the order is right.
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
                    // good, and nothing else ever closes it again.
                    if (firstHole() !== -1) {
                        main.holeTries = 0;
                        removalTimer.restart();
                    }
                }
            }

            // org.kde.trans: rowsRemoved is the only signal a delete or a drag-out
            // produces (there is no listing completed for it), so this is where the
            // grid has to be compacted again.
            onRowsRemoved: {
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
    }
}
