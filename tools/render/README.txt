Developer tools used to reverse-engineer the horse portrait renderer and to build HorsePngPack.hpk.
They were written for the author's machine: replace the placeholders WORKDIR, GAME_EXPORT and PACK_DIR near the top of
each script (GAME_EXPORT = an AssetRipper export of your own game install). Not needed to use Hufschmied.
Order: scene.py/raster.py (rig + skinning) -> bake.py (adult: `bake.py 1000 baked.pkl`, foal: `bake.py 1000 baked_foal.pkl foalaff`) -> buildpack.py.
