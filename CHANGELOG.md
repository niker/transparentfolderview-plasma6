# Changelog

All notable changes to the Transparent Folder View plasmoid.

## Unreleased

### Improvements

- A fence no longer grows back after a restart. Plasma restored the saved
  height with a 192 px floor, so a single-row fence came back taller than it
  was, with empty space above and below the icons. The floor is now 32 px -
  still large enough to grab a fence that has shrunk to its minimum.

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
