<img src="Resources/logo.png" width="96" height="96" alt="Dock Profiles logo" />

# Dock Profiles

A small macOS menu bar app that saves and switches Dock layouts. Plain Swift and
AppKit, no dependencies. It does no background work: it reads the Dock only when
you open the menu.

[![Switching Dock profiles: the Dock moves to the left, then hides, and the windows follow](docs/demo.gif)](docs/demo.mp4)

[Watch the full demo (36 seconds)](docs/demo.mp4)

## Using it

Click the Dock icon in the menu bar, or open the app again from Spotlight to get
the same menu at the pointer.

- **Switch**: click a profile, or press 1–9 with Command while the menu is open.
- **Save changes to the active profile**: arrange the Dock, then choose
  *Update "Name"*. A profile marked "(changed)" has unsaved changes.
- **Save as new**: *Save as New Profile…*. Typing an existing name offers to
  overwrite it.
- **Overwrite another profile**: *Overwrite ▸ Name…*

- **Fit Windows to Dock**: moves the bottom edge of every open window to the
  Dock, keeping its top edge and width. Fixed-size windows only move if the Dock
  covers them. Minimized, hidden and full-screen windows are left alone. Needs
  Accessibility permission, which macOS asks for the first time.
- **Fit Windows After Switching**: does the same after every profile switch. On
  by default. Side edges that touched the old Dock or the screen edge follow the
  new one, so full-width windows shrink and grow with a left or right Dock.

If you switch with unsaved changes, the app asks whether to save them first.

## What a profile contains

Apps, folders, files and spacers in order, plus the Dock's settings: position,
size, magnification and magnified size, minimize effect, minimize into app icon,
auto-hide and its timing, open indicators, recent apps, launch animation. The
full list is `DockState.settings` in `Sources/DockStore.swift`.

Profiles are property lists in `~/Library/Application Support/Dock Profiles`.

## Building

    ./build.sh             # builds build/Dock Profiles.app
    ./build.sh --install   # also installs it in /Applications and opens it
    ./test.sh windows      # tests window fitting on its own test windows
    ./test.sh switch       # tests that windows follow the real Dock as it changes
    ./test.sh              # switches the real Dock for a few seconds, then restores it
