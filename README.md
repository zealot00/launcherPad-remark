# Classic Launchpad

A native macOS launcher that reproduces the **classic Launchpad** (the macOS 11/12
era grid launcher), as an alternative to the macOS 27 redesign.

Everything is AppKit — no third-party dependencies, no web view, no helper
processes.

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?style=flat&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat&logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

![Classic Launchpad](Screenshots/launchpad-page1.png)

| | |
| --- | --- |
| ![Searching](Screenshots/launchpad-search.png) | ![A folder](Screenshots/launchpad-folder.png) |
| **Searching** — the field filters while you type | **A folder** — the user puts the applications into groups |
| ![The content of a folder](Screenshots/launchpad-folder-open.png) | ![Preferences](Screenshots/launchpad-preferences.png) |
| **Inside a folder** — the arrow goes back to the root page | **Preferences** — hot key, grid, icon size, application names |

## What it does

| Classic Launchpad behaviour | Here |
| --- | --- |
| Full screen overlay covering the desktop | Borderless `NSPanel` on the screen under the cursor, window level **19** — above normal windows, **below the Dock (20)** and the menu bar (24) |
| Blurred wallpaper as the backdrop | The current desktop picture is read from the wallpaper store, scaled to cover, Gaussian blurred and darkened |
| Icon grid | **7 columns × 5 rows = 35 apps per page**, real system icons, app names below |
| Centred content | A row that is not full (a short search result, a half empty last page) is centred on the screen instead of hanging in the top left corner; the block of rows is centred vertically as well |
| Vertical balance | The selection halo, the icon and the name form one block that is centred in its cell, so the space above the halo and the space below the name are equal; the caret in the search field sits on the vertical centre line of the capsule |
| Page dots | One dot per page, current page highlighted, shown only when there is more than one page |
| Search field | Translucent capsule at the top centre, filters as you type, exact/prefix matches sort to the front |
| Launch & dismiss | Click an icon or press Return — the app launches and the launcher hides itself |
| Escape | Hides the launcher — inside a folder it goes back to the root page first |
| Arrow keys | Move the selection across the grid and across pages |
| Typing letters | Goes straight into the search field |
| Paging | Trackpad swipe (horizontal), trackpad scroll, mouse wheel, Page Up / Page Down |
| Remembers where you were | The launcher comes back to the page — and to the folder — it was left on |
| Rearranging | Drag an icon onto another one and it takes its place; the order is kept |
| Folders | The user creates them: a folder shows the icons it holds, the arrow next to its name goes back |
| Icon size | The icons keep the size that was chosen — a full grid becomes more pages, not smaller icons |

## Building

Requires Xcode Command Line Tools and Swift 5.9+ (developed and verified with
Swift 6.2 on macOS 27.2).

```bash
# plain SwiftPM build
swift build -c release

# build + assemble a double-clickable .app bundle
./Scripts/build_app.sh release
open build/ClassicLaunchpad.app
```

`Scripts/build_app.sh` wraps the binary in `build/ClassicLaunchpad.app` with
`LSUIElement=1`, so the launcher lives in the menu bar and adds **no icon to
the Dock**.

## Using it

* **Menu bar item** — click the grid glyph to toggle the launcher.
* **Global hot key** — <kbd>⌥</kbd><kbd>Space</kbd> toggles the launcher from
  anywhere. Registered through Carbon (`RegisterEventHotKey`), so it needs
  **no accessibility permission**.
* **Menu** — open the launcher, reload the application list, or quit.

### Permissions

None are requested. The launcher does not use the accessibility API, does not
read the screen, and does not ask for screen recording. The wallpaper is read
from the wallpaper store on disk, and the global hot key is a system hot key.

## How applications are found

1. Directories: `/Applications`, `/System/Applications`, `~/Applications`,
   `/System/Library/CoreServices/Applications`,
   `/Library/Application Support/Applications`, plus `Applications` on every
   mounted volume (sub folders such as `Utilities` are included as well).
2. The system application index (the one LaunchServices consults) is queried
   for application bundles in other places — external volumes, other users'
   folders, apps installed outside `/Applications`. The results are merged in
   once the index answers.

Sub folders are searched as well — `/Applications/Utilities/App.app` and
`/Applications/Vendor/Tool/App.app` are both found.

### Which applications are shown

Three rules decide what ends up in the launcher:

* **A menu bar application is an application.** A bundle with `LSUIElement`
  (V2rayU, ClashX, OneDrive, Google Drive …) has no icon in the Dock, but the
  system launcher shows it — so this one does as well.
* **A folder with the name `.app` is not an application.** Some tools ship
  one without an `Info.plist`; those are left out, the same way the system
  launcher leaves them out.
* **An empty name is no reason to drop an application.** Some bundles carry an
  empty `CFBundleDisplayName` (UClient does) — the name of the bundle is used
  then.

The name of an application is the one the Finder shows: the name of the
folder, or the name the bundle carries in the language of the user. Apple's
own applications are the one exception — macOS keeps their translated names
in a private table of the system, so they stay English here.

## Arranging the launcher

The arrangement belongs to the user: the launcher never rearranges the icons on
its own.

![A folder on the root page](Screenshots/launchpad-folder.png)

* **Dragging** — drag an icon onto another one and it takes its place. The
  new order is kept and comes back the next time the launcher opens.
* **Folders** — right click an icon and choose *新建文件夹…*. The folder draws
  the icons of the applications it holds. A click on the folder opens it, the
  arrow next to its name goes back to the root page.
* **An application into a folder** — drag it onto the folder, or use *加入文件夹*
  in the context menu. *从文件夹移出* takes it out again.
* **Renaming and deleting** — right click the folder: *重命名…* and
  *删除文件夹*. The applications of a deleted folder go back to the root page.
* **The page is remembered** — the launcher comes back to the page it was left
  on, and to the folder it was open in. Every view keeps its own page.
* **Resetting** — right click an empty place and choose *重置布局*: the folders
  are gone and the applications are back in the order of the catalogue.

The icons never change their size. A launcher that shrinks its icons as the
number of applications grows turns into a dense wall of unreadable tiles —
here a full grid simply gets more pages.

![The content of a folder](Screenshots/launchpad-folder-open.png)

## Source layout

```
Sources/ClassicLaunchpad/
├── main.swift              entry point, command line handling
├── AppDelegate.swift       menu bar item, global hot key, app lifecycle
├── LauncherController.swift  show/hide, search, keyboard handling, launching
├── LauncherWindow.swift      the borderless panel
├── LauncherViews.swift       search bar, page dots, root view (wallpaper)
├── IconGridView.swift        the grid: layout, drawing, selection, paging, dragging
├── GridEntry.swift           one cell of the grid: an application or a folder
├── LayoutStore.swift          the folders, the order and the page that was left on
├── AppCatalog.swift          application discovery and icons
├── WallpaperProvider.swift   current wallpaper -> blurred cover background
├── GlobalHotKey.swift        Carbon global hot key
├── StatusItemController.swift  menu bar item
└── SelfTest.swift            end-to-end interaction test
```

## Verifying it

The app ships with a self test that drives the **real** event queue (synthesised
key, scroll and mouse events) instead of calling the handlers directly:

```bash
./build/ClassicLaunchpad.app/Contents/MacOS/ClassicLaunchpad --selftest
```

It checks the application list, the page count and dots, the menu bar item, the
global hot key, live search filtering, Escape, the arrow keys, page keys,
trackpad scrolling, wheel notches, clicking an icon and pressing Return — and
that the launched application is really running.

Screenshots can be produced without screen recording permission:

```bash
./build/ClassicLaunchpad.app/Contents/MacOS/ClassicLaunchpad \
    --screenshot shot.png [--query "chrome"] [--page 2]
```

The list of applications can be printed — name, bundle identifier and path.
It is the way to compare the launcher with the system one:

```bash
./build/ClassicLaunchpad.app/Contents/MacOS/ClassicLaunchpad --print-catalog
```

The arrangement of the user can be written and read from the command line —
the same place the launcher keeps it:

```bash
./build/ClassicLaunchpad.app/Contents/MacOS/ClassicLaunchpad \
    --set-layout '{"folders":[{"id":"work","name":"工作","appIDs":["com.apple.AppStore"]}],"rootOrder":["folder:work"]}'
```

## License

[MIT](LICENSE) — see the file for the details.
