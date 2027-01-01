# Godot Digital Twin

A Godot 4.7 GDExtension and addon for building digital twins of real places: streaming large georeferenced terrain, buildings and vegetation from tilesets on disk or on a web server, placed on the real globe with double-precision coordinates.

## What it does

- **Local geospatial tilesets.** Loads `tileset.json` tilesets (CDB exports, photogrammetry, city models) from `res://`, `user://` or any path on disk, with level-of-detail selection, worker-thread loading, vertex colours and per-feature metadata.
- **Globe-accurate placement.** A georeference keeps the world origin at the camera, so content stays precise anywhere on Earth.
- **GeoCamera.** A fly camera that stores its position as latitude / longitude / height.
- **Multi-view.** Any number of `GeoViewCamera`s, each in its own viewport, at different places and angles, with symmetric or off-axis frustums (display channels). Tiles are selected for all of them together.
- **Airport lights.** Light materials glow (KHR_materials_emissive_strength) and each lamp gets a sprite that keeps
  its size and brightness with distance, so runway rows stay visible as points.
- **Ray queries.** `Cesium3DTileset.raycast()` against the tiles shown, without physics (BVH built on the load worker).
- **Physics.** Tiles can also get collision shapes for Godot physics and character interaction.

## Supported Platforms
Windows and Linux (x86_64).

## Prerequisites

- **Godot 4.7+** (the extension is built against the Godot 4.7 API)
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
godot --headless --path . --script res://tests/test_slivers.gd     # triangles without width are gone, without gaps
godot --headless --path . --script res://tests/test_lod_fade.gd    # soft changes between levels of detail
godot --headless --path . --script res://tests/test_packed_pieces.gd  # pieces shared by tiles, in packed files
godot --headless --path . --script res://tests/test_tile_buildings.gd  # which building a ray hits, damaged buildings
godot --headless --path . --script res://tests/test_tileset_changes.gd  # change of address, freed tilesets, rays against every triangle
godot --headless --path . --script res://tests/test_globe_maths.gd  # latitude, longitude and height, also at the poles
godot --headless --path . --script res://tests/test_shadow_stand_in.gd  # simple trees cast the shadows of detailed ones
godot --headless --path . --script res://tests/test_tree_views.gd        # trees seen from many directions: the pictures reach the material
godot --headless --path . --script res://tests/test_motion.gd            # what moves by itself (flags, rotors) says so, and casts its own shadow
godot --path . --audio-driver Dummy --resolution 480x480 --script res://tests/test_surface_shader.gd  # (also with "-- 0/1 msaa") the tiles' shader draws like Godot's: run it after a new Godot version
godot --path . res://scenes/multiview_demo.tscn                     # multi-view demo
```

See [`test_project/README.md`](test_project/README.md) for details.

### Double precision builds
For the most accurate placement far from the origin:

* Add `precision=double` to the build flags
* Build Godot from [source](https://github.com/godotengine/godot) with `scons platform=windows arch=x64 precision=double`
* Point the `.gdextension` file in the addon at your double precision library

## Using it in your own project

1. Create a Godot 4.7+ project.
2. Copy `godot_digital_twin/addons/` into the project root:
   ```
   my_project/
   ├── addons/
   │   └── cesium_godot/
   │       ├── atmosphere/
   │       ├── buildings/
   │       ├── lib/
   │       ├── resources/
   │       ├── scripts/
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

**Triangles without width.** Faces with a point in the middle of an edge often come cut into triangles whose three corners lie in one line. On a double-sided surface these are not culled, and a pixel of one has no valid position or colour (NaN), which the glow spreads into a white flash. The load worker takes them out and cuts the triangle on their long side at that point instead, so no gap opens (`cesium_godot/Loader/TileSlivers.h`, `test_project/tests/test_slivers.gd`).

A material with `extras.motion` (a word, such as `flag` or `rotor`) and `extras.motion_values` (up to four numbers) belongs to a thing that moves by itself. The loader moves nothing: it keeps both as metas `motion` and `motion_values` on the material for whoever does, for example through `TileMaterials` (Iris' `TileMotion`; its documentation lists the words). Such surfaces cast their own shadow instead of a part of the merged shadow shape, so the shadow moves too, and a `MultiMesh` with one of them has the places of its copies in the meta `transforms`. For `signal`, `ripples`, `smoke` and `steam`, which stay in place, the shadow is merged as usual (`test_project/tests/test_motion.gd`).

Surfaces whose glTF material has `extras.water = true` (the water layer) take the tileset's **`water_material`** instead of the glTF material, when it has one. What the tiles give its shader: UVs in metres east and north, the flow of rivers in `UV2` (longer than 1 is falling water: the part over 1, up to 1, is how much of it is white with foam), and in the alpha of `COLOR_0` how much of the bed is hidden (0 = the bed shows, 1 = unknown depth).

## Cameras

**The camera stays at the engine origin, and the georeference origin follows it.** So tiles near the camera always have small, precise coordinates, and +Y is "up" at the camera, as Godot's skies expect. The addon's **`GeoCamera`** does this for you:
- add a `Camera3D`, attach `addons/cesium_godot/scripts/camera_controllers/geo_camera.gd` (or add a **GeoCamera** node), and set its **Georeference**;
- keep the `CesiumGeoreference`'s **Frame Type** on *Local Horizontal (East-Up-South)*, the default.

The sky, the clouds, the sea, the weather and the night lights that used to be here are part of [Iris](https://github.com/Sanmopre/Iris) now.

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
| `time_keys` | on | With a clock in the scene (a node of the group `celestial_clock` with `add_hours()` and `time_scale`): PgUp/PgDn = ±1 hour, Home = time-lapse on/off |
| `fallback_sun_light` | | Without a node of the group `celestial_lights`: this light is kept at a fixed south-west, 50° sun |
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

**Zoom and detail.** Tiles are chosen by their error in pixels, computed from each camera's own projection, so a zoomed-in view loads the detail the same region would get from close by (and fewer tiles outside the narrow view). Other distance-based effects follow the zoom too: the shadow range (`zoom_shadows`), the size, brightness and fade-out of the airport light sprites (`reference_fov` in their shader, 75°) and Godot's mesh LOD (built in).

Turn `fly_controls` off to drive it entirely from your own code. Its `moved` signal fires when the position changes. Near/far default to 1 m / 3000 km.

### Multi-view: GeoViewCamera

`GeoViewCamera` (`scripts/camera_controllers/geo_view_camera.gd`) is a camera for extra viewports: put each one in a `SubViewport` (it shares the main `World3D`) and show it with a `SubViewportContainer` or a `ViewportTexture`. Add as many as you need.

- **Placement.** Either geodetic (`latitude`, `longitude`, `height`, `heading`, `pitch`, `roll`), or attached: set `anchor` to a `GeoCamera`, another `GeoViewCamera` or any `Node3D` (a vehicle), and `anchor_offset` (metres: x right, y up, z forward) and `heading` / `pitch` / `roll` become relative to it. Display channels of one eyepoint are attached cameras with different headings or frustums.
- **Frustum.** `SYMMETRIC` uses the camera's own `fov` / `keep_aspect`. `ASYMMETRIC` takes `left_angle`, `right_angle`, `bottom_angle` and `top_angle` (degrees from the view axis, negative for an edge on the other side of it), or `set_frustum_angles()`. Size the viewport with `get_frustum_aspect()` to honour all four angles.
- **Floating origin.** There is one origin per scene. A `GeoCamera` drives it if there is one; otherwise set `drive_origin` on one geodetic `GeoViewCamera`, or keep the georeference origin fixed. Other cameras are placed relative to it in double precision: keep them within a few tens of kilometres of it.
- **Tiles.** A `GeoViews` node (added automatically) updates each tileset once per frame with every camera that renders (current camera of an updating viewport, `select_tiles` on), through `Cesium3DTileset.update_tileset_views(cameras)`.

```gdscript
var cam := GeoViewCamera.new()
cam.anchor = $GeoCamera                          # follow the main eyepoint
cam.set_frustum_angles(60.0, -20.0, 15.0, 15.0)  # left channel: -60..-20 degrees
var viewport := SubViewport.new()
viewport.size = Vector2i(roundi(300 * cam.get_frustum_aspect()), 300)
viewport.add_child(cam)
$Views.add_child(viewport)                       # e.g. inside a SubViewportContainer
```

Each extra viewport is a full render (shadows, sky), so the cost grows with the number and size of the views. `test_project/scenes/multiview_demo.tscn` shows three channels and a fixed camera.

Writing your own camera instead? It must do what `GeoCamera` does every frame:

```gdscript
georeference.set_origin_lla(latitude, longitude, height)  # move the origin, not the camera
camera.global_position = Vector3.ZERO                     # only rotate the camera
tileset.update_tileset_views([camera])                    # once per frame, all cameras
```

### Scene setup

```
Main (Node3D)
├─ WorldEnvironment          any Environment
├─ Sun   (DirectionalLight3D)
├─ CesiumGeoreference        Frame Type = Local Horizontal
│  └─ Cesium3DTileset
└─ GeoCamera                 georeference (keeps the origin at the camera, see above), fallback_sun_light
```

If your tiles use `KHR_materials_unlit` (CDB and many photogrammetry exports), turn on `ignore_khr_materials_unlit` and `generate_missing_normals_smooth` on the `Cesium3DTileset`: unlit tiles ignore the sun.

`test_project/tools/build_test_scenes.gd` (`_build_geo_scene`) builds this scene from code.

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
  Call it every frame (Iris does), with UTC as the flash time, so computers side by side flash together;
- `light_sprites` (default on): each lamp also gets a camera-facing quad, built on the load worker. Its shader keeps
  it at least 4 px wide, dims it once it is larger than the lamp so distant rows stay points, and fades it out at
  6-15 km. Size and fade follow each camera's zoom (`reference_fov`, 75°).

## Ray queries (terrain height, line of sight)

With `build_ray_data` on, each tile's triangles and a BVH are built on the load worker, and
`Cesium3DTileset.raycast(from, to, exclude = [])` queries the tiles shown now (about 0.03 ms per ray over ~1000 tiles).
It gives the same hits as the physics shapes without their main-thread cost, which caused load hitches; use it for
height-above-terrain and line-of-sight queries. `Cesium3DTile.get_ray_faces()` returns a tile's triangles from the same
data. `GeoCamera.terrain_floor` uses it when it is on.

Besides the place, a hit has the `node` and `surface`, and what the tile knows about it:

- `surface_material`: the material's `surface_material` (glTF extras), e.g. `"asphalt"`;
- `landcover_class`: only on terrain with a map of land-cover classes (material extras `landcover_class_texture`): the class at that place;
- `feature`: the properties of the feature hit (`EXT_mesh_features` or `EXT_instance_features` with `EXT_structural_metadata`), e.g. a
  building's `ref`, `name` and `height`.

What grows carries more on its materials, for a client that moves it in the wind or changes it with the seasons: the meta
`plant` (1 wood, 2 leaves; the foot of each plant is in `CUSTOM1`), and `plant_name`, the name of the glTF material in lower case,
such as `foliage_oak`, for all vegetation, grass and soil.

Material extras `tree_views` say that a far card stands for a thing that was photographed from all sides: `{"grid": 8, "centre": [x, y, z],
"radius": r, "colour": texture, "normal": texture}`. Both pictures hold `grid` x `grid` views from the upper half of the sky (hemi-octahedral),
each showing the ball around `centre`; `normal` has the normals in the model's own axes, and the depth in its alpha. They become the metas
`tree_views` (a `Vector4`: centre and radius), `tree_views_grid`, `tree_views_colour` and `tree_views_normal`; the mesh stays as it is in the
file, so a client that does nothing with them shows its cards (Iris' `TreeViews` draws one card that turns; `test_project/tests/test_tree_views.gd`).

### Walls with windows in their picture

Material extras `facade`, eight numbers, say how the windows lie in a picture of a wall: bays and storeys in one repeat, sill and head (shares of a
storey), width (share of a bay), metres across and up, and the kind (0 homes, 1 offices, 2 halls). The loader does nothing with them but hand them on as the
material's meta `facade` (a `PackedFloat32Array`), so that a client can light single windows or draw rooms behind them.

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

## Development notes

- The repository keeps LF line endings in the working tree (`.gitattributes`), so Godot re-imports do not show up as
  changes on Windows.
- Linux builds link the static libraries as a group and hide their symbols (`-Wl,--exclude-libs,ALL`): otherwise
  libstdc++/spdlog/fmt symbols leak out of the `.so` and break other native libraries in the same process (e.g. the
  Sen kernel used by [Iris](https://github.com/Sanmopre/Iris)).
