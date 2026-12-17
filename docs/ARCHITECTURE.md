# How Hufschmied is built

One file, one job: read the game's JSON files, show them nicely, write them back safely.

The app is a **PowerShell 5.1 script (about 5,900 lines) with about 400 lines of embedded C#** for the few places where PowerShell is too slow or cannot reach (see *Why a little C#?* below). It is still a single, readable, plain-ASCII text file.

```mermaid
flowchart TB
    subgraph UI["WinForms window (green = Ferry mode, purple = Savestate mode)"]
        L["Horse list"] --- E["Editor tabs<br/>Info / Looks / Stats / Care / Raw"]
        SV["Savestate view<br/>yard, parents, semen, checks"]
        GEN["Horse generator"]
    end
    subgraph Core["Core (PowerShell, same file)"]
        J["JSON model<br/>(edit by path, keep unknown fields)"]
        V["Validation<br/>save checksum (validation.txt)"]
        H["History + backups"]
        R["Renderer<br/>draws the horse from its data"]
        T["Translations<br/>English / Deutsch"]
    end
    subgraph CS["Embedded C# (compiled in memory at start)"]
        HJ["HJson<br/>fast, exact JSON parse/write"]
        HP["HPaint<br/>window helpers, wheel guard"]
        SC["Studio controls<br/>sliders, soft picture panel"]
        HR["HorsePng<br/>draws the horse picture"]
    end
    subgraph Disk["Your disk"]
        F[("Horses/*.json + .png")]
        Sv[("Games/slot/save.json + validation.txt")]
        K[("Backups")]
        PK[("HorsePngPack.hpk<br/>built locally")]
    end
    UI --> Core
    Core --> CS
    J <--> F
    J <--> Sv
    V --> Sv
    H --> K
    R -->|reads| PK
```

## Why a little C#?

PowerShell is great for glue and forms, but four jobs were too slow or impossible in pure script. Each is a small block of C# inside `Hufschmied.ps1` (between `@'` and `'@` here-strings), compiled **in memory** by the C# compiler that ships with Windows' .NET Framework, using `Add-Type`, every time the app starts. Nothing is written to disk, so there is no `.dll` for SmartScreen or Smart App Control to flag (an earlier version cached a compiled dll next to the app and Windows complained, so that was removed).

| Block | What it does | Why not PowerShell |
|---|---|---|
| `$script:NativeCs` - `HJson`, `JNum` | Parses and writes the game's JSON, keeping numbers exactly as written (`1.0` stays `1.0`) | A 1.1 MB save took about 6 s to parse in script; it takes about 4 ms in C# |
| `$script:NativeCs` - `HPaint`, `WheelGuard` | Windows app identity, detaching from the console, pausing repaint while the editor is rebuilt, the search field's hint text, and "the mouse wheel over a drop-down scrolls the page instead of changing the value" | WinForms does not expose these; they need a few Windows API calls |
| `$script:StudioCs` | The soft Looks studio controls: gauge slider, rounded panels, crossfading picture, colour swatch | Custom painting must be a real control class |
| `$script:HpCs` - `HorsePng` | The renderer that draws a horse from its data and the local picture pack | Per-pixel work; far too slow in script |

Safeguards:

* The JSON code exists **twice**: the C# version and the original PowerShell version. The app tries C# first and falls back to PowerShell (which also gives exact error text for damaged files). The self-test checks that both produce **byte-identical** output on every sample file.
* The C# source is plain text in the same file, covered by the same ASCII check and the same self-test. Search for `Add-Type -TypeDefinition` (one place: `Import-NativeCode`) to see everything that gets compiled.
* It uses only .NET libraries that ship with Windows (`System.Windows.Forms`, `System.Drawing`). No packages, no downloads.

## Updates

**Help > Check for updates...** is the app's only network call, and it runs only when you click it:

1. One anonymous request to the project's GitHub "latest release" page (`api.github.com`), with no account, cookie or personal data.
2. If a newer version exists, the app shows the release notes and asks. On yes it downloads the release's `Hufschmied-Setup.ps1` **and** `Hufschmied-Setup.ps1.sha256`, from this project's own release address only (anything else is ignored), and compares the SHA-256. A mismatch throws the download away and changes nothing.
3. A small hidden PowerShell waits for the app window to close, runs the checked installer (the same file as a manual install), and the app restarts. Settings, horses and saves are never touched.

The updater refuses to start while another Hufschmied window is open (it would block the file swap), and if the install does not take, a dialog says so and the old version stays in place.

A portable copy (not installed with the Setup file) does not update itself; it offers to open the download page instead. Unsaved changes block the update until you save or discard them.

## Files in this repo

| File | Role |
|---|---|
| `Hufschmied.ps1` | The whole app (UI, editing, savestates, generator, renderer, self-test) |
| `Build-HorsePictures.ps1` | One-time picture setup: downloads AssetRipper, builds `HorsePngPack.hpk` on the user's PC |
| `install.ps1` / `Build-Dist.ps1` | Installer, and the script that builds the release (`dist\`: the self-contained `Hufschmied-Setup.ps1`, its `.sha256`, the zip) |
| `Start-Hufschmied.bat` | Portable start, no install |
| `tools/` | Developer-only helpers (offline renderer experiments, builder template) |
| `ENUMS.md`, `RESEARCH.md` | Notes about the game's data format |

## Safety nets in the code

* **Backup before every write**, with a history you can revert from.
* **Atomic writes** (write to a temp file, then replace), so a crash cannot leave half a file.
* **Refuses to save while the game runs**, because the game would overwrite the change.
* **Self-test** (`Hufschmied.ps1 -SelfTest`): a few hundred checks on a sample folder, including edit/save/reload round-trips and the checksum algorithm.
* **Unknown fields are preserved**, so a game update that adds data does not lose it.

## Making a release

1. Bump `$script:AppVersion` / `$script:AppReleased` in `Hufschmied.ps1`, add the changelog entry, run `Hufschmied.ps1 -SelfTest`.
2. Run `Build-Dist.ps1`. It writes `dist\Hufschmied-Setup.ps1`, `dist\Hufschmied-Setup.ps1.sha256` and the zip.
3. On GitHub create a release tagged `v<version>` (for example `v0.87`) and attach **`Hufschmied-Setup.ps1`** and **`Hufschmied-Setup.ps1.sha256`** (the updater looks for exactly these two names) plus the zip. The release text is what users see in the update prompt.
