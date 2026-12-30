# Godot Digital Twin

A Godot 4.7 GDExtension and addon for building digital twins of real places: streaming large georeferenced terrain, buildings and vegetation from tilesets on disk or on a web server, placed on the real globe with double-precision coordinates, under a physically based sky with the real sun, moon, stars and volumetric clouds for any date, time and place.

## What it does

- **Local geospatial tilesets.** Loads `tileset.json` tilesets (CDB exports, photogrammetry, city models) from `res://`, `user://` or any path on disk, with level-of-detail selection, worker-thread loading, vertex colours and per-feature metadata.
- **Globe-accurate placement.** A georeference keeps the world origin at the camera, so content stays precise anywhere on Earth.
- **GeoCamera.** A fly camera that stores its position as latitude / longitude / height.
- **Multi-view.** Any number of `GeoViewCamera`s, each in its own viewport, at different places and angles, with symmetric or off-axis frustums (display channels). Tiles are selected for all of them together.
- **Atmosphere.** Physically based sky, haze over distant terrain, sunsets, twilight and moonlit nights, with automatic exposure.
- **Celestial clock.** Real sun and moon positions (including the moon phase) and ~9000 real stars for any date and time.
- **Volumetric clouds.** Up to three cloud layers (cumulus, stratocumulus, stratus; FEW to OVC) and a cirrus sheet, lit by the sun, moon and sky, drifting with the wind, casting shadows on the ground.
- **Visibility and fog.** Meteorological visibility (haze) and a ground fog layer with base and top, in the sky, the aerial perspective and the clouds alike.
- **Night lights.** Street lamps of the tiler's furniture layer glow and light the street near the camera, building windows light up by the local time of day, the city's light glows on the fog and clouds.
- **Ocean.** FFT wind waves and whitecaps on the sea, surf on the beaches, sea state from the wind.
- **Weather.** Rain, hail and snow particles around every camera, driven by the Atmosphere's Weather group. The ground gets wet, with puddles, or white, and dries or thaws again. Places can have a weather of their own: a storm over one town, seen from outside.
- **Airport lights.** Light materials glow (KHR_materials_emissive_strength) and each lamp gets a sprite that keeps
  its size and brightness with distance, so runway rows stay visible as points.
- **Ray queries.** `Cesium3DTileset.raycast()` against the tiles shown, without physics (BVH built on the load worker).
- **Physics.** Tiles can also get collision shapes for Godot physics and character interaction.

## Supported Platforms
Windows and Linux (x86_64).

## Prerequisites

- **Godot 4.7+** (the extension is built against the Godot 4.7 API)
- **Forward+ or Mobile renderer** (the atmosphere and clouds use compute shaders)
- **C++ 20** compiler
  - **Windows:** Visual Studio 2022 or 2026 with the "Desktop development with C++" workload, Windows 10/11 64-bit
  - **Linux:** GCC/Clang, x86_64
- **Python 3.8+**
- **Git**
- **SCons, CMake and pkgconf.** The simplest way to get matching versions is a local virtual environment:
  ```bash
  python -m venv .venv
  .venv/Scripts/pip install scons cmake ninja pkgconf    # Windows
  .venv/bin/pip install scons cmake ninja pkgconf        # Linux
  ```
  CMake 4.2+ is required to build with Visual Studio 2026. `pkgconf` works around vcpkg trying to download `pkg-config` from MSYS2 mirrors that no longer host it.

## Building

### 1. Clone the repository
```bash
git clone https://github.com/Sanmopre/godot_twin.git
cd godot_twin
```

### 2. Build
Run SCons from the virtual environment. The first build clones godot-cpp and the native geospatial library and builds it together with all of its vcpkg dependencies, which takes a while. Later builds skip that step automatically; pass `buildCesium=yes` to force a rebuild.

```bash
# Debug build (used by the editor and by debug exports)
.venv/Scripts/scons arch=x86_64 target=template_debug
# Release build (used by release exports)
.venv/Scripts/scons arch=x86_64 target=template_release production=yes
```

Build flags:

* `target=template_debug|template_release`: which Godot build the library is for. Build both if you export release builds.
* `api_version=4.7`: the Godot API to compile against (default `4.7`). The library loads in that version and newer.
* `buildCesium=yes|no`: force or skip the native library build (default: build only if it is missing).
* `precision=double`: double precision build (see below).
* `compiledb=yes`: generate a `compile_commands.json` for your IDE.

**The binaries are written to `godot_digital_twin/addons/cesium_godot/lib/`.**

### 3. Run the test project
`test_project/` is a ready-to-run Godot 4.7 project:

```bash
cd test_project
python link_addon.py      # links ../godot_digital_twin/addons/cesium_godot into the project (once)
godot --path .            # or open test_project/project.godot in the editor
# Headless smoke test (exit code 0 = tiles loaded and visible):
godot --headless --path . --script res://tests/smoke_local_tileset.gd
godot --headless --path . --script res://tests/test_multiview.gd   # multi-view cameras
godot --headless --path . --script res://tests/test_shadow_shapes.gd # merged, simplified shadow casters
godot --headless --path . --script res://tests/test_lod_fade.gd    # soft changes between levels of detail
godot --path . --audio-driver Dummy --resolution 64x64 --script res://tests/test_bounced_light.gd    # bounced light (needs a window)
godot --headless --path . --script res://tests/test_night_lamps.gd  # street lamps at night
godot --headless --path . --script res://tests/test_night_windows.gd  # lit windows of facade pictures, not of dark bricks
godot --headless --path . --script res://tests/test_flood_lights.gd  # floodlights of an apron
godot --headless --path . --script res://tests/test_packed_pieces.gd  # pieces shared by tiles, in packed files
godot --headless --path . --script res://tests/test_tile_buildings.gd  # which building a ray hits, damaged buildings
godot --headless --path . --script res://tests/test_tileset_changes.gd  # change of address, freed tilesets, rays against every triangle
godot --headless --path . --script res://tests/test_globe_maths.gd  # latitude, longitude and height, also at the poles
godot --headless --path . --script res://tests/test_shadow_stand_in.gd  # simple trees cast the shadows of detailed ones
godot --path . --audio-driver Dummy --resolution 320x320 --script res://tests/test_plant_wind.gd    # trees and crops in the wind
godot --path . --audio-driver Dummy --resolution 480x480 --script res://tests/test_surface_shader.gd  # (also with "-- 0/1 msaa") the tiles' shader draws like Godot's: run it after a new Godot version
godot --headless --path . --script res://tests/test_eye_adaptation.gd  # brightness does not flicker with slow frames
godot --path . res://scenes/multiview_demo.tscn                     # multi-view demo
```

See [`test_project/README.md`](test_project/README.md) for details.

### Double precision builds
For the most accurate placement far from the origin:

* Add `precision=double` to the build flags
* Build Godot from [source](https://github.com/godotengine/godot) with `scons platform=windows arch=x64 precision=double`
* Point the `.gdextension` file in the addon at your double precision library

## Using it in your own project

1. Create a Godot 4.7+ project with the **Forward+** renderer.
2. Copy `godot_digital_twin/addons/` into the project root:
   ```
   my_project/
   ├── addons/
   │   └── cesium_godot/
   │       ├── atmosphere/
   │       ├── buildings/
   │       ├── clouds/
   │       ├── lib/
   │       ├── resources/
   │       ├── scripts/
   │       ├── water/
   │       └── GodotDigitalTwin.gdextension
   └── project.godot
   ```
3. Build a scene as in [Scene setup](#scene-setup) below.

## Loading a tileset

Add a `CesiumGeoreference` with a `Cesium3DTileset` child, and point the tileset's **Url** at a `tileset.json`:

| Url | Notes |
|---|---|
| `res://tilesets/my_city/tileset.json` | Shipped with the project; also works in exported games (read from the `.pck`) |
| `user://my_city/tileset.json` | Downloaded or generated at runtime |
| `C:/data/my_city/tileset.json`, `/home/me/my_city/tileset.json` | Absolute paths |
| `file:///C:/data/my_city/tileset.json` | `file://` URLs |
| `https://tiles.example.org/my_city/tileset.json` | From a web server, `http://` or `https://`: see below |

Relative URIs inside the tileset are resolved against the `tileset.json` location. See [`test_project/`](test_project/README.md) for a working example.

A new `url` can be set at any time, also while tiles load: the old tiles go and the new tileset loads with the same settings. An empty one only unloads.

### Tiles that come and go

Code that works on the tiles does not have to search the scene for them:

| `Cesium3DTileset` | |
|---|---|
| `tile_shown(tile)`, `tile_hidden(tile)` | Signals: a `Cesium3DTile` came into view or left it. The same tile can come back |
| `get_shown_tiles()` | The tiles in view now |
| `get_tiles_revision()` | A number that changes with every tile that comes or goes: ask again (a ray, a height) only when it did |
| `Cesium3DTile.get_drawn_nodes()` | The meshes and instance batches a tile draws |

`TileNodes.follow(self, tileset, callable)` calls back with every drawn node, those already there included, also of the tilesets that
stand in for damaged buildings.

Tiles out of view stay in memory for when they come back, up to `maximum_cached_megabytes` of glTF data; a picture that tiles share
counts once. `get_memory_stats()` says how much there is.

To add something to the tiles' own materials, use **TileMaterials** (`atmosphere/tile_materials.gd`):
every user gives lines of shader code, and it joins those of all of them in one shader per kind of material
(`atmosphere/surface_shader.gd`, written to draw exactly like Godot's `StandardMaterial3D`; `test_surface_shader.gd` compares them).

`CesiumGeoreference.lla_to_ecef(latitude, longitude, height)` and `ecef_to_lla(x, y, z)` convert coordinates in 64 bits (degrees, metres
above the ellipsoid), without a node: they are static.

### From a web server

Any server that gives out files will do (nginx, object storage, or `python -m http.server` in the tileset's folder). What was downloaded is kept on disk:

| Property | Default | Meaning |
|---|---|---|
| `disk_cache_path` | `user://tile_cache` | Folder of the cache; tilesets can share one. Empty = nothing is kept |
| `disk_cache_megabytes` | 10240 | Its largest size; the tiles not used for longest go first. 0 = nothing is kept |
| `disk_cache_check_hours` | 24 | Tiles younger than this are used without asking the server. 0 = always ask |

Set them before the tileset loads. At every load the server is asked whether the root `tileset.json` changed (`ETag` or `Last-Modified`); if it did, every tile is checked again when it is needed. Without the server, the tiles on disk are used whatever their age, and requests for others are repeated for five minutes: cesium-native does not load a failed tile again. `get_stream_stats()` counts requests, bytes, cache hits, retries and failures.

`https://name:password@host/...` logs in with basic authentication. A tileset from the web cannot load files of this computer.

Instanced content (`EXT_mesh_gpu_instancing`, e.g. trees) is drawn with one shared mesh per model and a `MultiMeshInstance3D` per square cell of each tile. `instancing_mode` switches back to baking every instance into the tile mesh (`Flatten`), and `instancing_cell_size` sets the cell size (0 = one cell per model and tile). To restyle instanced content from a `set_for_each_tile_func` callback, use `tile.get_instanced_batches()`: a `material_override` on the tile does not reach it.

**Shadow shapes and coarser levels** (`shadow_shapes`, `instance_levels`, both on). The sun's shadow map draws every caster in up to four cascades, so detailed streets spend most of their triangles there. With `shadow_shapes`, the load worker merges the opaque casters of each tile and of each instanced model into at most two surfaces (single- and double-sided) with positions only, simplified by at most 3 cm, less than a texel of the sharpest cascade, and with coarser levels (Godot's mesh LODs) that are used where they are off by less than about a pixel. They are only in the shadow maps; the drawn surfaces then cast nothing. Cut-out materials (leaves) keep their triangles and picture. With `instance_levels`, detailed opaque surfaces of instanced models get coarser levels too, used where they are off by less than half a pixel. Rays, collision and features know nothing of either. Set them before the tileset loads (`test_project/tests/test_shadow_shapes.gd`).

`lod_fade_seconds` makes the change between levels of detail soft: the new tiles appear pixel by pixel over the old ones, which then disappear the same way, so there is never a hole. It is 0 (off) by default; 0.3 to 0.5 works well. Tiles that enter or leave the view switch at once, and so do water and the light sprites, whose materials are shaders of their own. Set it before the tileset loads. `get_frame_stats()` has the number of tiles on the way in `tiles_fading`.

Materials use the glTF base colour, normal, metallic-roughness, occlusion and emissive textures, all sampled with the first UV set. Surfaces with a normal map that come without tangents get them while loading. KTX2 textures stay compressed in video memory in a format the GPU has (BC7, BC1/BC3, ETC2 or ASTC), and tiles that refer to the same image file share one texture, also while they load. A material with `extras.ray_only = true` is never drawn but takes part in `raycast()`: a simple stand-in for instanced detail, which has no ray data of its own. A material with `extras.shadow_only = true` is only drawn into the shadow maps, with its picture cutting out the shadow; surfaces with `extras.shadow_stand_in = true` leave their shadow to it. In the file it is fully transparent (alpha 0, `BLEND`), so other viewers show nothing.

Surfaces whose glTF material has `extras.water = true` (the water layer) take the tileset's **`water_material`** instead of the glTF material. The addon ships `addons/cesium_godot/water/realistic_water_material.tres`: smallcableboi's [realistic water shader](https://godotshaders.com/shader/realistic-water-with-traced-and-simple-reflection-and-refraction-v2/) (CC0), with screen-space reflection and refraction, adapted to the tile UVs (metres east/north) and to the river flow in `UV2`. The shore foam (`edge_effect`) is off.

How much of the bed is hidden comes with the tiles: the alpha of `COLOR_0` at each vertex (0 = the bed shows, 1 = unknown depth). Where it is below 1, the bed shows through the shallows and the colour deepens with the water; `turbidity` (how murky), `shallow_colour`, `deep_colour`, `river_colour` and `river_absorption` tune it, and from `depth_far` metres away the reading of the depth picture is replaced by the alpha alone. Where it is 1, or the tiles have no `COLOR_0`, the colour comes from `water_colour` / `water_colour_mix`, as in older tilesets. A flow in `UV2` longer than 1 is falling water: the part over 1 (up to 1) is how much of it is white with foam.

## Sky, sun, moon and stars (atmosphere)

The addon includes a physically based atmosphere in `addons/cesium_godot/atmosphere/`:
- the sky (Hillaire 2020): blue by day, sunsets, twilight, and a moonlit sky at night;
- haze over distant terrain (aerial perspective);
- the real sun and moon positions for any date, time and place, including the moon's phase;
- about 9000 real stars (Yale Bright Star Catalogue);
- automatic exposure, so day, twilight and night all look right.

### Requirements

- **Forward+ or Mobile renderer.** The sky uses compute shaders. With the Compatibility renderer, or `--headless`, the `Atmosphere` node turns itself off and the scene keeps its normal sky.
- **The camera stays at the engine origin, and the georeference origin follows it.** All the sky maths assumes that the camera is at `(0, 0, 0)` and that +Y is "up" at the camera. The addon's **`GeoCamera`** does this for you:
  - add a `Camera3D`, attach `addons/cesium_godot/scripts/camera_controllers/geo_camera.gd` (or add a **GeoCamera** node), and set its **Georeference**;
  - keep the `CesiumGeoreference`'s **Frame Type** on *Local Horizontal (East-Up-South)*, the default.

### GeoCamera

`GeoCamera` keeps its position as latitude / longitude / height (64-bit floats). The camera node itself never moves: moving it moves the georeference origin, so tiles near the camera always have small, precise coordinates. Every frame it also passes the camera to the tilesets.

| Export | Default | Meaning |
|---|---|---|
| `georeference` | | The `CesiumGeoreference` to move (required) |
| `tilesets` | empty | Tilesets to update; empty = every `Cesium3DTileset` under the georeference |
| `latitude`, `longitude`, `height` | 43.263, -2.935, 1500 | Start position (degrees, metres above the WGS84 ellipsoid) |
| `heading`, `pitch` | 0, -35 | Degrees clockwise from north; degrees, negative looks down |
| `fly_controls` | on | Right mouse + mouse = look, WASD = move, Q/E = down/up, Shift = faster, wheel = zoom, middle click = reset zoom, Ctrl + wheel = speed |
| `min_fly_speed` | 3 | Fly speed (m/s) near the ground; above that, 0.8 × the height above the terrain per second |
| `terrain_floor`, `terrain_clearance` | on, 2 | With `fly_controls`: the camera stays this many metres above the tilesets' surface (needs `build_ray_data` or `create_physics_meshes`; water and other objects are not checked) |
| `time_keys` | on | With a `CelestialClock`: PgUp/PgDn = ±1 hour, Home = time-lapse on/off |
| `fallback_sun_light` | | Without `CelestialLights`: this light is kept at a fixed south-west, 50° sun |
| `wheel_zoom` | on | The wheel narrows the field of view (off = the wheel changes the speed) |
| `base_fov`, `max_zoom`, `zoom_step` | camera `fov`, 50, 1.2 | Field of view at zoom 1; largest magnification; magnification per wheel notch |
| `zoom_smoothing` | 12 | How fast the view reaches the wheel's zoom (1/s); 0 = at once |
| `zoom_scales_look` | on | Mouse look turns slower when zoomed in |
| `zoom_shadows` | on | The sun's shadow range is multiplied by the zoom while the camera is current (capped at `far`) |

From code:

```gdscript
camera.set_lla(43.263, -2.935, 1500.0)  # jump somewhere
camera.set_view(90.0, -10.0)            # heading, pitch
camera.move_local(Vector3(0, 0, 100))   # metres: x right, y up, z forward
var enu := camera.get_enu_basis()       # [east, north, up] in engine space
camera.set_zoom(8.0)                    # magnification (smoothed; set_zoom(8.0, true) = at once)
```

**Zoom and detail.** Tiles are chosen by their error in pixels, computed from each camera's own projection, so a zoomed-in view loads the detail the same region would get from close by (and fewer tiles outside the narrow view). Other distance-based effects follow the zoom too: the shadow range (`zoom_shadows`), the size, brightness and fade-out of the airport light sprites (`reference_fov` in their shader, 75°), Godot's mesh LOD (built in), and the ocean's wave detail (by pixel size).

Turn `fly_controls` off to drive it entirely from your own code. Its `moved` signal fires when the position changes. Near/far default to 1 m / 3000 km.

### Multi-view: GeoViewCamera

`GeoViewCamera` (`scripts/camera_controllers/geo_view_camera.gd`) is a camera for extra viewports: put each one in a `SubViewport` (it shares the main `World3D`) and show it with a `SubViewportContainer` or a `ViewportTexture`. Add as many as you need.

- **Placement.** Either geodetic (`latitude`, `longitude`, `height`, `heading`, `pitch`, `roll`), or attached: set `anchor` to a `GeoCamera`, another `GeoViewCamera` or any `Node3D` (a vehicle), and `anchor_offset` (metres: x right, y up, z forward) and `heading` / `pitch` / `roll` become relative to it. Display channels of one eyepoint are attached cameras with different headings or frustums.
- **Frustum.** `SYMMETRIC` uses the camera's own `fov` / `keep_aspect`. `ASYMMETRIC` takes `left_angle`, `right_angle`, `bottom_angle` and `top_angle` (degrees from the view axis, negative for an edge on the other side of it), or `set_frustum_angles()`. Size the viewport with `get_frustum_aspect()` to honour all four angles.
- **Floating origin.** There is one origin per scene. A `GeoCamera` drives it if there is one; otherwise set `drive_origin` on one geodetic `GeoViewCamera`, or keep the georeference origin fixed. Other cameras are placed relative to it in double precision: keep them within a few tens of kilometres of it.
- **Tiles.** A `GeoViews` node (added automatically) updates each tileset once per frame with every camera that renders (current camera of an updating viewport, `select_tiles` on), through `Cesium3DTileset.update_tileset_views(cameras)`.
- **Atmosphere.** Haze and volumetric clouds are computed per camera (the clouds keep their temporal history per viewport). The sky dome and the exposure are computed at the origin.

```gdscript
var cam := GeoViewCamera.new()
cam.anchor = $GeoCamera                          # follow the main eyepoint
cam.set_frustum_angles(60.0, -20.0, 15.0, 15.0)  # left channel: -60..-20 degrees
var viewport := SubViewport.new()
viewport.size = Vector2i(roundi(300 * cam.get_frustum_aspect()), 300)
viewport.add_child(cam)
$Views.add_child(viewport)                       # e.g. inside a SubViewportContainer
```

Each extra viewport is a full render (shadows, haze, clouds), so the cost grows with the number and size of the views. `test_project/scenes/multiview_demo.tscn` shows three channels and a fixed camera.

Writing your own camera instead? It must do what `GeoCamera` does every frame:

```gdscript
georeference.set_origin_lla(latitude, longitude, height)  # move the origin, not the camera
camera.global_position = Vector3.ZERO                     # only rotate the camera
tileset.update_tileset_views([camera])                    # once per frame, all cameras
```

### Scene setup

```
Main (Node3D)
├─ WorldEnvironment          any Environment; the Atmosphere replaces its sky at runtime
├─ Sun   (DirectionalLight3D)
├─ Moon  (DirectionalLight3D)  Sky Mode = Light Only (the sky draws its own moon disk)
├─ CelestialClock            the simulated date/time (UTC)
├─ CesiumGeoreference        Frame Type = Local Horizontal
│  └─ Cesium3DTileset
├─ CelestialLights           clock, georeference, sun_light, moon_light, atmosphere
├─ Atmosphere                celestial_lights, world_environment (parameters optional)
└─ GeoCamera                 georeference (keeps the origin at the camera, see above)
```

1. Add the nodes above.
2. Assign the exports on **CelestialLights** (`clock`, `georeference`, `sun_light`, `moon_light`, `atmosphere`) and on **Atmosphere** (`celestial_lights`, `world_environment`).
   - Some of these are also found automatically through node groups, but that depends on the order in which the nodes become ready, so assign them explicitly.
   - `Atmosphere.parameters` can stay empty: an `AtmosphereParameters` resource with Earth's defaults is created.
3. Set the time on **CelestialClock**:
   - `start_utc`, e.g. `2026-06-21T19:30:00`; empty = the computer's clock;
   - `time_scale`: 1 = real time, 3600 = one hour per second;
   - `paused`.
   - From code: `clock.set_utc("2026-06-21T19:30:00")`, `clock.add_hours(1.0)`.
   - With `read_command_line` on, `-- --time=... --time-scale=...` on the command line overrides them.
4. On the **WorldEnvironment**, a tonemapper of **AgX** is recommended: it handles the bright sun, sky and twilight glow best. Filmic clips the twilight glow to white.
5. If your tiles use `KHR_materials_unlit` (CDB and many photogrammetry exports), turn on `ignore_khr_materials_unlit` and `generate_missing_normals_smooth` on the `Cesium3DTileset`. Unlit tiles ignore the sun, so they would stay bright at night.

At runtime the `Atmosphere` node:
- replaces the environment's sky with its sky shader;
- sets ambient light and reflections to come from the sky;
- turns off Godot's fog and volumetric fog, which would count the atmosphere twice;
- adds the haze effect to the WorldEnvironment's **Compositor** (creating one if there is none).

`CelestialLights` aims the two lights every frame, and sets their colour and energy from the sunlight or moonlight that gets through the air. Don't animate those lights yourself.

`test_project/tools/build_test_scenes.gd` (`_build_cdb_scene`) builds exactly this scene from code.

### Tuning (Atmosphere exports)

| Group | Export | Default | Meaning |
|---|---|---|---|
| Light levels | `sun_illuminance_lux` | 120000 | Sunlight above the atmosphere |
| | `full_moon_illuminance_lux` | 0.3 | Full-moon light above the atmosphere (scaled by phase) |
| | `airglow_luminance` | 0.0002 | Faint glow of the moonless sky; raise it for brighter nights |
| Exposure | `exposure_key` | 0.85 | Brightness of a white surface at noon |
| | `adaptation` | 0.65 | 0 = fixed exposure (black nights), 1 = nights as bright as day |
| | `min_brightness` | 0.03 | Lowest brightness of a white surface at night; 0 = physically dark |
| | `adaptation_speed` | 1.5 | Eye adaptation speed (1/s); 0 = instant |
| | `ambient_scale` | 1 | Sky light on surfaces; a little over 1 stands for the light that sunlit walls and paving throw into shaded streets (leave it at 1 with **BouncedLight**) |
| | `exposure_override` | 0 | If > 0, fixed exposure in display units per lux |
| Display | `sun_disk_scale` | 0.02 | Brightness of the sun disk (1 = physical, blinding) |
| | `star_brightness` | 1 | Star brightness multiplier |
| | `moon_scale` | 1 | Moon disk brightness multiplier |
| Aerial perspective | `aerial_perspective_strength` | 1 | Haze over terrain: 0 = off, 1 = physical |
| | `aerial_perspective_max_steps` | 16 | Haze ray-march quality |
| Weather | `visibility` | 0 | Meteorological visibility (m) near the ground, from haze (Koschmieder, 3.912 / extinction); 0 = clear air |
| | `haze_top`, `haze_fade` | 1500, 300 | Height (m) up to which the haze is uniform, and how fast it thins above |
| | `fog_visibility` | 0 | Visibility (m) inside the fog layer; 0 = no fog |
| | `fog_base`, `fog_top` | 0, 800 | Fog layer base and top (m above the ellipsoid) |

The haze is part of the air (its LUTs are rebuilt when it changes): the sky, the sunlight and the aerial perspective all see it. The fog layer is a spherical shell drawn analytically in the aerial perspective pass, lit by the sun, moon and sky through it (diffuse transmission) and by the city's light from below (`ground_glow_luminance`, set by NightLights); inside it, the light and the exposure dim as under an overcast.

The air itself (Rayleigh, Mie, ozone, ground albedo, thickness) is in the `AtmosphereParameters` resource.

Three more nodes work with it:
- **EyeAdaptation** (`atmosphere`, `camera`) brightens the image of one camera by up to `max_gain` when most of it is dark, by day only: the Atmosphere exposes for ground in the sun, which leaves a narrow street in the shade almost black. It uses the camera's automatic exposure, so what is rendered, and what the sensors read, stays the same.
- **BouncedLight** (`atmosphere`, `georeference`, `tileset`, `camera`) adds the light that sunlit surfaces throw at each other, the share of the sky that each place sees, and windows that reflect the street. It is worked out around the camera while the scene runs (nothing baked), and works with the floating origin, which Godot's SDFGI does not. See the head of `atmosphere/bounced_light.gd` for how. Set `ambient_scale` to 1 with it. It changes the shader behind the tiles' `StandardMaterial3D`s, not the materials themselves. Forward+ only.
- **NightLights** lights street lamps, painted windows and rooms. A room is a glTF material with an emissive picture and `extras.lit_share` (0..1): it is dark by day, and lit at night while at least that share of all windows is.

From scripts:
- `Atmosphere.scene_illuminance_lux` and `Atmosphere.exposure` give the current light level;
- `CelestialLights` gives:
  - `sun_direction` / `moon_direction` (engine space);
  - `sun_azimuth_elevation` / `moon_azimuth_elevation` (degrees);
  - `moon_phase`.

## Volumetric clouds

`addons/cesium_godot/clouds/` adds a volumetric cloud layer around the globe, lit by the atmosphere (sun, moon and sky) and hazed like the terrain. The cloud shape and ray march follow SunshineClouds2 (MIT, see `LICENSE_SunshineClouds2.txt`). The noise lives in Earth-fixed space, so the clouds stay put while the floating origin moves, and drift with the wind in simulated time.

Add a **VolumetricClouds** node next to the `Atmosphere` node and set its `atmosphere`, `georeference` and `clock`. It adds its compositor effect to the same WorldEnvironment, after the haze.

| Group | Export | Default | Meaning |
|---|---|---|---|
| Layer | `cloud_type` | cumulus | The main layer's type: cumulus, stratocumulus, stratus |
| | `cloud_floor`, `cloud_ceiling` | 1500, 6000 | Cloud base and top, metres above the ellipsoid |
| | `coverage` | 0.82 | ~0.7 scattered, ~0.85 broken, 1 overcast |
| | `density`, `extinction`, `sharpness` | 1, 0.04, 1 | Cloud density and edge softness |
| | `wind` | (8, 2) | m/s towards east (x) and north (y) |
| Lighting | `anisotropy`, `powder`, `ambient_strength` | 0.6, 0.5, 1 | Silver lining, dark edges, sky light |
| Quality | `resolution_divider` | 2 | Cloud buffer resolution: 1 full, 2 half, 4 quarter |
| | `max_distance` | 150000 | Clouds further than this (m) are not drawn |
| | `accumulation` | 0.8 | Temporal smoothing; 0 = off |
| More layers | `extra_layers` | [] | `CloudLayer` resources: type, amount (FEW, SCT, BKN, OVC, which sets the coverage), base, top, density. Up to three volumetric layers in all, and one cirrus layer, drawn as a sheet at its base |
| | `cirrus_opacity`, `cirrus_scale` | 0.55, 40000 | Cirrus sheet opacity and streak size (m) |
| Shadows | `shadow_strength` | 0.9 | How much the clouds' shadow darkens the sunlit ground; 0 = off |
| | `shadow_extent`, `shadow_map_size` | 40000, 512 | Side (m) and resolution of the shadow map, a square under the camera |

```gdscript
clouds.extra_layers = [
	CloudLayer.make(CloudLayer.Type.STRATOCUMULUS, CloudLayer.Amount.BROKEN, 1200.0, 1700.0),
	CloudLayer.make(CloudLayer.Type.CIRRUS, CloudLayer.Amount.SCATTERED, 9000.0, 9500.0),
]
```

The cloud shadow map holds the sunlight's transmittance through every layer, for a square on the plane of the lowest cloud base; the aerial perspective pass darkens the sunlit share of each surface with it, and the clouds' shadow at the camera dims the exposure and greys the ambient light.

After a camera jump, call `reset_history()` on the node to discard the temporal history.

## Night lights

`addons/cesium_godot/atmosphere/night_lights.gd`: add a **NightLights** node and set its `atmosphere`, `tileset` and `clock`. As the sun goes below `lights_on_elevation` (2°) it lights what the tiles already carry:

- **Street lamps**: instanced models (EXT_mesh_gpu_instancing) at least `min_lamp_height` tall, made of `lamp_surfaces` (the tiler's `surface_material` `light`) and not already emissive; the post may be of another material when the light is right above its foot. The lamp's head glows (`lamp_luminance`, cd/m²), each lamp gets a glow sprite that stays a few pixels wide and fades out at `sprite_fade` (m), and the `lamp_lights` lamps nearest the camera get a SpotLight3D (`lamp_intensity`, cd, inverse square) that lights the street below; each light follows its lamp's tile every frame (the floating origin moves the world under the camera). On screen the head and glow are at most `lamp_max_display` and a white street under a lamp at most `lamp_pool_max_display`, so the raised night exposure does not turn them into glare.
- **Lit windows**: textured `window_surfaces` (plaster, stone, brick facades) get an additive pass that lights the glass of their texture (dark, bluish texels; plain facades have none). A share of windows lights up by the local solar time (`window_lit_by_hour`), chosen per window, wall and building; some are cooler (LED, TV). `window_luminance` (cd/m²), at most `window_max_display` on screen.
- **Lanterns**: every other lamp whose glass is a transparent or emissive material of `lamp_surfaces`, also when it is merged into the mesh of a tile, as in detailed districts. Each one gets an OmniLight3D (`lantern_intensity`, cd, reach `lantern_range`) that lights the walls and the street around it, up to `lantern_distance` from the camera. Flat panels at least `min_panel_width` wide are the lamps of tall road lights and get a SpotLight3D that lights the road below.
- **Floodlights**: the tileset's own lights whose group ends in one of `flood_groups` (`airport/<code>/apron`, the lamps on the tall masts of an airport) light the ground: one SpotLight3D for each mast, in the middle of its lamps and the way their lenses face (`flood_intensity`, cd, reach `flood_range`), with shadows near the camera (`flood_shadow_distance`).
- **City glow**: the lamps around the camera light the fog and the clouds from below (`Atmosphere.ground_glow_luminance`); `exposure_weight` of their light counts in the exposure, so the night stays readable.

**Switching.** `set_light_group(group, level)` dims or switches off (0) a group: `city/street_lamps`, `city/windows`,
`district/<name>` for a detailed district, or any group of the tileset's own lights (see Airport lights).
`set_light_area(name, latitude, longitude, radius, level)` does so for the street lamps, lanterns, windows and rooms in a circle
on the ground, up to 16 of them; `clear_light_area(name)` gives the light back. Lamp heads and rooms are switched mesh by mesh,
by its middle. Runway and warning lights follow their groups only.

Everything is in physical units times the Atmosphere's exposure: invisible by day, in proportion to the moonlight at night.

## Ocean (sea and surf)

`addons/cesium_godot/water/ocean/` draws the sea of a [tiler](https://github.com/Sanmopre/spain_tileset_generator) water layer (sea bodies tagged `osm_id = "coastline"` in the tile metadata) with FFT ocean waves and surf on the beaches; rivers and lakes keep the tileset's `water_material`. Needs the Forward+ or Mobile renderer.

Add an **Ocean** node and set its `tileset`, `georeference` and (optionally) `atmosphere`. It:

- gives each sea tile `ocean_material.tres` as it loads;
- runs a GPU wave generator (`fft/`, from [GodotOceanWaves](https://github.com/2Retr0/GodotOceanWaves) by 2Retr0, MIT, see `fft/LICENSE`): four cascades (1500, 250, 67 and 17 m) of a JONSWAP/TMA spectrum, sampled by the tile UV (metres east/north). The sea triangles are coarse, so the waves shade the surface (normals, foam) instead of moving it. Each cascade fades out where it gets finer than a pixel and becomes surface roughness, so the sea does not sparkle from altitude;
- sets the sea state from `sea_wind` (m/s: 5 slight, 10 moderate, 15 rough, 20+ very rough; default 12), or the Atmosphere's wind when stronger, which also gives the direction;
- adds a **ShoreField** that finds the coastline (open edges of the sea tiles; a ray through the terrain just outside tells the coast from a cut between tiles) and which of it is **beach**: sand (`beach_classes`) in the land-cover map of the terrain just inside the edge, with nothing built on it. Jump flooding turns both into distances in an 8 km square around the camera, and rays over the water give the share of the open sea's waves that arrives at each beach (none in a harbour or behind a mole). Needs `build_ray_data` (with `create_physics_meshes` alone it finds the coast but no beaches);
- draws **surf** on those beaches, and nowhere else. The fronts slow down and close up as the water gets shallow, each wave is a different height along its crest and breaks where that is ~0.8 of the depth, so the white water starts in patches; it leaves foam that dissolves into a torn net, and runs up and down over wet sand. Near the camera the wave mesh rises with it. Material parameters: `surf_period`, `surf_height` (calm and rough sea), `beach_slope` (a flatter beach breaks the waves farther out), `surf_width`, `swash_width`, `wet_sand_color`, `shallow_color`;
- adds a **WakeField**: ships' wakes. `add_wake(node, length, beam)` follows a node (its −Z is the bow) and records its track fixed to the Earth; the field draws, in a 12 km square around the camera, the white churned water behind the stern (foam for a minute or two, then a smooth, lighter slick that widens and lasts ~10 minutes) and the Kelvin arms from the bow. `release_wake(id)` when the ship goes: its wake stays and fades. A jump (the node placed elsewhere at once) ends the track and starts a new one.

The ocean material carries the meta `water = true`, for tools that classify surfaces (e.g. terrain height queries).

## Weather (rain, hail, snow)

The `Atmosphere` node's **Weather** group (precipitation type, intensity, wind speed and direction, particle scale)
drives a `Precipitation` node: two particle boxes per eyepoint that tile space around each camera and move with the
camera's ECEF displacement, so the floating origin does not drag them.

**GroundWeather** (`atmosphere`, `georeference`, `tileset`, `camera`) is what they do to the ground, the roofs and everything else of the tiles:

- three stores, `wetness`, `puddles` and `snow_depth`, that the Atmosphere's rain and snow fill and that dry or thaw (`speed` times faster than
  in reality; `thaw`; `automatic` off keeps them as set; `fixed_wetness`, `fixed_puddles`, `fixed_snow_depth` from 0 on override them);
- a picture from above of the tiles, 256 m wide with 25 cm pixels, taken again when the camera has moved 40 m or tiles have loaded. It says what is
  sheltered, and where the ground is lower than around it: that is where puddles are. Cameras elsewhere, and farther than 128 m, have no shelter;
- `extras.surface_material` decides how much a surface takes (`KINDS`): no puddles on walls and leaves, no water on glass, little snow on people. The map
  sees vegetation with holes, so part of the rain falls through trees;
- its lines go into the shader behind each StandardMaterial3D through **TileMaterials**, which BouncedLight uses as well. A node with the four methods
  described there can add its own.

Test: `test_ground_weather.gd` in `test_project/tests` (needs a window or xvfb).

**PlantWind** (`atmosphere`, `georeference`, `tileset`) moves the trees and crops of the tiles in the Atmosphere's wind: trunks lean and swing, boughs
rise and fall, leaves flutter, gusts travel through the streets and run over the fields.

- `breeze` (2 m/s) is the least wind the plants feel, `strength` scales the movement, and they follow a change of the wind within `easing` seconds;
- it also works on tilesets made before it. While a tile loads, the loader (`Utils/TilePlants`) takes the plants by the names of their materials
  (`Bark_*`, `Foliage_*`, `crop_*`, `tree`...) and finds where each stands: an instanced model at its origin, trees merged into the mesh of the tile
  by their trunks. The foot and the height go to `CUSTOM1`, and the material gets the meta `plant` (1 wood, 2 leaves);
- the movement depends on the place in the plant at rest and on nothing else, so leaves stay on their boughs and shadows under their
  trees, also where a simpler tree casts them. Set `shared_time` every frame for the same movement on several computers;
- not moved: the pictures of trees from about 170 m on, hedges and potted plants. Rays, line of sight and collision shapes know the plants at rest.

Test: `test_plant_wind.gd` (its pictures need a window or xvfb).

### Places with a weather of their own

`Atmosphere.areas` takes **WeatherArea** resources: a circle, an ellipse or a rectangle (`latitude`, `longitude`, `half_size`, `is_round`) with a
soft border (`edge`), and the weather inside it.

```gdscript
var storm := WeatherArea.new()
storm.latitude = 47.1
storm.longitude = 11.3
storm.half_size = Vector2(12000, 12000)
storm.own_clouds = true
storm.clouds = [CloudLayer.make(CloudLayer.Type.CUMULUS, CloudLayer.Amount.OVERCAST, 3600.0, 10500.0)]
storm.precipitation = Precipitation.Type.RAIN
storm.rain_top = 3700.0
atmosphere.areas = [storm]
```

- What an area does not set (`own_clouds` off, `AS_THE_SCENE`, 0 or -1) is as in the rest of the scene.
- `own_clouds` pushes the scene's volumetric layers aside. Haze, fog and the curtain of rain or snow are marched together with the clouds, so they are seen
  from outside and are right for every camera. They cast no shadows. `VolumetricClouds.MAX_DRAWN` layers are drawn, `MAX_HOLES` areas push clouds aside, the nearest first.
- The particles follow the weather at each camera (`Atmosphere.precipitation_at()`).
- Each area has its own stores of film, puddles and snow (`GroundWeather.ground_at()`); the shaders show the `MOST_PLACES` nearest.
- `pack()` and `unpack()` carry an area to another computer.
- Cirrus, the wind that moves the clouds, and the sea are the scene's.

## Airport lights

Materials whose glTF `extras` carry `light` are light materials (e.g. the airport lights of a
[tiler](https://github.com/Sanmopre/spain_tileset_generator) tileset):

- `KHR_materials_emissive_strength` is read into the emission energy;
- `Cesium3DTileset.light_emission_scale` multiplies their emission, also for the lights already loaded (e.g. brighter
  at night);
- a lamp behaves as its material's `extras` say (the tiler's README, "Lights: directional, flashing, switchable"):
  `light_beam` (the lens shines along its normal), `light_below` (another colour seen from below: a PAPI unit is white above
  its angle and red below), `light_flash` (period, on, phase), `light_hours` (only at night or by day) and
  `light_intensity` (how far it is seen). The colours come from the angle to each camera, so every view sees its own;
- `light_group` is a path, such as `airport/SVQ/09-27/papi`. `set_light_group_level(group, level)` switches (0) or
  dims every lamp whose path starts with `group`, also in tiles that load later; a longer path wins over a shorter one.
  `get_light_groups()` lists those of the loaded tiles, `clear_light_group_levels()` sets all back to 1;
- `update_lights(night, flash_time, extinction)` tells the lamps the time of day, the time of the flashes and the haze.
  A NightLights node calls it every frame, with UTC as the flash time, so computers side by side flash together;
- `light_sprites` (default on): each lamp also gets a camera-facing quad, built on the load worker. Its shader keeps
  it at least 4 px wide, dims it once it is larger than the lamp so distant rows stay points, and fades it out at
  6-15 km. Size and fade follow each camera's zoom (`reference_fov`, 75°).

## Ray queries (terrain height, line of sight)

With `build_ray_data` on, each tile's triangles and a BVH are built on the load worker, and
`Cesium3DTileset.raycast(from, to, exclude = [])` queries the tiles shown now (about 0.03 ms per ray over ~1000 tiles).
It gives the same hits as the physics shapes without their main-thread cost, which caused load hitches; use it for
height-above-terrain and line-of-sight queries. `Cesium3DTile.get_ray_faces()` returns a tile's triangles from the same
data. `GeoCamera.terrain_floor` and the ocean's ShoreField use it when it is on.

Besides the place, a hit has the `node` and `surface`, and what the tile knows about it:

- `surface_material`: the material's `surface_material` (glTF extras), e.g. `"asphalt"`;
- `landcover_class`: only on terrain with a map of land-cover classes (material extras `landcover_class_texture`): the class at that place;
- `feature`: the properties of the feature hit (`EXT_mesh_features` or `EXT_instance_features` with `EXT_structural_metadata`), e.g. a
  building's `ref`, `name` and `height`.

### Anywhere: TerrainQueryLayer

`raycast` only knows the tiles shown now. A tileset may also have a **query layer**: a folder `query/` with the ground,
water, buildings, other built things and tree crowns in small files without pictures, made by `tiler query` of
[spain_tileset_generator](https://github.com/Sanmopre/spain_tileset_generator) (format: its `contract/query.md`).
`TerrainQueryLayer` answers from it anywhere, with nothing loaded or drawn, in earth-centred coordinates and doubles:

```gdscript
var layer := TerrainQueryLayer.new()
layer.open("C:/tiles/madrid/query")
var ground := layer.height(40.4126, -3.7089) # {height, surface_material, class, name, normal, position...}, {} = nothing there
# origin and direction are ECEF (PackedFloat64Array); a sight line that 1.5 m of leaves stop
var hit := layer.raycast(origin, direction, 0.0, 5000.0, TerrainQueryLayer.MASK_ALL, 1.5)
```

The mask chooses what stops a ray (`MASK_GROUND`, `WATER`, `BUILDING`, `OBJECT`, `TREE`, `BUSH`). Files are read when a ray
first needs them, or ahead of that with `preload(latitude, longitude, megabytes)`; `memory_limit` bounds what stays in
memory. `set_building_top(name, height)` removes what lies above a height from one building. The layer has to be on this
computer: tilesets from a web server have none.

## Single buildings: identity and damage

Tilesets with detailed districts ([spain_tileset_generator](https://github.com/Sanmopre/spain_tileset_generator)) know their buildings one by one, and
have damaged and collapsed versions of them. Add a **TileBuildings** node and set its `tileset`:

```gdscript
var ref := TileBuildings.ref_of_hit(tileset.raycast(from, to))   # which building is it?
print(buildings.get_building(ref))                               # name, use, height, floors, year, state, place
buildings.set_state(ref, "collapsed")                            # "damaged", "intact"
```

`building_at()` and `buildings_near()` find buildings by place, without loaded tiles. A state is a tileset of its own, added next to the tileset when it is
asked for (`companion_added`; GeoViews loads it for the cameras of the tileset), and the intact building is left out with
`Cesium3DTileset.hidden_features`: the values of `hidden_features_property` (`"ref"`) that tiles do not show, nor cast shadows or meet rays with. The
loaded tiles are built again on the workers and change over together, in the same frame as the new building appears.

## Road traffic (optional module)

`traffic/` builds a separate extension, `addons/twin_traffic` (`TrafficSimulation`): visual-only cars and
pedestrians on the tileset's roads inside a circle, simulated by SUMO, offline. It is not part of the core build and
can be deleted. See [traffic/README.md](traffic/README.md).

## Development notes

- The repository keeps LF line endings in the working tree (`.gitattributes`), so Godot re-imports do not show up as
  changes on Windows.
- Linux builds link the static libraries as a group and hide their symbols (`-Wl,--exclude-libs,ALL`): otherwise
  libstdc++/spdlog/fmt symbols leak out of the `.so` and break other native libraries in the same process (e.g. the
  Sen kernel used by [Iris](https://github.com/Sanmopre/Iris)).

## Limitations

- **Camera above the atmosphere (more than about 100 km):** the space view (glow along the Earth's edge) is not done yet.
- **Transparent materials** are drawn after the haze effect, so they don't get haze.
- No terrain shadows in the haze (light shafts) and no ocean material yet.
