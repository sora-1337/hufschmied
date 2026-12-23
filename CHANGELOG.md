# Changelog

## 0.94 - 2026-12-23

- Fixed: "Check for updates" downloaded the new version but could not install it, because the app's own folder was still in use. Copies from 0.87 on can update to this version.

## 0.93 - 2026-12-23

- "Sort: gender, then age (all lists mixed)": in the savestate horse list this order now ignores the lists (yard, history and so on) and sorts every horse by gender, then age. The other orders stay grouped by list.

## 0.92 - 2026-12-23

Horse pictures now follow the game's coat rules much more closely:

- Roan "Fine flecks" are holes cut out of the "Whole-body wash" (they were painted white on top).
- Appaloosa "Blanket spots" also cut holes into the leopard dots.
- Leopard dots are smaller and softer, like in the game. Blanket and head markings have softer edges.
- Fixed: a pattern value close to 100% could lay a pale veil over the whole horse.

Looks studio: no more flicker while dragging a slider (the preview card blinked, and the outlines shimmered).

Pictures that were already saved change only when they are redrawn.

## 0.91 - 2026-12-23

- Looks studio: the "Unused" slider under Roan is gone. The value in the horse file is left as it is.

## 0.90 - 2026-12-23

- Looks studio sliders are much longer: each has its own line across the card, and the side columns grow with the window. Small mouse movements now make small colour changes.
- Clicking a slider no longer jumps the value to the mouse: it only takes hold, and dragging moves it from where it was. Hold Shift for fine steps, double-click to jump to a spot.
- Scrolling the columns with the mouse wheel no longer changes a slider on the way (Ctrl + wheel still nudges it).
- New Zoom button under the horse (100 to 300%), drag to move around, double-click the picture to zoom to a spot.

## 0.89 - 2026-12-23

- Unborn foals keep their negative age in the horse editor and you can change it, for example from -5 to -2, to shorten a pregnancy (-1 is the shortest). Before, the age box stopped at 0. Born horses cannot be set below 0. (Unborn foals are only listed with Spoiler free off.)

## 0.88 - 2026-12-20

- Reloading the horse list (Refresh, a change in the horse folder picked up by itself, saving) no longer blanks the editor for a moment, so a click right after a reload no longer lands on empty space. The picked horse stays selected and the editor stays on it.
- The list keeps its place: after a reload, a new sort order or a filter, the picked horse stays where it was on screen instead of the list jumping back to the top. The chosen status filter also survives a reload.
- New sort option under the filter, in the Ferry list and in the savestate list: name, age (youngest or oldest first), gender then name, gender then age. The choice is remembered.
- Age groups in the filter: Baby (age 0-3, still with its mum), Yearling (age 4-11) and Adult (age 12 and up), next to the existing statuses and lists.

## 0.87 - 2026-12-17

- Help menu: the running version in greyed-out text, a link to the Horses of Hoofprint Bay Discord, and **Check for updates...**.
- Updates: one click looks for a newer release on the project's GitHub page, shows the release notes, and on yes downloads the installer and its SHA-256 file, verifies it, closes the app, installs and restarts. Only when you click; nothing runs in the background. Portable copies get a link to the download page instead.
- Build: `Build-Dist.ps1` also writes `Hufschmied-Setup.ps1.sha256` (attach it to the release together with the installer).
- README: a screenshot gallery (editor, Looks studio, generator, Repair kit, savestate history diff, yard and buildings, ...) and a click-through "download from GitHub" guide that ends with the update button.
- Updater safety: it refuses to start while another Hufschmied window is open, and tells you if the install did not take (the old version stays).
- Docs rewritten for the current architecture: the embedded C# (why, what, how it is compiled in memory, the PowerShell fallback), the update flow and the release steps (ARCHITECTURE), the network section and checklist (SAFETY), new FAQ answers.

## 0.86 - 2026-12-17

- Horse editor: the Remove button for a revealed personality was pushed out of sight (the row was wider than its card), so removing was only possible while personalities were hidden - blind. Each personality now has its dropdown and Remove on one line, with the description and the discovered tick below, so Remove is always visible and you can see what you remove.

## 0.85 - 2026-12-17

- Opening a savestate puts the cursor straight into the search field, ready to type. While the field is focused and empty its outline breathes softly so you can see it is waiting for input; it stops as soon as you type.

## 0.84 - 2026-12-17

- Prettier search: a rounded field with a magnifier, hint text, a clear (x) button and a coloured outline while you type; Ctrl+F jumps to it. The list now updates a moment after you stop typing instead of on every keystroke.
- Mouse wheel over a drop-down or number box scrolls the page instead of changing the value (no more "ghost scrolling" in the horse settings after using the parents window or any list).
- Horse editor: personalities can be removed even while they are still hidden (a Remove button sits next to each hidden pill), and the others stay hidden.
- Optional focus log for chasing a window that loses focus: start with the environment variable HUFSCHMIED_FOCUSLOG=1; it writes who took the focus to %APPDATA%\Hufschmied\focus.log.

## 0.83 - 2026-12-17

- Horse generator: every personality badge has a small x to remove just that one (alongside the isolated reroll).

## 0.82 - 2026-12-17

- Building stages are now dropdowns with the real limits from the game data (Parking 3, Main house 3, Stables 4, Riding arena 3, Fields 4, Breeding station 3, Yearling paddock 2, Shed 2, Round pen 1, Trails 0, Town 0), with the price shown per stage. Days to build is a dropdown too.
- Tack shop and Clothes shop stage are dropdowns (0-2, the real range).
- Quick share (Discord) ignores a click that arrives right after switching mode or opening/closing the horse editor, so Discord no longer opens by accident while navigating.
- Menu: the potential entry now uses the same name as its button ("Train to full potential").

## 0.81 - 2026-12-17

- No more Windows SmartScreen / Defender warning about an unverified `.dll`: the fast helpers are compiled in memory, nothing unsigned is written to disk.
- The Ferry / Savestate mode buttons no longer flash a dark box on hover.
- Spoiler free also leaves unborn foals out of the parent pickers.

## 0.8 - 2026-12-17

**Look and feel**
- Soft, Nintendo-style Looks studio: the horse in the middle, adjustments grouped around it, live preview with a gentle crossfade.
- Backdrop switches (dark grey, pure white, soft white, pure black), icons on copy / paste / random look, clearer names for leg whites, face markings and coat patterns.
- Cards in the Info, Stats and Care tabs; calmer redraws and faster mode switches; a horseshoe app icon.

**Features**
- Stat presets (Challenging horses ... Maxxed out), Randomizer and a Blind mode that hides the new potentials.
- Dirty spots editor, Repair kit (formerly Heal horses), Kraulstelle (German).
- Horse generator: fairer sock / coat pattern odds, personalities as badges with their own reroll.
- Settings > Folders: custom Horses and savestates folders, remembered.
- First-start welcome guide (green = Ferry mode, purple = Savestate mode, folders, one-time picture setup); Help > Welcome guide opens it again.
- Spoiler free also hides unborn foals (negative age) from the lists and parent pickers.
- Saving is quiet: "Saved <name>".

**Speed and install**
- Compiled JSON reader / writer: a 1.1 MB save parses in milliseconds instead of seconds; start-up is about 2.5x faster.
- One fixed Windows app identity for the shortcuts and the taskbar; no lingering PowerShell window; reinstalling leaves unchanged shortcuts alone.

**Docs**
- Safety overview, architecture, FAQ, MIT licence and third-party notice.
