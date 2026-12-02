/*
    SPDX-FileCopyrightText: 2026 org.kde.trans contributors

    SPDX-License-Identifier: GPL-2.0-or-later

    org.kde.trans: per-icon state for the Fences-style layout.

    Everything that is stored per icon (the manual order, the "most used"
    counters and the icon grid positions) lives here, in memory, for the whole
    plasmashell session. The copy on disk is only a cache for the current
    session: it is read once when the applet starts and immediately wiped from
    disk again, so anything that survives does so because this object still
    holds it - not because it was written to the configuration file.

    Consequences (this is the intended policy for all per-icon persistence):

      * An icon disappears (unmounted share, disconnected network folder,
        deleted file) -> its state is dropped from disk right away but stays in
        memory. If it comes back during the same session it reappears exactly
        where it was.
      * The icon comes back after a reboot and plasmashell no longer has it in
        memory -> it is treated as a new icon and appended at the end.
      * Removing an icon and restarting plasmashell therefore loses its
        settings, which keeps the stored state from growing forever.
*/

import QtQuick

QtObject {
    id: iconState

    // Set once the applet has finished restoring its configuration; nothing is
    // read from or written to disk before that.
    property bool ready: false

    // Manual order, as URLs. Items missing from this list are appended at the
    // end, in the model's own order.
    property var manualOrder: []

    // url -> number of times the icon was executed/opened this session.
    property var useCounts: ({})

    // When true the view is ranked by useCounts instead of by manualOrder.
    property bool sortMostUsed: false
        onSortMostUsedChanged: changed()

    // True while the applet itself is reordering the view; the reorder code in
    // FolderView uses it to ignore the layout churn it causes itself.
    property bool reordering: false

    // The applet configuration this object caches. Bound by the owning view;
    // without it nothing is ever read from or written to disk.
    property var config: null

    // org.kde.trans: emitted whenever state that can change the icon order moved -
    // a use counter, or the ranking mode. FolderView holds `iconState` in a plain
    // property bound to this object, and a binding to another object never re-
    // notifies when one of its inner properties changes, so a property-change
    // handler on it would never run; the view has to be told explicitly.
    signal changed()

    // ---------------------------------------------------------------- ordering

    // Returns index of `url` in the manual order, or -1.
    function orderIndex(url) {
        return manualOrder.indexOf(url);
    }

    // Moves `url` so that it lands at position `to` in the sequence. The list
    // is always dense - there are no gaps and no free grid slots, and a URL can
    // never appear twice (a duplicate here is what makes an icon show up twice).
    function moveInOrder(rawUrl, to) {
        // Every entry of manualOrder is a plain URL string (that is also the form the
        // view reports and the form saved to disk). A QUrl or any other wrapper value
        // never compares equal to those strings, which would append a second copy of
        // the icon instead of moving it.
        var url = String(rawUrl);
        var from = manualOrder.indexOf(url);
        if (from === -1) {
            manualOrder.push(url);
            from = manualOrder.length - 1;
        }
        dropDuplicate(url, from);
        if (to < 0) {
            to = 0;
        }
        if (to > manualOrder.length - 1) {
            to = manualOrder.length - 1;
        }
        if (from === to) {
            return;
        }
        manualOrder.splice(from, 1);
        manualOrder.splice(to, 0, url);
    }

    // Keeps every URL in the list exactly once, dropping later copies.
    function dropDuplicate(url, keepIndex) {
        for (var i = manualOrder.length - 1; i >= 0; --i) {
            if (manualOrder[i] === url && i !== keepIndex) {
                manualOrder.splice(i, 1);
            }
        }
    }

    // Makes sure every URL of the view is known, appending unknown ones last.
    function syncOrder(urls) {
        for (var i = 0; i < urls.length; ++i) {
            if (manualOrder.indexOf(urls[i]) === -1) {
                manualOrder.push(urls[i]);
            }
        }
        for (var j = manualOrder.length - 1; j > 0; --j) {
            if (manualOrder.indexOf(manualOrder[j]) < j) {
                manualOrder.splice(j, 1);
            }
        }
    }

    // Drops state of URLs that are no longer shown. Memory is kept (so a
    // remount restores the old spot), only the disk copy is pruned.
    function pruneDisk(urls, config, complete) {
        if (!ready || !config) {
            return;
        }
        // org.kde.trans: `complete` says whether `urls` is provably the whole folder.
        // Anything but an explicit true means "I am not sure", and pruning on a guess
        // is what left a four icon folder with a two entry manualOrder on disk - the
        // missing icon then reappeared at the end of the order after the next start.
        if (complete !== true) {
            return;
        }
        var keep = {};
        for (var i = 0; i < urls.length; ++i) {
            keep[urls[i]] = true;
        }

        var order = [];
        for (var j = 0; j < manualOrder.length; ++j) {
            if (keep[manualOrder[j]] && order.indexOf(manualOrder[j]) === -1) {
                order.push(manualOrder[j]);
            }
        }
        config.manualOrder = JSON.stringify(order);

        var counts = {};
        var haveCounts = false;
        for (var url in useCounts) {
            if (keep[url]) {
                counts[url] = useCounts[url];
                haveCounts = true;
            }
        }
        config.useCounts = haveCounts ? JSON.stringify(counts) : "";
    }

    // org.kde.trans: a delete or a drag-out takes the file away for good, so the
    // in-memory order must drop it too - pruneDisk() alone leaves the URL in
    // manualOrder, and every later reorder maps onto indices that still include
    // the hole. `complete` must be an explicit true, for the same reason as in
    // pruneDisk(): a partial listing may never truncate the order.
    function forget(urls, complete) {
        if (!ready || complete !== true) {
            return false;
        }
        var keep = {};
        for (var i = 0; i < urls.length; ++i) {
            keep[urls[i]] = true;
        }

        var dropped = 0;
        var order = [];
        for (var j = 0; j < manualOrder.length; ++j) {
            var u = manualOrder[j];
            if (keep[u] && order.indexOf(u) === -1) {
                order.push(u);
            } else if (!keep[u]) {
                ++dropped;
            }
        }

        var counts = {};
        for (var url in useCounts) {
            if (keep[url]) {
                counts[url] = useCounts[url];
            } else {
                ++dropped;
            }
        }

        if (dropped === 0) {
            return false;
        }
        manualOrder = order;
        useCounts = counts;
        changed();
        return true;
    }

    // ------------------------------------------------------------- use counters

    function noteUse(url) {
        if (!url || url.length === 0) {
            return;
        }
        var counts = useCounts;
        counts[url] = (counts[url] || 0) + 1;
        useCounts = counts;
        if (ready && config) {
            var out = {};
            for (var url2 in counts) {
                out[url2] = counts[url2];
            }
            config.useCounts = JSON.stringify(out);
        }
        changed();
    }

    function useCount(url) {
        return useCounts[url] || 0;
    }

    // ------------------------------------------------------------ (de)serialise

    // Reads every per-icon key into memory and wipes the disk copy. Called once
    // per plasmashell session, which is what makes the state session-scoped.
    function load(config) {
        if (!config) {
            return;
        }

        try {
            var order = JSON.parse(config.manualOrder);
            if (order instanceof Array) {
                manualOrder = order;
            }
        } catch (e) {
        }
        // A stored list that holds the same URL twice would show that icon twice.
        syncOrder(manualOrder);

        try {
            var counts = JSON.parse(config.useCounts);
            if (counts && typeof counts === "object") {
                useCounts = counts;
            }
        } catch (e) {
        }

        sortMostUsed = (config.sortMostUsed === "true");

        ready = true;
        // sortMostUsed is a property of the view, not per-icon state - like the sort
        // mode itself it survives a restart, so it is deliberately not wiped.
        wipeDisk(config);
        changed();
    }

    function wipeDisk(config) {
        if (!config) {
            return;
        }
        config.manualOrder = "";
        config.useCounts = "";
        config.positions = "";
        config.changedPositions = "";
    }

    // Writes the current in-memory state back to disk. `urls` are the URLs the
    // view shows right now; everything else is pruned from the disk copy.
    function save(config, urls, complete) {
        if (!ready || !config) {
            return;
        }
        pruneDisk(urls, config, complete);
    }
}
