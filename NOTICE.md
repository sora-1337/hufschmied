# Notices: third parties, the game, and what is never shipped

Hufschmied's own code is under the [MIT License](LICENSE).

## The game

*Horses of Hoofprint Bay* and everything in it (artwork, textures, sprites, names, trait texts) belong to its developer and publisher. Hufschmied is an unofficial fan tool. It is not affiliated with, endorsed by, or sponsored by them.

**This repository and its releases never contain the game's artwork or any picture data extracted from it.** In particular:

* `HorsePngPack.hpk` (the local picture pack) is built **on the user's own PC from the user's own copy of the game**, is listed in `.gitignore`, and must never be committed, uploaded, attached to a release or shared.
* Horse pictures that Hufschmied draws from that pack are for the user's own use. Exported horse files and shared images should be treated like screenshots of the game.
* The data notes (`ENUMS.md`, `RESEARCH.md`) describe the file format and name game identifiers only as far as needed for interoperability. No artwork.

If the rights holder asks for anything to be changed or removed, please open an issue and it will be handled promptly.

## AssetRipper

The optional picture setup uses [AssetRipper](https://github.com/AssetRipper/AssetRipper), licensed GPL-3.0.

* Hufschmied does **not** include, modify, link against or redistribute AssetRipper. On request of the user, the picture setup downloads the unmodified official release from its GitHub page and runs it as a separate program on the user's PC, talking to it over a local web port.
* Because nothing of AssetRipper is distributed with Hufschmied, its licence places no obligations on Hufschmied's own code. Users get AssetRipper directly from its authors under its own licence.
* Please support the project: star it, report bugs there (not here) when the export itself fails.

## Before you publish (checklist for the maintainer)

- [ ] `dist/` and `*.hpk` stay ignored (`.gitignore` already does this).
- [ ] No PNG/texture files from the game anywhere in the repo or its history (`git log --all --stat -- '*.png' '*.hpk'`).
- [ ] Review `tools/render/mane_points.json`: it is hand-derived geometry. Keep it only if it contains numbers you measured, not game data copied verbatim.
- [ ] Keep the wording "unofficial fan tool" in the README.

This file is a good-faith description, not legal advice. If you plan to distribute widely or commercially, ask a lawyer.
