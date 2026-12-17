# Questions and answers

**What are the green and purple modes?**
Green is *Ferry mode*: single horse files in your Horses folder. Purple is *Savestate mode*: a whole ranch save. Switch under View, or Ctrl+1 / Ctrl+2. The first-start guide explains it too (Help > Welcome guide).

**Will this ruin my save?**
Hufschmied makes a backup before every write and keeps a history you can revert. Still, try a risky edit on a copy of the slot first.

**Does it upload my horses or saves?**
No. See [SAFETY.md](SAFETY.md).

**How do I update?**
Help > Check for updates. It looks at the project's GitHub release page (only when you click), shows what is new, and on yes downloads, checks (SHA-256) and installs the new version, then restarts. Your settings, horses and saves stay as they are. A portable copy opens the download page instead.

**Is it just PowerShell?**
PowerShell plus a few hundred lines of C# inside the same file (fast JSON, the horse renderer, custom controls). The C# is compiled in memory when the app starts; no `.dll` is written. Details: [ARCHITECTURE.md](ARCHITECTURE.md).

**Where can I talk to other players?**
Help > Horses of Hoofprint Bay Discord opens the community invite.

**Why does it need to "set up horse pictures"?**
The game's artwork is the studio's property, so it cannot be included. The setup builds a small picture pack on your own PC from your own copy of the game, using the free open-source AssetRipper. The pack never leaves your PC. Without it Hufschmied still works; only the horse pictures are missing.

**Where does it look for my folders?**
It finds the game's default folder under `AppData\LocalLow`. If yours is elsewhere: Settings > Folders. The choice is remembered.

**Windows says the file is blocked / SmartScreen warns me.**
Unsigned scripts from the internet get that. Right-click the zip > Properties > Unblock, extract again, or read the script first ([SAFETY.md](SAFETY.md)).

**Can I use it on a PC without admin rights?**
Yes, nothing needs admin.

**Why did the game overwrite my change?**
It was running. Close the game first, edit, save, then start it.

**Screenshots?**
In the [README](../README.md#what-it-looks-like); the files are in `docs/screenshots/`.
