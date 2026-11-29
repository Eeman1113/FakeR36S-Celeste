# FNA3D texture shrinking

`0001-shrink-big-textures.patch` is applied to FNA3D 21.03 by `build.sh`.

## Why

The first runs on the device got through `GFX LOAD` and were then OOM-killed. The memory
log showed swap almost unused: Celeste's textures live in GPU memory, and on Lima (the
Mali-400 driver) that is ordinary RAM that cannot be swapped out. At the main menu Celeste
keeps roughly 550 MB of RGBA atlases resident:

| Loaded by | Atlases | Size |
|---|---|---|
| `GFX.Load` | Gameplay 64, Gui 64, Portraits 186, Opening, Misc, ColorGrading | ~320 MB |
| `MTN.Load` | FileSelect 32, Journal 32, Mountain 155, Checkpoints 11 | ~230 MB |

## What

A texture of at least `FNA3D_SHRINK_MIN_PIXELS` pixels is stored on the GPU at
1/`FNA3D_SHRINK_FACTOR` of its width and height (the port uses 3), box-filtered on upload.
The game still sees the original size, and sprites are addressed in normalized coordinates,
so everything is drawn in the same place at the same size from a ninth of the memory. These
are 1080p art (UI, portraits, cutscenes) and a 640x480 screen shows 1080p at exactly a
third, so the stored copy is the size it ends up on screen anyway. Checked on a 1920x1080
cutscene: shrunk by 3 it is indistinguishable from the original scaled to the screen.

`FNA3D_SHRINK_GENTLE` lists textures shrunk by only 2: the main menu mountain's terrain,
buildings, sky, fog and moon, which wrap a 3D model the camera moves in on, so they can be
magnified on screen.

The exception is pixel art drawn 1:1, which must stay sharp: Celeste's `Gameplay` atlas.
It has the same 4096x4096 size as `Gui`, so it is recognised by its pixels instead:
`FNA3D_SHRINK_KEEP` lists FNV-1a 64 hashes of the first 64 KB of a texture's first upload.
`Gameplay0.data` from Celeste 1.4.0.0 decodes to `c15088fd8d3dd588`.

Since the pixels decide, a candidate texture gets no storage until its first upload. A
first upload that is not the whole texture keeps full size. Reading a shrunk texture back
(Celeste does this to premultiply PNGs) returns it scaled back up to the expected size.

`FNA3D_SHRINK_LOG=1` logs one line per decision, with the hash, to the port's log.

Expected result: the ~550 MB above becomes roughly 140 MB (Gameplay 64 MB at full size, the mountain at a quarter, everything else at a ninth).
