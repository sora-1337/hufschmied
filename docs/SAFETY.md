# Is it safe to run? (60-second overview)

Hufschmied is a PowerShell script, and "run a random PowerShell thing" is a fair thing to be careful about. This page shows exactly what it does, what it never does, and how to check it yourself in a few minutes.

## TL;DR

| Question | Answer |
|---|---|
| Uploads your horses, saves or anything else | **No.** The app has no upload code at all. |
| Needs admin rights | **No.** Everything lives in your own user profile. |
| Phones home, telemetry, accounts, ads | **No.** |
| Downloads something | **Only when you ask:** AssetRipper (free, open source) for the optional horse pictures, from its official GitHub page, and a new version of Hufschmied itself if you click **Help > Check for updates** (checksum-verified, from this project's own release page). Nothing is ever checked or downloaded automatically. |
| Changes your game files | Only the horse/save files you edit and press Save on. A backup is made first. It refuses to save while the game is running. |
| Ships the game's artwork | **Never.** Pictures are built on *your* PC from *your* copy of the game and stay there. |

## What talks to the network?

```mermaid
flowchart LR
    subgraph PC["Your PC"]
        A["Hufschmied.ps1<br/>(the app, plain text)"]
        G[("Game folders<br/>Horses / Games")]
        B[("Backups<br/>next to your files")]
        S[("settings.json<br/>%APPDATA%\\Hufschmied")]
        P[("HorsePngPack.hpk<br/>your own pictures,<br/>never shared")]
        A <-->|read / write after backup| G
        A --> B
        A --> S
        A -->|reads| P
    end
    subgraph Once["Only when you click 'Set up horse pictures'"]
        R["Build-HorsePictures.ps1"]
        AR["AssetRipper<br/>(separate open-source program)"]
        R -->|starts, localhost only| AR
        AR -->|reads your game files| G
        R -->|writes| P
    end
    GH(("github.com/AssetRipper<br/>official release page"))
    R -. "1. download AssetRipper (~40 MB)" .-> GH
    A -. "only if you click 'Check for updates'" .-> UP(("github.com<br/>this project's releases"))
    A -. "nothing else leaves the PC" .-x NET(("Internet"))
```

* The **app** (`Hufschmied.ps1`) opens a connection **only when you click Help > Check for updates**: one anonymous request to this project's GitHub release page, and, if you accept an update, a download of the installer plus its checksum file (verified before anything runs). Nothing is sent about you or your files, and nothing is checked in the background or at start-up. Otherwise it only hands links to your browser (Help menu: project page, safety page, the community Discord) and the "Discord" quick-share button, which just opens the Discord app and puts the file on your clipboard.
* The **picture setup** (`Build-HorsePictures.ps1`) is a separate script that runs only after you confirm. It asks GitHub for the current AssetRipper release, downloads it, runs it locally and talks to it over `localhost`.
* The **installer** (`Hufschmied-Setup.ps1`) either unpacks what is inside the zip (offline) or, if you used the one-line install, downloads this repository from GitHub. Nothing else.

## Why a PowerShell script?

* **It works out of the box on any modern Windows.** Windows PowerShell 5.1 and the .NET windowing library (WinForms) are part of Windows 10 and 11. No installer, no runtime, no Python, no admin rights.
* **You can read it.** There is no compiled `.exe` to trust. The whole app is one text file. It is plain ASCII (no hidden or look-alike characters), which you can verify:

  ```powershell
  # prints 0 if the file is pure ASCII
  ([IO.File]::ReadAllBytes('Hufschmied.ps1') | Where-Object { $_ -gt 127 }).Count
  ```
* **A little C#, no DLLs on disk.** About 400 of the file's lines are C# helpers (fast JSON reading, the horse renderer, custom controls, window tricks). They are plain text in the same file and are compiled **in memory** by the C# compiler that ships with Windows each time the app starts, so there is no unsigned `.dll` for Windows SmartScreen or Smart App Control to flag. Everything that gets compiled sits in the `$script:NativeCs`, `$script:StudioCs` and `$script:HpCs` blocks; why each exists is in [ARCHITECTURE.md](ARCHITECTURE.md#why-a-little-c).
* **No signing certificate needed**, which also means no certificate to steal. The trade-off: Windows cannot show a "verified publisher". That is what this page and the open source are for.

## Check it yourself

1. **Read it.** Open `Hufschmied.ps1` in any editor. Search for `Invoke-WebRequest`, `Invoke-RestMethod`, `WebClient`, `Net.Sockets`, `Start-Process`, `iex`, `Invoke-Expression`, `FromBase64String`. In the app file the only network code is the `Invoke-UpdateCheck` function (the update check described above: `Invoke-RestMethod` for the release info, `Invoke-WebRequest` for the installer and its checksum, `Get-FileHash` to verify, then `Start-Process` to run the checked installer after the window closes). There is no `Invoke-Expression`. Other network code lives in `Build-HorsePictures.ps1` (AssetRipper download) and `install.ps1` (GitHub download for the one-line install).
2. **Watch it.** Run it with your firewall prompt on, or in Windows Sandbox. It should never ask to connect unless you click Check for updates.
3. **Compare.** The release zip is built from this repo with `Build-Dist.ps1`. Build it yourself and compare the files inside.

## Three ways to run it (pick the one you trust most)

| Way | What you do | Network | Leaves traces |
|---|---|---|---|
| **Portable (the calmest)** | Download the repo zip from GitHub (green *Code* button > *Download ZIP*), extract, double-click `Start-Hufschmied.bat`. | None | None except `%APPDATA%\Hufschmied\settings.json` |
| **Installer from the release zip** | Extract the release zip, double-click `Install-Hufschmied.bat`. | None (all files are inside) | Start Menu + Desktop shortcut, `%LOCALAPPDATA%\Hufschmied` |
| **One-liner** | Paste the install line from the README into PowerShell. | Downloads this repo from GitHub | Same as above |

**Is the `.bat` option less spooky?** Honestly: a `.bat` is just a small text file that starts the same PowerShell script, so the *code that runs is identical*. What it does buy you: it is two lines you can read at a glance (`Start-Hufschmied.bat`), it needs no install step, and it uses `-ExecutionPolicy Bypass` only for this one script. If you prefer, skip it and run `powershell -STA -File Hufschmied.ps1` yourself from a PowerShell window.

## What gets written where

| Where | What | When |
|---|---|---|
| Next to your horse / save files | Your edits, plus automatic backups and a history | When you press Save |
| `%APPDATA%\Hufschmied\settings.json` | Theme, language, remembered folders, "welcome seen" | When you change a setting |
| `%LOCALAPPDATA%\Hufschmied` | The installed app, and the picture pack if you built it | Install / picture setup |
| `%TEMP%` | AssetRipper's temporary export (about 2 GB), deleted when the setup finishes | Picture setup only |

Remove everything: run `Hufschmied-Setup.ps1 -Uninstall`, then delete `%APPDATA%\Hufschmied` if you also want the settings gone. Game files are never touched by removal.

## Found something?

Open an issue on the repo. For anything security related, please describe it without posting a working exploit publicly.
