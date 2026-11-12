# Raven map / pin textures

Flight overlays (`FP*.blp`), transport map (`TransportRoutes.blp`), and dock
pins (`boat.blp`, `zepp.blp`) for `RavenWorldMap.lua`.

## What Raven accepts

| Format | Result on Raven 1.14.2 |
|---|---|
| **BLP2 + DXT5 (BC3)** | Preferred. Same as Atlas CFM; loads and draws. |
| **TGA** | Works for small ElvUI media; large custom maps not preferred here. |
| **PNG** | Do **not** ship. `SetTexture` may accept the path, but decode fails → solid **neon green** (`#00FF00`) missing texture. |
| **BLP1** (palette / home-made) | Unreliable; often green. |
| Broken / tiny “BLP” stubs | Green squares on pins. |

`GetTexture()` returning a path is **not** proof the GPU decoded the file. Green
fill is the real signal.

## Rules for this folder

1. **Shipped files for the client: `.blp` (BLP2/DXT5).** Paths in Lua omit the
   extension (`…\Maps\FPAllianceEast`) so the client resolves `.blp`.
2. Keep **PNG as source only** in the repo if needed for rebuilds; do not leave
   competing `.png` / `.tga` next to the same basename on the client (they can
   win path resolve and show green again).
3. Overlays are **2048×2048** with art in the top-left **2004×1336**; Lua crops
   with `SetTexCoord(0, 2004/2048, 0, 1336/2048)`.
4. Pins: **64×64** BLP2, transparent background (not black-on-black).
5. Rebuild: `tools/files/png_to_blp2.py` (texconv → DDS DXT5 → BLP2 wrapper).
   PNG masters → run that script → copy `.blp` into this folder and the client.

## Symptom cheat-sheet

- Whole flight/ships overlay green → map BLP missing/bad format (was PNG).
- Green squares on docks → pin BLP missing/bad format.
- Ships look like zeppelins → wrong art in `boat.blp` (Atlas marker was a zepp),
  not a Lua faction bug.
