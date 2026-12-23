# Hufschmied - reverse-engineering findings (Horses of Hoofprint Bay)

Game export: `tools/ext/ripped/ExportedProject` (AssetRipper 2.0.0, headless). Read-only use of the game.

## Palette (implemented in Hufschmied.ps1)
- `Utils.GetColorFromGradients(gradients, hue, bright)`: rows = gradients, row position = bright*(n-1) (linear blend of two rows), then evaluate that gradient at `hue`.
- Standard palettes: ValueLibrary huesAndBrighnesses / special / rainbow (6 gradients each, HorseCreator.unity).
- Custom palette: save `saveGameSettings.customHorseHuesAndBrighnesses` + `useCustomHorseColors`.

## PNG generation (prototype in tools/render, NOT yet ported to the app)
Pipeline: game SnapshotCapture films the DisplayHorse (adult) / DisplayFoal rig, 800x600, ortho 1.6.
Prototype = skinned-sprite rasteriser (raster.py, bake.py) + shader emulation (hrender.py); compare with cmp.py.

Measured against 18 adult sample horses: silhouette IoU = 1.0; plain coats mean abs error ~2-3 RGB levels.

Fitted shader rules (u,v = sprite texture coords):
- Body / leg colour sprites: BodyCol * colorBase.rgb/0.502.
- Black points: t = (1 - smoothstep(0.27, 0.395, v)) * (0.5 + 0.5*smoothstep(0.40, 0.77, bodyBrightness)); colour = lerp(BodyCol, ManeCol, t).
- Mane / tail / maneFront: ManeCol * tex.rgb / 0.502.
- Hooves: light (187,157,122) if that leg has a white (legWhites > 0) else dark (72,69,67).
  baked item 3 -> legWhites.x, 9 -> y, 4 -> z, 10 -> w.
- Muzzle: fixed nose grey (64,63,63) * colorBase shade (alpha of colorBase blends the nose).
- Leg whites (white = 250,234,226): white where legWhites.tex[ch] > 1 - strength.
  FrontLegBehindColor ch2/x, BackLegBehindColor ch1/z, BodyColor ch2/y and ch1/w.
- Head markings: white where headMarkings.tex[c] > 1 - headMarkings[c] (c = x,y,z), body sprite.
- Tobiano: tobiano_subtractive tex channels r,g,b; coloured patch where ANY channel > strength[c];
  white everywhere else (accuracy 0.95-0.98).

Further fitted rules (second pass):
- Black points strength: t = (1 - smoothstep(0.27, 0.395, v)) * (1 - 0.5*smoothstep(-0.03, 0.12, maneBrightness - bodyBrightness)).
  i.e. legs fade fully to ManeCol when the mane is darker than the body, only halfway when it is brighter.
- Pattern edges (measured against game pictures): nothing shows below `thr = 1 - value`, then each layer fades in over its own width w, `smoothstep(thr, thr+w, mask)`. Widths: leg whites 0.02, head markings 0.1, blanket and blanket spots 0.07, leopard dots 0.22, roan wash 0.3.
- Roan (body+leg colour sprites): mix toward white (250,234,226) by 0.31 * wash, wash from roan.tex ch1 and roan.y. Fine flecks (ch0, roan.x) are holes cut out of the wash; without wash they show nothing.
- Appaloosa: white = max(blanket (ch1, y), dots (ch2, z)) * (1 - spots (ch0, x)). Blanket spots cut holes through both; they do not touch leg whites or head markings.
- Not drawn yet: the appaloosa hoof stripes (the game stripes the hooves from the blanket channel).
- Tobiano on the mane (SpriteMane only; tail/maneFront are not affected): mane_areas.png blue channel is a discrete
  area id = round(b / 0.1235) = 1..8 along the mane. Each area is cream-white when the tobiano rule
  (any mask_c > strength_c => patch) is NOT met at one fixed body UV point. The 8 points are in tools/render/mane_points.json.
  (They were fitted from only three tobiano horses - Zabu, Jimmy, Ruben - so they are consistent with the data but not proven.)
- Tobiano edge must be anchored at the threshold (smoothstep(s, s+0.01, mask)), otherwise strength 0 gives half-white.

Foals:
- The foal PNG is NOT the foal rig. It is the ADULT rig (DisplayHorse) scaled by (0.75, 0.9) about the rig root
  pixel (376.94, 309): x' = 0.75x + 94.234, y' = 0.9y + 30.9. The tail is further shortened: about (583,171) x*0.95, y*0.6.
  Silhouette IoU 0.992 on 21 sample foals. bake.py 1000 baked_foal.pkl foalaff produces it.
- Foal rule: age <= 12 (all 21 foal samples; one adult sample, Cutton age 12, contradicts - probably an older snapshot).

Results vs the real sample PNGs (palette colour unknown for other saves, so patterned horses made with a foreign
custom palette show large error that is not a shader error):
- adults: 18 horses, mean abs error 5.5 RGB levels (plain coats 2-3), silhouette IoU 1.0
- foals: 21 horses, median 5.7 (plain coats 3-6), silhouette IoU 0.992

Not fitted: rough fur, dirt arrays, hoof dirt (all game-state decoration, absent in the samples), ch2 of the tobiano/headMarkings
textures, the exact mane tobiano sample points.

Port plan: fixed geometry => precompute per pixel per draw item (u,v-derived channels) into an optional
art pack built from the user's own game install (do not ship game art), evaluate in C# via Add-Type.
