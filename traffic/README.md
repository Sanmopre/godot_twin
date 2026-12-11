# Road traffic (optional module)

Visual-only cars and pedestrians on the roads of a tileset, inside a circle, simulated by
[SUMO](https://eclipse.dev/sumo) (libsumo, EPL-2.0). It is separate from the core: its own extension
(`godot_digital_twin/addons/twin_traffic`, class `TrafficSimulation`) built by its own `SConstruct`. It talks to the
core only through Godot calls on the scene's `CesiumGeoreference` and the `geo_cameras` / `geo_placers` groups.
Delete `traffic/` and `addons/twin_traffic` to leave it out. It works offline: the road network comes from the
tileset's roads layer (and furniture layer for traffic signals), and nothing is downloaded at run time.

## Building

```bash
traffic/build.sh          # SUMO into traffic/third_party/sumo (once), then the extension, debug and release
traffic/tests/run_cli_test.sh   # the test town: network, 2 minutes of SUMO, no Godot
```

| | Windows x64 | Linux x86_64 |
|---|---|---|
| SUMO | the official release (`sumo-win64-1.29.0.zip`): `libsumocpp` and `netconvert` with the DLLs they load (about 52 MB) | built from source, no optional libraries (`cmake`, `ninja`, `libxerces-c-dev`); RUNPATH `$ORIGIN` |
| Compiler | MSVC 2022 (C++20) | GCC 12 |

The build uses godot_twin's `godot-cpp` (cloned at the core's tag if missing) and `.venv` (SCons). Outputs, all in
`godot_digital_twin/addons/twin_traffic/lib` (not in git): `TwinTraffic.<platform>.<target>.x86_64.<dll|so>`,
`traffic_cli.<...>` and SUMO's runtime. `TwinTraffic.gdextension` lists SUMO's libraries as `[dependencies]`, so
exports copy them next to the executable.

## Use

```gdscript
var traffic := TrafficSimulation.new()
traffic.tileset_path = "/path/to/tileset.json"   # a world, area or layer tileset.json (local)
traffic.set_area(40.4735, -3.58, 1500.0)          # centre (degrees) and radius (m)
add_child(traffic)
traffic.enabled = true
```

When enabled, it builds the network on a thread (seconds; cached in `cache_dir`, `user://twin_traffic`), starts SUMO
on another one, and draws the agents every frame with one `MultiMesh` per car model and one for the pedestrians
(capsules for now, one of eight colours each).

| Property | Default | |
|---|---|---|
| `enabled` | false | builds and runs; false stops |
| `tileset_path`, `georeference` | | the tileset; the georeference (found in the scene if empty) |
| `center_latitude`, `center_longitude`, `radius` | 0, 0, 1500 | the circle every car and pedestrian stays in |
| `car_density`, `max_cars` | 6, 3000 | cars per km of lane ("mid"; 3 low, 12 high) |
| `pedestrian_density`, `max_pedestrians` | 10, 2000 | people per km of walkway |
| `draw_distance_cars`, `draw_distance_pedestrians` | 1200, 300 | drawn when this close to a camera that renders |
| `cars_dir`, `car_models` | `res://addons/twin_traffic/assets/cars`, the ten cars | `<dir>/<name>/<name>.glb` |
| `seed`, `step_length`, `through_traffic` | 1, 0.5 s, 0.3 | SUMO seed and step; share of cars entering and leaving at the edge |
| `cache_dir`, `netconvert_path` | `user://twin_traffic`, next to the executable or in `lib/` | |

Methods: `set_area(lat, lon, radius)`, `set_areas([{latitude, longitude, radius}, ...])` (the network covers the
union), `rebuild()`, `get_status()` (state, counts, targets, step time...), `get_drawn_transforms(pedestrians)`.
Signals: `network_ready(stats)`, `network_failed(reason)`. Densities change at run time; the area rebuilds.

**Cameras:** agents near any camera of the `geo_cameras` group that renders this frame (current, in a viewport that
updates) are drawn, so N views (GeoViewCameras in SubViewports) each see the traffic around them. Without such
cameras, the viewport's camera. Placement runs in GeoViews' `geo_placers` step when GeoViews is in the scene,
otherwise in `_process`.

## How it works

1. **Network** (`src/core/road_network.cpp`): reads the tileset JSON (pruned by region), the roads layer's GLBs
   (centrelines at `u = 0` of each ribbon, one feature per OSM way with `highway`, `oneway`, `lanes`, `name`, `layer`)
   and the furniture layer's traffic signals. Ways are cut 10 m inside the circle (cut ends become fringe nodes
   `b*`), joined where they share a vertex (same layer, or a way end), dangling ends snapped to a nearby way, and
   written as SUMO plain XML (our road types: speeds by class, sidewalks on streets). `netconvert` (a child process,
   schemas never fetched) makes `net.net.xml` with junctions, traffic lights, crossings and walking areas.
2. **Simulation** (`src/core/traffic_engine.cpp`): libsumo on a worker thread, real time. It keeps the number of cars
   and people at density x network length: trips between random streets weighted by class, and some through traffic
   between fringe nodes; pedestrians walk 150-1500 m. Each step publishes a snapshot (ECEF positions, forward and up
   vectors) sorted by agent.
3. **Drawing** (`src/godot/traffic_simulation.cpp`): interpolates between the last two snapshots at real time minus
   one step, converts to the engine frame (the georeference's floating origin, in double precision), culls per camera
   and fills the MultiMeshes.

libsumo is one simulation per process: a second `TrafficSimulation` running at the same time reports
`network_failed`.

## Tests

- `tests/run_cli_test.sh`: `traffic_cli` on the test town (`tests/fixture`, a 5 x 5 street grid at 40 N 3 W written
  by `tests/make_fixture.py` in the generator's format).
- Iris' `project/tests/test_traffic.gd`: the module in Godot on the same town (densities, circle, ground, N cameras,
  cache).

## Licences

SUMO: EPL-2.0 (`LICENSES/sumo` in the addon, copied by the build). Car models: "Generic passenger car pack" by
Comrade1280, CC BY 4.0 (`assets/cars/LICENSE`).
