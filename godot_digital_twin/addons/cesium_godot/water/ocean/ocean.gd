class_name Ocean
extends Node
## The sea: FFT waves (fft/, from GodotOceanWaves) and surf on the beaches, on the tileset's sea tiles.
##
## - Sea tiles (water tiles whose bodies come from the OSM coastline: metadata osm_id "coastline") get `material`
##   (ocean.gdshader) as they load; rivers, lakes and reservoirs keep the tileset's water material.
## - A WaveGenerator computes the wave cascades on the GPU, `updates_per_second` times per second, and the
##   material samples them by pattern coordinates fixed to the Earth (see `pattern_latitude`), so every IG instance
##   shows the same sea.
## - Near the camera (below `mesh_max_height`) a wave mesh moves the surface: nested square rings, finest at the
##   camera (`mesh_spacing`), displaced by the cascades, replace the flat tiles within `mesh_radius` wherever the shore
##   field knows the sea. One draw call of ~100k quads (`mesh_resolution` 64), no CPU work per vertex.
## - The sea state is set by `sea_wind` (m/s, the wind the waves were raised by: 5 slight, 10 moderate, 15 rough,
##   20+ very rough). A stronger Atmosphere wind takes over; its direction (where it blows from) steers the waves.
##   `sea_state` (0..1, in the material) scales the surf.
## - A ShoreField child keeps the distance to the coast and the beaches around the camera. Surf breaks on beaches only
##   (sand in the terrain's land-cover map) that the open sea reaches: not in harbours, nor along quays, moles or rocks.
## - A WakeField child draws the wakes of ships (`add_wake`): foam at the bow and along the hull, the Kelvin arms, and
##   the stern's turbulent wake, white then a smooth slick that lasts minutes, staying where the ship passed.
##
## Needs the Forward+ or Mobile renderer (compute shaders) and, for the wave mesh, the tileset's ray data
## (`build_ray_data`) or physics meshes (`create_physics_meshes`); the surf needs the ray data.

@export var tileset: Cesium3DTileset
## A water tile is sea when its metadata `osm_id` is this (tiler: sea bodies come from the OSM coastline).
@export var sea_osm_id := "coastline"
@export var georeference: CesiumGeoreference
## Wind direction source (where it blows from) and extra wind: a stronger Atmosphere wind raises the sea.
@export var atmosphere: Atmosphere
@export var material: ShaderMaterial = preload("ocean_material.tres")

@export_group("Waves")
## Wind (m/s) that raised the sea: the waves see max(this, the Atmosphere's wind).
@export_range(0.0, 30.0) var sea_wind := 12.0:
	set(v):
		sea_wind = v
		_applied_wind = Vector2(-1.0, -1.0)
## Direction the wind blows from (degrees) without an Atmosphere.
@export var wind_from := 250.0
## Texture size of each cascade.
@export_enum("128:128", "256:256", "512:512") var map_size := 256
@export_range(1, 60) var updates_per_second := 30.0
## Added to the wave direction (degrees), to line the generated field up with the wind.
@export var direction_offset := 0.0
## Tile length (m) of each cascade, large swell to small ripples, and their wind multipliers. The first one, with
## the wind-sea's peak waves (~100-150 m at 12 m/s), is the one still seen from altitude; the shader fades each
## cascade out where its texels get smaller than a pixel. The spectrum is split between them: each carries the waves
## it resolves (4 texels and longer) that the cascade before it does not (none twice), so the long cascades, the ones
## left far away, keep as much detail as they can.
@export var cascade_lengths := PackedFloat32Array([1500.0, 250.0, 67.0, 17.0])
@export var cascade_wind := PackedFloat32Array([1.0, 1.0, 0.6, 1.4])
@export var cascade_displacement := PackedFloat32Array([1.0, 1.0, 1.0, 1.0])
@export var cascade_normal := PackedFloat32Array([1.0, 1.0, 1.0, 1.0])
## Whitecap foam per cascade (0 = none), and the Jacobian below which waves break (higher = more foam).
@export var cascade_foam := PackedFloat32Array([2.0, 2.5, 1.0, 0.0])
@export_range(0.0, 2.0) var whitecap := 0.85

## Latitude (degrees) where the wave pattern's scale is exact. The pattern is a Mercator projection scaled there, the
## same everywhere and in every IG instance; elsewhere the waves are cos(latitude) / cos(this) larger (+-6 % across
## the Peninsula from 40, +15 % in the Canaries: set 28 there).
@export_range(0.0, 70.0) var pattern_latitude := 40.0

@export_group("Shore")
## Surf on the beaches, and the coastline (the wave mesh needs it to know where the sea is).
@export var shore_waves := true

@export_group("Wakes")
## Ships' wakes on the sea (`add_wake`).
@export var wakes := true

@export_group("Wave mesh")
## Waves move the sea surface near the camera (otherwise they only shade the flat tiles).
@export var wave_mesh := true
## The mesh replaces the tiles within this distance (m); its waves fade out from 60 % of it.
@export_range(500.0, 3800.0) var mesh_radius := 3000.0
## Vertex spacing (m) of the finest ring, around the camera; each next ring doubles it.
@export_range(0.25, 4.0) var mesh_spacing := 0.5
## Quads from a ring's centre to its outer edge: 64 makes ~100k quads in all, 32 a quarter of that.
@export_enum("32:32", "48:48", "64:64") var mesh_resolution := 64
## The mesh is hidden above this height over the sea (m): from there the waves do not show in the geometry.
@export var mesh_max_height := 1500.0

## Seconds on a clock that several computers share, set every frame before this node's _process: they then show the same
## waves, surf and wakes at the same instant. NAN: a clock of its own.
var shared_time := NAN:
	set(v):
		shared_time = v
		material.set_shader_parameter(&"shared_time", shader_time(v))

var cascades: Array[WaveCascadeParameters] = []
var generator: WaveGenerator
var shore: ShoreField
var wake: WakeField

var _displacements := Texture2DArrayRD.new()
var _normals := Texture2DArrayRD.new()
var _time := 0.0
var _next_update := 0.0
var _applied_wind := Vector2(-1.0, -1.0)
var _sea_tiles := {}  # instance id -> tile
var _mesh: MeshInstance3D
var _mesh_levels := 0
var _mesh_task := -1
var _mesh_job := {}
var _sea_height := NAN
var _sea_height_at := -100000


func _enter_tree() -> void:
	get_tree().node_added.connect(_on_node_added)


func _exit_tree() -> void:
	get_tree().node_added.disconnect(_on_node_added)
	if RenderingServer.frame_pre_draw.is_connected(_update_frame):
		RenderingServer.frame_pre_draw.disconnect(_update_frame)
	if _mesh_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_mesh_task)
		_mesh_task = -1
	# the generator frees its textures when it leaves: let go of them first
	material.set_shader_parameter(&"displacements", null)
	material.set_shader_parameter(&"normals", null)
	_displacements.texture_rd_rid = RID()
	_normals.texture_rd_rid = RID()


func _ready() -> void:
	add_to_group(&"ocean")
	if RenderingServer.get_rendering_device() == null:
		push_warning("Ocean: no RenderingDevice (Compatibility renderer?): no FFT waves")
		return
	material.set_meta(&"water", true)  # for tools that classify surfaces (terrain queries): this is water
	_make_cascades()
	_setup_generator()
	if shore_waves:
		shore = ShoreField.new()
		shore.name = "ShoreField"
		shore.georeference = georeference
		shore.tileset = tileset
		shore.material = material
		add_child(shore)
	if wakes:
		wake = WakeField.new()
		wake.name = "WakeField"
		wake.georeference = georeference
		wake.material = material
		add_child(wake)
	if tileset:
		for tile in tileset.get_children():
			_check_tile(tile)
	if wave_mesh and shore:
		_start_mesh()
	# after every node has moved (floating origin, camera): the frame is set for what is drawn
	RenderingServer.frame_pre_draw.connect(_update_frame)


func _process(delta: float) -> void:
	if generator == null:
		return
	_apply_wind()
	if _mesh_task >= 0 and WorkerThreadPool.is_task_completed(_mesh_task):
		WorkerThreadPool.wait_for_task_completion(_mesh_task)
		_mesh_task = -1
		_finish_mesh()
	if wake:
		wake.shared_time = shared_time
	if not is_nan(shared_time):
		_update_shared()
		return
	if _time >= _next_update:
		var step := 1.0 / updates_per_second
		# clamped: after a hitch (tiles loading) a long step would grow the foam all at once
		var update_delta := minf(step + (_time - _next_update), 2.0 * step)
		_next_update = _time + step
		generator.update(update_delta, cascades)
	_time += delta


## What the water shaders take as their `shared_time`: within an hour, for the precision of a shader's numbers.
static func shader_time(time: float) -> float:
	return -1.0 if is_nan(time) else fposmod(time, 3600.0)


## The waves at `shared_time`: updated at whole steps of the shared clock, the same instants everywhere.
func _update_shared() -> void:
	var step := 1.0 / updates_per_second
	var now := floorf(shared_time / step) * step
	if now == _time:
		return
	var delta := clampf(now - _time, 0.0, 2.0 * step) # foam grows with it: not all at once after a hitch
	_time = now
	_next_update = now + step # for when the clock is its own again
	for i in cascades.size():
		cascades[i].time = 120.0 + PI * i + now - delta # update() adds the delta
	generator.update(delta, cascades)


## Sea tiles currently shown with the ocean material.
func get_sea_tiles() -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for id in _sea_tiles:
		var t = _sea_tiles[id]
		if is_instance_valid(t):
			out.append(t)
	return out


## Starts the wake of a ship: `source` is the ship (its -Z forward, its position on the waterline), `length` and
## `beam` its waterline size (m). Returns the wake's id (-1 without wakes).
func add_wake(source: Node3D, length: float, beam: float) -> int:
	return wake.add(source, length, beam) if wake else -1


## Another node or size for a wake (the ship's model changed).
func set_wake_source(id: int, source: Node3D, length: float, beam: float) -> void:
	if wake:
		wake.set_source(id, source, length, beam)


## The ship is gone: its wake stays on the sea and fades.
func release_wake(id: int) -> void:
	if wake:
		wake.release(id)


## True for a tile whose water bodies come from the OSM coastline (the sea).
static func is_sea_tile(tile: Node, sea_id := "coastline") -> bool:
	if not tile is MeshInstance3D or not tile.has_method(&"get_structural_metadata") or tile.get_table_count() == 0:
		return false
	var md: Dictionary = tile.get_structural_metadata()
	if not md.has("osm_id"):
		return false
	var ids = md["osm_id"].get_value()
	# A tile without values (null), one value, or a list of them
	if ids == null:
		return false
	if not (ids is Array or typeof(ids) >= TYPE_PACKED_BYTE_ARRAY):
		return str(ids) == sea_id
	for id in ids:
		if str(id) == sea_id:
			return true
	return false


# -------------------------------------------------------------------------------------------------

func _on_node_added(node: Node) -> void:
	if tileset and node.get_parent() == tileset:
		_check_tile.call_deferred(node)  # metadata and mesh are set by then


func _check_tile(tile: Node) -> void:
	if not is_instance_valid(tile) or not tile.is_inside_tree() or not is_sea_tile(tile, sea_osm_id):
		return
	var mi := tile as MeshInstance3D
	mi.material_override = material
	var id := mi.get_instance_id()
	if _sea_tiles.has(id):
		return
	_sea_tiles[id] = mi
	mi.tree_exiting.connect(_on_sea_tile_gone.bind(id), CONNECT_ONE_SHOT)
	if shore:
		shore.sea_tiles = get_sea_tiles()
		shore.mark_dirty()


func _on_sea_tile_gone(id: int) -> void:
	_sea_tiles.erase(id)
	if shore:
		shore.sea_tiles = get_sea_tiles()
		shore.mark_dirty()


func _make_cascades() -> void:
	cascades.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = 1234
	for i in cascade_lengths.size():
		var c := WaveCascadeParameters.new()
		c.tile_length = Vector2(cascade_lengths[i], cascade_lengths[i])
		c.displacement_scale = cascade_displacement[i] if i < cascade_displacement.size() else 0.5
		c.normal_scale = cascade_normal[i] if i < cascade_normal.size() else 0.5
		c.fetch_length = 150.0
		c.swell = 0.8
		c.spread = 0.25
		c.detail = 1.0
		c.whitecap = whitecap
		c.foam_amount = cascade_foam[i] if i < cascade_foam.size() else 0.0
		c.spectrum_seed = Vector2i(rng.randi_range(-10000, 10000), rng.randi_range(-10000, 10000))
		c.time = 120.0 + PI * i  # cascades out of phase
		# wavenumber of a wave 4 texels long in cascade j: 2 pi / (4 L_j / map_size)
		c.band_min = PI * map_size / (2.0 * cascade_lengths[i - 1]) if i > 0 else 0.0
		c.band_max = PI * map_size / (2.0 * cascade_lengths[i]) if i + 1 < cascade_lengths.size() else 1e9
		cascades.append(c)


func _setup_generator() -> void:
	generator = WaveGenerator.new()
	generator.map_size = map_size
	generator.init_gpu(maxi(2, cascades.size()))
	add_child(generator)
	_displacements.texture_rd_rid = generator.descriptors[&"displacement_map"].rid
	_normals.texture_rd_rid = generator.descriptors[&"normal_map"].rid
	material.set_shader_parameter(&"displacements", _displacements)
	material.set_shader_parameter(&"normals", _normals)
	material.set_shader_parameter(&"num_cascades", cascades.size())
	var scales := PackedVector4Array()
	for c in cascades:
		scales.append(Vector4(1.0 / c.tile_length.x, 1.0 / c.tile_length.y, c.displacement_scale, c.normal_scale))
	material.set_shader_parameter(&"map_scales", scales)


# -------------------------------------------------------------------------------------------------
# Pattern frame and wave mesh

## Every frame, before drawing: the pattern frame and the wave mesh around the camera's position on the sea.
func _update_frame() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null or georeference == null or not is_instance_valid(cam):
		return
	var to_engine := georeference.get_tx_ecef_to_engine().basis
	var o := PackedFloat64Array([georeference.get_ecef_x(), georeference.get_ecef_y(), georeference.get_ecef_z()])
	var off := to_engine.inverse() * cam.global_position  # small: float is enough
	var lla := GeoViewCamera.ecef_to_lla(o[0] + off.x, o[1] + off.y, o[2] + off.z)
	var now := Time.get_ticks_msec()
	if shore and now - _sea_height_at > 500:
		_sea_height_at = now
		var h := shore.sea_height_near(PackedFloat64Array([o[0] + off.x, o[1] + off.y, o[2] + off.z]))
		if not is_nan(h):
			_sea_height = h
	var h_sea := _sea_height if not is_nan(_sea_height) else 0.0
	var c := GeoViewCamera.lla_to_ecef(lla[0], lla[1], h_sea)
	var center := to_engine * Vector3(c[0] - o[0], c[1] - o[1], c[2] - o[2])
	# Pattern coordinates: Mercator scaled to metres at pattern_latitude (double here; the shader gets them relative
	# to `center`, and modulo each cascade's length)
	const A := 6378137.0
	const E2 := 0.00669437999014
	var lat := deg_to_rad(lla[0])
	var lon := deg_to_rad(lla[1])
	var c0 := cos(deg_to_rad(pattern_latitude))
	var w := 1.0 - E2 * sin(lat) * sin(lat)
	var px := c0 * A * lon
	var py := c0 * A * log(tan(PI / 4.0 + lat / 2.0))
	var scale := Vector2(c0 * sqrt(w) / cos(lat), c0 * w * sqrt(w) / ((1.0 - E2) * cos(lat)))
	var frame := ShoreField._enu_at(c)
	var east := (to_engine * frame[0]).normalized()
	var north := (to_engine * frame[1]).normalized()
	var up := (to_engine * frame[2]).normalized()
	material.set_shader_parameter(&"pattern_origin", center)
	material.set_shader_parameter(&"pattern_east", east)
	material.set_shader_parameter(&"pattern_north", north)
	material.set_shader_parameter(&"pattern_scale", scale)
	var offsets := PackedVector2Array()
	for i in cascades.size():
		var length := cascades[i].tile_length.x
		offsets.append(Vector2(fposmod(px, length), fposmod(py, length)))
	material.set_shader_parameter(&"cascade_offsets", offsets)
	material.set_shader_parameter(&"noise_offset", Vector2(fposmod(px, 64000.0), fposmod(py, 64000.0)))

	var above := lla[2] - h_sea
	var active := _mesh != null and wave_mesh and shore != null and shore.is_ready() and not is_nan(_sea_height) \
			and above < mesh_max_height and above > -5.0
	material.set_shader_parameter(&"mesh_active", active)
	if _mesh:
		_mesh.visible = active
	if not active:
		return
	var coarsest_step := mesh_spacing * pow(2.0, _mesh_levels + 1)
	material.set_shader_parameter(&"mesh_center", center)
	material.set_shader_parameter(&"mesh_height", h_sea)
	material.set_shader_parameter(&"mesh_up", up)
	material.set_shader_parameter(&"mesh_phase", Vector2(fposmod(px, coarsest_step), fposmod(py, coarsest_step)))
	material.set_shader_parameter(&"mesh_spacing", mesh_spacing)
	material.set_shader_parameter(&"mesh_radius", mesh_radius)


## Builds the ring mesh on a worker thread.
func _start_mesh() -> void:
	var m := mesh_resolution
	var levels := 1
	while m * mesh_spacing * pow(2.0, levels - 1) < mesh_radius * 1.3:  # the pattern scale can shrink it ~20 %
		levels += 1
	_mesh_levels = levels
	_mesh_job = {m = m, levels = levels, spacing = mesh_spacing}
	_mesh_task = WorkerThreadPool.add_task(_ring_job.bind(_mesh_job), false, "Ocean wave mesh")


## Worker thread: nested square rings, `m` quads from the centre to each ring's edge, the spacing doubling per ring
## (ring 0 is a full square). Vertex: position (x, 0, z) = (east, north) in pattern metres; UV = (ring, morph), morph
## rising from 0 at 70 % of the ring to 1 at 95 % (its outer edge matches the next ring).
static func _ring_job(job: Dictionary) -> void:
	var m: int = job.m
	var side := 2 * m + 1
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	for level in job.levels:
		var s: float = job.spacing * pow(2.0, level)
		var base := verts.size()
		for j in range(-m, m + 1):
			for i in range(-m, m + 1):
				verts.append(Vector3(i * s, 0.0, j * s))
				var cheb := maxi(absi(i), absi(j)) / float(m)
				uvs.append(Vector2(level, clampf((cheb - 0.7) / 0.25, 0.0, 1.0)))
		var hole := m / 2 if level > 0 else 0
		for j in range(-m, m):
			for i in range(-m, m):
				if i >= -hole and i < hole and j >= -hole and j < hole:
					continue
				var a := base + (j + m) * side + (i + m)
				# diagonals alternate (symmetric triangulation)
				if (i + j) & 1:
					idx.append_array([a, a + side, a + 1, a + 1, a + side, a + side + 1])
				else:
					idx.append_array([a, a + side, a + side + 1, a, a + side + 1, a + 1])
	job.verts = verts
	job.uvs = uvs
	job.idx = idx


func _finish_mesh() -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _mesh_job.verts
	arrays[Mesh.ARRAY_TEX_UV] = _mesh_job.uvs
	arrays[Mesh.ARRAY_INDEX] = _mesh_job.idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.custom_aabb = AABB(Vector3(-1e7, -1e7, -1e7), Vector3(2e7, 2e7, 2e7))  # placed by the shader: never culled
	_mesh_job = {}
	_mesh = MeshInstance3D.new()
	_mesh.name = "WaveMesh"
	_mesh.mesh = mesh
	_mesh.material_override = material
	_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mesh.set_instance_shader_parameter(&"wave_mesh", true)
	_mesh.visible = false
	add_child(_mesh)


func _apply_wind() -> void:
	var speed := sea_wind
	var from := wind_from
	if atmosphere:
		speed = maxf(speed, atmosphere.wind_speed)
		from = atmosphere.wind_direction
	var wind := Vector2(maxf(speed, 0.5), fposmod(from, 360.0))
	if absf(wind.x - _applied_wind.x) < 0.25 and absf(angle_difference(deg_to_rad(wind.y), deg_to_rad(_applied_wind.y))) < deg_to_rad(2.0):
		return
	_applied_wind = wind
	# waves travel downwind: bearing from + 180 (the spectrum's angle is a bearing in the UV east/north frame)
	var toward := fposmod(wind.y + 180.0 + direction_offset, 360.0)
	for i in cascades.size():
		cascades[i].wind_speed = wind.x * (cascade_wind[i] if i < cascade_wind.size() else 1.0)
		cascades[i].wind_direction = toward
	material.set_shader_parameter(&"sea_state", clampf((wind.x - 2.0) / 18.0, 0.0, 1.0))

