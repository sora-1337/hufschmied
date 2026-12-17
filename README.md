# Hufschmied

**Version 0.87** - released 2026-12-17 - see the [changelog](CHANGELOG.md)

A gentle horse workshop for **Horses of Hoofprint Bay**: edit exported horse files (*Ferry horses*) and whole ranch saves (*Savestate*), with history, side-by-side diff, spoiler-free mode, dark mode, German/English and quick share.

Windows 10/11, nothing else to install (it uses the Windows PowerShell that ships with Windows). No admin rights needed.

## Is it safe? How does it work?

Short answers: it never uploads anything and needs no admin rights. Its only downloads are things you ask for: AssetRipper (once, for horse pictures) and new versions of itself (**Help > Check for updates**, checksum-verified). It is one readable text file: PowerShell plus a few hundred lines of C# that are compiled in memory (no `.dll` on disk).

* [Safety overview with a network diagram](docs/SAFETY.md) - including a no-install **portable** way to run it (`Start-Hufschmied.bat`)
* [Architecture](docs/ARCHITECTURE.md) and [Questions and answers](docs/FAQ.md)
* [Licence (MIT)](LICENSE) and [notices](NOTICE.md): the game's artwork is never shipped, AssetRipper is downloaded by you, not bundled

Hufschmied is an unofficial fan tool, not affiliated with the game's studio.

On first start a short guide explains the two modes (green = Ferry horses, purple = Savestate), shows the folders it found and offers the one-time picture setup. You can open it again under **Help > Welcome guide**. **Help > Check for updates** installs a newer version for you; the Help menu also links the community Discord and shows the version you run.

## What it looks like

All pictures are made from sample data. Click one to see it full size.

| | |
|---|---|
| ![The horse editor](docs/screenshots/01-ferry-editor.png) | ![The Looks studio](docs/screenshots/02-looks-studio.png) |
| **Horse editor (green, Ferry mode).** Pick a horse, change it, press Save. Spoiler free hides what the game wants you to discover (personalities, potentials) until you click it. | **Looks studio.** Colours, leg whites, face markings and coat patterns with a live preview and backdrop switches. |
| ![Care and personalities](docs/screenshots/04-care-and-personalities.png) | ![Stats](docs/screenshots/03-stats.png) |
| **Care and Tack.** Add or remove personalities, cure conditions, make a horse spotless. | **Stats.** Strength, endurance, confidence and more; one click to train to full potential. |
| ![Horse generator](docs/screenshots/07-horse-generator.png) | ![Light theme](docs/screenshots/05-light-theme.png) |
| **Horse generator.** Roll a brand-new horse (name, looks, personalities with an isolated reroll) and create it as a real horse file. | **Light and dark theme**, English and Deutsch. The window colour always tells you the mode. |
| ![Repair kit](docs/screenshots/06-repair-kit.png) | ![Savestate horses](docs/screenshots/08-savestate-horses.png) |
| **Repair kit.** Finds damaged or missing horse files and heals them from a healthy copy, your backups or your saves. Backs up first. | **Savestate mode (purple).** Every horse of a whole ranch save, where each one is mentioned, and safe "chain actions" (remove, erase, change gender, set parents). |
| ![Yard and buildings](docs/screenshots/09-savestate-yard-buildings.png) | ![Check and Repair](docs/screenshots/10-check-and-repair.png) |
| **Yard and money.** Money, prestige, shop stages and buildings with dropdowns that only offer what the game really allows. | **Check and Repair.** Scans the save for problems (checksum file, dangling links) and fixes the ticked ones. |
| ![History and revert](docs/screenshots/11-history-diff-revert.png) | ![Savestate horse in the editor](docs/screenshots/12-savestate-horse-in-editor.png) |
| **History and revert, like a git diff.** Every save is kept. See exactly what a revert would change, field by field, and take a version back. | **Open any savestate horse in the full horse editor** and go back with one button; the changes land in the open save. |

## Download and install - the click-through way

No command line needed. GitHub is just a website where projects are stored; you only need your browser.

1. Open the project page: **https://github.com/sora-1337/hufschmied**
2. On the right side click **Releases**, then the newest one at the top. *(No Releases yet? Use the green **Code** button > **Download ZIP** instead, extract it and double-click `Start-Hufschmied.bat`; that runs it without installing.)*
3. Scroll down to **Assets** and click **`Hufschmied-<version>.zip`** to download it. (The other files in the list are only for the in-app updater; you do not need them.)
4. Windows marks downloads from the internet. Right-click the downloaded zip > **Properties** > tick **Unblock** > **OK**.
5. Right-click the zip > **Extract All...** and pick a folder (the Desktop is fine).
6. Open the new folder and double-click **`Install-Hufschmied.bat`**. A small text window shows the progress, Hufschmied starts, and you get a Start Menu entry and a Desktop shortcut. No admin rights needed. If Windows says "Windows protected your PC", click **More info > Run anyway**; the whole app is plain text you can read first ([safety overview](docs/SAFETY.md)).

**Updating later:** open Hufschmied and choose **Help > Check for updates...**. It looks for a newer version on the project page (only when you click it), shows what is new, and on **Yes** downloads it, checks it, installs it and restarts the app. Your settings, horses and saves are not touched. Close any other Hufschmied windows first. (A copy started with `Start-Hufschmied.bat` is portable and cannot update itself; it opens the download page instead.) The Help menu also shows the version you are running and links the community Discord.

## Install (one line, for people who like the command line)

Open **PowerShell** and paste:

```powershell
irm https://raw.githubusercontent.com/sora-1337/hufschmied/main/install.ps1 | iex
```

It installs to `%LOCALAPPDATA%\Hufschmied`, adds a Start Menu entry and a Desktop shortcut, and starts the app.

**Update:** use **Help > Check for updates...** in the app, or run the same line again.

**Remove:**

```powershell
$env:HUFSCHMIED_UNINSTALL = '1'; irm https://raw.githubusercontent.com/sora-1337/hufschmied/main/install.ps1 | iex
```

Options are environment variables set before the line, e.g. `$env:HUFSCHMIED_NODESKTOP='1'`: `HUFSCHMIED_NODESKTOP`, `HUFSCHMIED_NOSHORTCUTS`, `HUFSCHMIED_NOLAUNCH`, `HUFSCHMIED_REF` (branch or tag), `HUFSCHMIED_UNINSTALL`.

## Horse pictures (optional)

The game stores an 800x600 portrait next to every horse file. Hufschmied can redraw that portrait from the horse data - for horses
that have none, after you change a horse's looks, in exports and quick shares, and on demand (Edit > Redraw picture from horse data).

This needs a small picture pack (`HorsePngPack.hpk`, about 2 MB). It is **not** part of this repository or the download, because it is
derived from the game's own artwork - so it is built on your own PC from your own copy of the game, once:

- In Hufschmied: **Edit > Set up horse pictures (one time)...** (or run `Build-HorsePictures.ps1`, which sits next to `Hufschmied.ps1`).
- It finds the game in your Steam library, downloads [AssetRipper](https://github.com/AssetRipper/AssetRipper) (free, GPL-3.0) from its
  official GitHub release, lets it read the game into a temporary folder (about 2 GB, removed afterwards; the game folder is never changed)
  and writes the pack to `%LOCALAPPDATA%\Hufschmied`. It takes a few minutes and shows an ASCII horse and a progress bar while it works.
- Keep the pack to yourself; do not upload or share it. (`-Force` rebuilds it, e.g. after a game update; `-GameDir` points at the game
  folder if it is not found.) Without the pack everything else works as before.

How the renderer was reverse-engineered is in RESEARCH.md; `tools/companion/` holds the C# source of the pack builder.

The result is a close copy, not pixel-exact: plain coats are within a few colour levels, patterns match, rough fur and dirt are not drawn.
Colours come from the palette that is active in the Looks tab (the savestate's custom palette when it has one).

## Looks studio and horse generator

- **Looks tab**: a large live preview (the horse list folds away while you are on this tab; "Show horse list" brings it back) that redraws
  while you drag a slider. Every number sits in a box you can select, copy, type into or paste into (Enter applies, Esc undoes); typed
  values are stored exactly, not rounded to the slider step.
- **Copy look / Paste look**: a horse's whole appearance (colours, leg whites, head markings, coat patterns) is one line of text
  (`HHLOOK1 0.65,0.53,...`) you can keep, share or paste into another horse. **Random look** rolls a new one.
- **Edit > New horse (generator)...**: makes a complete new horse (name, gender, age, potential, looks) with a live preview, then asks whether
  it goes into your **Ferry horses** or into the **open savestate** (through the usual integrate steps).
- **Savestate pictures**: horses inside a save get their portrait drawn automatically and cached as
  `%LOCALAPPDATA%\Hufschmied\cache\pics\<save id>-<horse id>.png`, so the same horse in two saves never shares a picture. Changing a horse's
  looks in the editor refreshes its cached picture. (A save's id is its starter horse's id.)
- **Backdrop switches** under the preview (dark grey, pure white, soft white, pure black). Leg whites are named by leg (front/back,
  left/right); face markings and coat patterns say which part of the horse they change.
- **Stat presets** (Stats tab): Challenging horses, Mid range, Surprises, Wonderchild, Natural athlete, Regional, Global master, Halfgod and
  Maxxed out set the strength and endurance potentials inside a range; **Randomize** picks a preset. **Blind** keeps the new potentials
  hidden behind the `?` pills (always on in Spoiler free mode).
- **Dirty spots** (Care tab): toggle every hoof, body, rough-fur and mane/tail spot of a horse.
- The old *Heal horses* button is now the **Repair kit**.
- **Settings > Folders**: pick your own Horses folder and savestates (Games) folder if the game lives somewhere unusual; Hufschmied
  remembers them in `%APPDATA%\Hufschmied\settings.json`. Empty means automatic.
- A little horseshoe **icon** for the window, taskbar and the Start Menu / Desktop shortcuts (drawn by the app itself).
- Saving is quiet: the status line just says "Saved <horse>" or "Saved <savestate>". The checksum note (validation.txt) is in Help.
- **Spoiler free** also hides unborn foals (horses with a negative age), so a pregnancy is not given away by the horse list or its count.

## Safe by design

- Your original save/horse files are backed up before every write (Backups button), and nothing is written while the game is running.
- Edits to a ranch save have not been tried inside the game by the author yet: test on a copy of the slot first.
- Uninstall removes only the program; your settings (`%APPDATA%\Hufschmied`) and all game files stay.
- The installer checks that the download parses before replacing anything, and keeps the old version if something fails.

## Files

`install.ps1` the installer - `Hufschmied.ps1` the whole app (one file) - `Start-Hufschmied.bat` portable start - `ENUMS.md` what the game's number codes mean.
