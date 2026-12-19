# Changelog

All notable changes to the Transparent Folder View plasmoid.

## 1.0.53

### Improvements

- A fence named after a hidden folder drops the leading dot in its title, so
  `.config` is captioned "config". A folder called just "." keeps its dot and a
  custom title is never rewritten.

## 1.0.52

### Fixes

- A fence no longer jumps back to an older position and size every time you
  log out or restart Plasma. The geometry the plasmoid remembered for itself
  was never refreshed after the first repair, so it kept pulling the fence
  back to that stale rectangle; it now defers to Plasma's own geometry record
  when Plasma really has one, and keeps its own record in step with manual
  moves and resizes.
- The title band is sized to the caption instead of to a fixed icon size, so
  the text no longer hangs out of the darker background when fonts are scaled
  up or the font is tall.

## 1.0.51

### Improvements

- Application shortcuts (`*.desktop` files) now look right on every Qt
  version. When Plasma has already resolved a shortcut - which it does for
  fences pointed at `desktop:/` - its own name and icon are taken as they
  are and the file is never read, so localized names and game icons survive
  on Plasma 6.7 / Qt 6.11, where reading a local file from QML is refused by
  default. Where Plasma does hand over the raw file, the shortcut is now
  located through its real path instead of only the URL the model reports,
  and a shortcut that still cannot be read is shown with its `.desktop`
  suffix removed rather than as a literal file name.
- The title of a fence shows the **name of its folder** instead of the whole
  path, and it now sits on its own band above the icons instead of covering
  the first row. Custom titles and "no label" behave as before.

### Cleanup

- The temporary logging added while tracking down the shortcut problem is
  gone: nothing is written to the journal or to `/tmp` anymore, and the
  reader no longer retries a local file that Qt refuses outright.

## 1.0.46

### Improvements

- Application shortcuts (`*.desktop` files) now show the name and icon the
  desktop itself would show, not the file name. The shortcut is read in your
  system language: a localized `Name[cs]` is used when bare `Name=` is absent,
  exactly like Plasma's own desktop, and a shortcut without an `Icon=` falls
  back to the icon Plasma picks for it. Shortcuts whose file name contains
  spaces are resolved too.
- New folder views start in **Manual** icon order instead of sorting by name,
  so icons can be dragged straight away: drop an icon on the left or right
  edge of a neighbour to place it before or after it (dropping on the middle
  opens the file). Manual order is kept across restarts, and files that
  appear later are appended at the end. Existing fences keep whatever sort
  you chose for them.
- A new folder view now defaults to a **black background at 30 %** opacity,
  which suits most wallpapers.

### Bug fixes

- Adding a new folder view no longer resets the settings of the existing
  ones. Every fence used to write its layout and diagnostics back to the
  Plasma configuration on each startup pass and after each move; those
  writes landed while Plasma was renumbering containments for the new
  fence, and whole config groups were rewritten from defaults. The fence
  now writes only when a value has really changed, and the diagnostic
  logging is silent unless switched on by hand.

## 1.0.45

### Performance

- Re-ordering the icons is now one relayout instead of one move per icon. A
  re-order used to be built out of *disjoint pair swaps*, and Plasma only accepts
  a swap when both cells are free to exchange in the same call - so a rotation,
  such as dragging the last icon of a long fence to the top, had nothing to batch
  and converged one swap per pass, a few hundred milliseconds apart. Eighty icons
  therefore shuffled for around twenty seconds. The whole target sequence is now
  handed to Plasma as a single complete permutation, which it applies in one call,
  so every icon moves at once.
- A delete starts closing the gap about twice as fast: the pass that re-densifies
  the grid no longer waits half a second for the model to settle. Asking Plasma
  early is safe - it defers a move while the folder is still listing and replays
  it on its own once the listing finishes.

### Bug fixes

- Moving an icon no longer leaves the fence unclickable for a few seconds. The
  icons used to blink and refused both single clicks and rubber-band selection
  until the fence settled. Two separate faults combined: the reorder handed
  Plasma every icon in the fence, including the ones that stay where they are,
  and Plasma marks each icon it is told about as selected - so a move selected
  the whole fence; the window that cleans up that selection then retried a fixed
  number of times whether or not anything was still selected, clearing an
  already empty selection over and over. Now only the icons that really change
  cell are passed to Plasma, and the cleanup watches the live selection instead
  of counting attempts: it closes as soon as the selection has been empty twice
  in a row, and gives up at once if it sees that you selected something yourself.
- Deleting a file while sorting is set to *Unsorted* or **Sort by Most Used**
  now closes the gap straight away instead of leaving one cell open until you
  change the sort order. The fence asks Plasma to shift every icon left into
  the vacant cell in one batch - the same relayout a sort-order change performs,
  which is why switching the sort used to "fix" it. Two defects kept that shift
  from working: the target cell was calculated with the number of columns that
  fit on screen instead of the model's row count, so every move was requested to
  a cell far below the grid, and a move onto a cell that another icon already
  occupies was requested anyway, which Plasma answers by pushing the icon to the
  far end of the grid rather than one cell left. The stale per-icon position
  overrides a delete leaves behind are now also renumbered into a dense run in
  the order you arranged them, so the gap does not come back after a restart
  either. Icons also move up from the next row when the gap is at the end of a
  row.
- A fence no longer comes back at the wrong size after a restart. Plasma only
  applies a saved geometry to applets that are already loaded when its layout
  finishes starting up; a folder view loads later and was handed a default,
  cell-aligned size instead, which Plasma then stored as the new geometry. The
  fence now keeps its own record of its rectangle and re-asserts it once the
  desktop has settled, so the size you set is the size you get back. While the
  desktop is still settling, a size pushed onto the fence is corrected instead
  of being recorded as your choice.
- Shortcut (`.desktop`) files keep showing their real name after restarting
  Plasma. Two cold-start races made the fence fall back to the raw file name:
  the entry url was read before its model row had one, and the check for an
  unresolved entry compared a name that Plasma had already stripped the
  `.desktop` suffix from. A failed read is now retried instead of being
  remembered for the lifetime of the icon.

### Improvements

- Deleting an icon, or dragging one out of the fence, no longer leaves an empty
  cell behind. The removed file kept its slot until the next restart, so the row
  showed a gap in the middle of the icons. The fence now detects the empty cell
  from the icon positions themselves rather than from view indices — after a
  delete those indices are already dense while the grid still has a hole — and
  rebuilds the slot map densely through the containment layout's own reset, then
  re-applies your manual arrangement. A grid left with gaps by an older version
  is closed once at startup. This now happens while sorting is set to *Unsorted*
  (the gap used to survive until you switched to another sort order) and under
  **Sort by Most Used**, which previously ignored the reflow entirely.
- A fence can be shrunk to 32 px, so a single-row fence is still easy to grab
  and resize.

## 1.0.29

### New features

- Manual icon ordering: drag an icon to any position while sorting is set to
  *Unsorted*. The order is remembered and restored after a restart.
- **Sort by Most Used** entry in the fence's context menu. Icons are ranked by
  how often you open them and re-order themselves as you use them. Turning the
  option off restores the previously selected sort order.
- Shortcut (`.desktop`) files on the desktop are shown as real icons with their
  proper name and icon instead of a plain file.

### Improvements

- New fences start with a dark translucent background: black at 30 % opacity.
- Dropping an icon onto another icon still opens it.

### Fixes

- Icons no longer stay highlighted after the view re-orders itself.
- Adding a new folder view no longer resets the settings of existing ones.
- Fixed the desktop crashing on startup when *Sort by Most Used* was enabled.
- Fixed icons disappearing or landing in the wrong place when dragging an icon
  over several others.
- The saved icon order is no longer shortened when the view is still loading.

## 1.0.2 and earlier

- Initial transparent folder view containment for Plasma 6.
