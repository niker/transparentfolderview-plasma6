# Changelog

All notable changes to the Transparent Folder View plasmoid.

## Unreleased

### Improvements

- The hard floor applied to a restored fence is now 32 px instead of Plasma's
  192 px, so a fence can no longer be trapped at a size it was never given.

### Known issues

- A single-row fence can still come back taller after a restart. Lowering the
  layout floor alone did not change it, so the extra height is introduced by a
  different part of Plasma; the start-up diagnostics added in this build will
  tell us whether it happens while saving or while loading.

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
