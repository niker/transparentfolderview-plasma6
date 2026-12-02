# Changelog

All notable changes to the Transparent Folder View plasmoid.

## Unreleased

### Bug fixes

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
  showed a gap in the middle of the icons. The fence now forgets the vanished
  entry and steps the next icon into the freed cell, repeating until the grid is
  dense again; a grid left with gaps by an older version is closed once at
  startup. This now also happens while sorting is set to *Unsorted* (the gap
  used to survive until you switched to another sort order) and under **Sort by
  Most Used**, which previously ignored the reflow entirely.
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
