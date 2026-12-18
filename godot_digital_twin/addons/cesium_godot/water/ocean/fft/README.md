# fft (ocean wave generator)

FFT ocean-wave generation, vendored from [GodotOceanWaves](https://github.com/2Retr0/GodotOceanWaves) by Ethan Truong
(2Retr0), MIT licence (see `LICENSE`), commit `a171446` (2024-09-27).

Taken: the GPU wave generator only (`wave_generator.gd`, `wave_cascade_parameters.gd`, `render_context.gd` and the
compute shaders in `shaders/`). It computes, per cascade, a displacement map and a normal map (slope + foam) in
`Texture2DArray`s with a TMA/JONSWAP directional spectrum and an inverse FFT, on the main RenderingDevice
(Forward+ / Mobile renderers).

Changes from upstream:
- `wave_generator.gd`: the compute shaders are loaded from `shaders/` next to the script.
- `render_context.gd`: push constants are no longer padded to 16 bytes (Godot 4.5+ requires the exact size).
- `shaders/spectrum_compute.glsl`, `wave_cascade_parameters.gd`, `wave_generator.gd`: each cascade carries only the
  wavenumbers in [`band_min`, `band_max`) (Ocean splits the spectrum between its cascades), so overlapping cascades do
  not add the same waves twice; and the amplitude is sqrt(S dk / 4) per component, so the height's variance is the
  spectrum's (upstream sqrt(2 S dk), 2.8 times the height): the surface's height is right when it is displaced
  (significant wave height ~2.7 m at 12 m/s, 150 km fetch; JONSWAP gives 2.4 m).
- `shaders/spectrum_modulate.glsl`: `spectrum` is not `readonly`, since its descriptor set is shared with `spectrum_compute`,
  which writes it (Godot 4.5+ rejects the mismatch).

Not taken: the demo scene, its water surface shader and clipmap meshes, sea spray, imgui. The sea is drawn on the
tileset's sea tiles by `../ocean.gd` with its own shader (`../ocean.gdshader`).
