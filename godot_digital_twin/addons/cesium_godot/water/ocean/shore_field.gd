class_name ShoreField
extends Node
## Distance to the coast and to the nearest beach around the camera, for the surf of the ocean shader.
##
## The coastline is found on the sea tiles themselves: an open edge of a sea mesh (an edge of only one triangle) is
## either the coast or a cut between two sea tiles (or the edge of the sea data). Edges open in two loaded sea tiles
## are cuts. The others are told apart by a ray down a little outside the edge: another sea tile there, or the
## lowered sea floor (the fetcher's SEA_FLOOR_M (fetch_core), ~5 m under the water) = a cut; land, or a river or lake over land
## = coast. Where nothing is loaded (land out of view, a neighbouring sea tile not loaded yet) the edge is
## undecided and probed again every `retry_interval`, within the frame budget.
## A coast edge is a beach when the terrain's land-cover map (material meta "landcover_class_texture") says one of
## `beach_classes` (sand) just inside it; quays, moles, rocks and piers over sand are not. Only
## coast edges are drawn (black lines on white) into a SubViewport covering `extent` metres around the camera, over
## the sea tiles' own triangles (magenta: green 0 = sea), and a jump-flood compute pass turns them into the signed
## distance (m) from every pixel to the coast: positive on the sea, negative elsewhere (land, or no sea tile loaded). A second flood gives
## the distance to the nearest beach and the share of the open sea's waves that arrives there: none in harbour basins, behind
## moles and in front of walls (`shore_surf`: the surf). Unloaded tiles thus
## never make false coasts: they just have no surf until they load.
##
## Each tile is processed once, in its own east/north frame (cached MeshInstance2D), and placed in the field with a
## Transform2D. The field is redrawn when the camera has moved `recenter_distance` from its centre or the coastline
## changed (a redraw keeps the centre, a move snaps to the grid's pixels, so the distances never jump; the shader
## gets the new frame with the new texture). The sea tiles are drawn with their surface height, which the texture
## keeps beside the distance (on land: the nearest sea's), for the wave mesh. The texture and its frame (`shore_*` uniforms) go to `material`; the frame is re-expressed in engine
## coordinates every frame, since the floating origin moves. Needs the tileset's ray data (`build_ray_data`,
## queried with Cesium3DTileset.raycast) or its physics meshes (`create_physics_meshes`).

const JFA_SHADER := preload("shore_jfa.glsl")
const HEIGHT_BIAS := 8.0
const EARTH_RADIUS := 6371000.0
## Colours of the coast lines in the mask (multiplied: a wall stays a wall where a beach touches it).
const WALL := Color(0.0, 1.0, 1.0)
const BEACH := Color(0.6, 1.0, 1.0)

@export var georeference: CesiumGeoreference
@export var tileset: Cesium3DTileset
@export var material: ShaderMaterial
## Pixels per side of the field.
@export var size := 2048
## Metres per side of the field.
@export var extent := 8192.0
## Rebuild when the camera is this far (m) from the field's centre.
@export var recenter_distance := 1500.0
## Seconds between two rebuilds at most.
@export var min_rebuild_interval := 0.5
## Distances are clamped to this (m): beyond it there is no surf anyway.
@export var max_distance := 1000.0
## Milliseconds per frame spent finding the coastline of newly loaded sea tiles.
@export var budget_ms := 3.0
## How far outside an open edge the terrain is probed (m).
@export var probe_distance := 25.0
## Terrain above (sea surface - this) at the probe = land (the sea floor is ~5.3 m under the surface).
@export var land_threshold := 2.5
## Seconds before probing undecided edges again (land beside them not loaded yet, e.g. behind the camera).
@export var retry_interval := 1.0
## Land-cover classes of a beach (classes.yaml of the tileset generator: 10 = sand, beaches, dunes).
@export var beach_classes := PackedInt32Array([10])
## Surf reaches this far from a beach at most (m).
@export var surf_reach := 220.0
## A direction counts as open sea with this much water in it (m).
@export var open_sea_fetch := 1000.0

## Sea tiles (MeshInstance3D) to use; kept by Ocean.
var sea_tiles: Array[MeshInstance3D] = []

var _viewport: SubViewport
var _tiles := {}  # tile instance id -> _TileCoast
## Open edges of all tiles, by position (ECEF, 5 cm): how many tiles have it open. An edge open in two tiles is a
## cut between them, not the coast, and needs no probe.
var _open_edges := {}
## Centre and axes (ECEF) of the mask being drawn, and of the field the material samples: they change together with
## the field's content, when the flood of the new mask runs (until then the shader keeps the old frame).
var _center_ecef := PackedFloat64Array()
var _east_ecef := Vector3.ZERO
var _north_ecef := Vector3.ZERO
var _field_center := PackedFloat64Array()
var _field_east := Vector3.ZERO
var _field_north := Vector3.ZERO
## Sea heights are drawn into the mask as (height - _height_ref + HEIGHT_BIAS), small numbers that half floats keep to mm.
var _height_ref := 0.0
var _fill_material: ShaderMaterial
var _coast_material: CanvasItemMaterial
var _dirty := true
var _last_build_ms := -100000
var _pending_flood := false
var _ready_field := false
var _warned_no_physics := false
var _orphan_tasks: Array[int] = []  # tasks of tiles that left before their job finished

# RenderingDevice state (main device, so the result can be sampled by the material)
var _rd: RenderingDevice
var _shader: RID
var _pipeline: RID
var _sampler: RID
var _seeds: Array[RID] = []
var _distance: RID
var _surf: RID
var _surf_blur: RID
var _sets: Array[RID] = []
var _mask_rd := RID()
var _distance_texture: Texture2DRD
var _surf_texture: Texture2DRD
var _class_maps := {}  # terrain tile instance id -> _ClassMap (null: it has none)


## The land-cover classes of a terrain tile on the CPU, and where a point of the tile lies in their map.
class _ClassMap:
	var image: Image
	var u: Vector4  # u = dot(u, (point in the tile's space, 1)), so v
	var v: Vector4

	func at(p: Vector3) -> int:
		return at_uv(Vector2(u.dot(Vector4(p.x, p.y, p.z, 1.0)), v.dot(Vector4(p.x, p.y, p.z, 1.0))))

	func at_uv(uv: Vector2) -> int:
		var x := clampi(int(uv.x * image.get_width()), 0, image.get_width() - 1)
		var y := clampi(int(uv.y * image.get_height()), 0, image.get_height() - 1)
		return roundi(image.get_pixel(x, y).r * 255.0)


## The coastline of one sea tile, in the east/north frame at `origin` (ECEF, the georeference origin when the tile
## was first seen). Edge data is kept relative to `origin` in ECEF, so it survives floating-origin moves.
class _TileCoast:
	var origin: PackedFloat64Array
	var east: Vector3
	var north: Vector3
	var up: Vector3
	var node: MeshInstance2D
	## The tile's sea triangles (tile frame), drawn under the coast lines.
	var fill: MeshInstance2D
	## Ellipsoidal height (m) of the sea surface, NAN until the tile's job is done.
	var sea_height := NAN
	## Undecided edges: [probe point, edge end a, edge end b] (ECEF offsets from origin), flattened, and their keys.
	var pending: PackedVector3Array = []
	var pending_keys: Array = []
	## Keys of all its open edges (released when the tile goes).
	var keys: Array = []
	var retry_at_ms := 0
	## Open-edge extraction running on a worker thread (-1: done) and its in/out data.
	var task_id := -1
	var job := {}
	## Coast segments in the tile frame (metres east/north), flattened pairs.
	var coast: PackedVector2Array = []
	## Per coast segment: 1 = beach.
	var beach: PackedByteArray = []
	var coast_drawn := 0


func _ready() -> void:
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(size, size)
	_viewport.disable_3d = true
	_viewport.transparent_bg = false
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_viewport.use_hdr_2d = true  # float mask: the sea heights in blue
	add_child(_viewport)
	# Sea triangles: red 1, green 0 (= sea), blue the sea surface's height (UV.x: ellipsoidal metres)
	var fill_shader := Shader.new()
	fill_shader.code = """shader_type canvas_item;
render_mode unshaded;
uniform float height_ref;
void fragment() { COLOR = vec4(1.0, 0.0, UV.x - height_ref + %.1f, 1.0); }
""" % HEIGHT_BIAS
	_fill_material = ShaderMaterial.new()
	_fill_material.shader = fill_shader
	# Coast lines multiply: red 0 (= coast; a beach: between 0 and 0.5, WALL and BEACH), green and blue (sea and its height) kept
	_coast_material = CanvasItemMaterial.new()
	_coast_material.blend_mode = CanvasItemMaterial.BLEND_MODE_MUL
	var bg := ColorRect.new()
	bg.color = Color.WHITE
	bg.size = Vector2(size, size)
	_viewport.add_child(bg)
	_init_compute()
	RenderingServer.frame_pre_draw.connect(_update_uniforms)


func _exit_tree() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_update_uniforms):
		RenderingServer.frame_pre_draw.disconnect(_update_uniforms)
	for id in _tiles:
		if _tiles[id].task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(_tiles[id].task_id)
	for task in _orphan_tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_orphan_tasks.clear()
	if material:
		material.set_shader_parameter(&"shore_enabled", false)
		material.set_shader_parameter(&"shore_distance", null)
		material.set_shader_parameter(&"shore_surf", null)
	if _distance_texture:
		_distance_texture.texture_rd_rid = RID()
	if _surf_texture:
		_surf_texture.texture_rd_rid = RID()
	if _rd == null:
		return
	for rid in _sets + _seeds + [_distance, _surf, _surf_blur, _pipeline, _shader, _sampler]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_sets.clear()
	_seeds.clear()


## Asks for a rebuild (the set of sea tiles changed).
func mark_dirty() -> void:
	_dirty = true


func is_ready() -> bool:
	return _ready_field


## Number of coast segments found so far (for tests).
func coast_segment_count() -> int:
	var n := 0
	for id in _tiles:
		n += _tiles[id].coast.size() / 2
	return n


## Number of those that are beaches (for tests).
func beach_segment_count() -> int:
	var n := 0
	for id in _tiles:
		n += _tiles[id].beach.count(1)
	return n


## Number of open edges still waiting for terrain (for tests).
func pending_edge_count() -> int:
	var n := 0
	for id in _tiles:
		n += _tiles[id].pending.size() / 3
	return n


## Ellipsoidal height (m) of the sea surface at the sea tile nearest to an ECEF point; NAN without one.
func sea_height_near(ecef: PackedFloat64Array) -> float:
	var best := INF
	var h := NAN
	for id in _tiles:
		var tc: _TileCoast = _tiles[id]
		if is_nan(tc.sea_height):
			continue
		var d := Vector3(tc.origin[0] - ecef[0], tc.origin[1] - ecef[1], tc.origin[2] - ecef[2]).length_squared()
		if d < best:
			best = d
			h = tc.sea_height
	return h


## Signed distance to the coast (m, positive on the sea) at an ECEF point, read back from the GPU (slow: for tests and
## tools). NAN outside the field.
func distance_at_ecef(ecef: PackedFloat64Array) -> float:
	return _field_at_ecef(ecef, 0)


## Ellipsoidal height (m) of the sea surface in the field at an ECEF point (the nearest sea tile's off the sea), read
## back from the GPU (slow: for tests and tools). NAN outside the field.
func field_height_at_ecef(ecef: PackedFloat64Array) -> float:
	return _field_at_ecef(ecef, 1)


## The surf at an ECEF point: x the distance to the nearest beach (m, positive on the sea), y the share (0..1) of the open
## sea's waves that breaks there. Read back from the GPU (slow: for tests and tools). NAN outside the field.
func surf_at_ecef(ecef: PackedFloat64Array) -> Vector2:
	var px := _pixel_at_ecef(ecef)
	if px.x < 0:
		return Vector2(NAN, NAN)
	var data := _rd.texture_get_data(_surf, 0)
	var at := (px.y * size + px.x) * 4
	return Vector2(data.decode_half(at), data.decode_half(at + 2))


func _field_at_ecef(ecef: PackedFloat64Array, channel: int) -> float:
	var px := _pixel_at_ecef(ecef)
	if px.x < 0:
		return NAN
	var data := _rd.texture_get_data(_distance, 0)
	return data.decode_float(((px.y * size + px.x) * 2 + channel) * 4)


## The field's pixel at an ECEF point; (-1, -1) outside it.
func _pixel_at_ecef(ecef: PackedFloat64Array) -> Vector2i:
	if not _ready_field:
		return Vector2i(-1, -1)
	var d := Vector3(ecef[0] - _field_center[0], ecef[1] - _field_center[1], ecef[2] - _field_center[2])
	var px := Vector2(d.dot(_field_east), -d.dot(_field_north)) / extent * size + Vector2(size, size) * 0.5
	if px.x < 0 or px.y < 0 or px.x >= size or px.y >= size:
		return Vector2i(-1, -1)
	return Vector2i(px)


func _process(_delta: float) -> void:
	if georeference == null or material == null or _rd == null:
		return
	if _pending_flood:
		_pending_flood = false
		_flood()
		_ready_field = true
		material.set_shader_parameter(&"shore_enabled", true)
	_update_tiles()
	var now := Time.get_ticks_msec()
	if now - _last_build_ms < min_rebuild_interval * 1000.0:
		return
	var origin := _origin()
	var moved := _center_ecef.is_empty() or Vector3(origin[0] - _center_ecef[0], origin[1] - _center_ecef[1],
			origin[2] - _center_ecef[2]).length() > recenter_distance
	if moved or _dirty:
		_last_build_ms = now
		_dirty = false
		# a redraw keeps the centre; a move is a whole number of pixels: the grid stays where it was on the ground, so
		# the distances (wave fronts, where the wave mesh ends) do not jump with each rebuild
		_build_mask(_snapped_center(origin) if moved else _center_ecef)


# -------------------------------------------------------------------------------------------------
# Coastline

## Drops tiles that left, takes in new ones and probes undecided edges, within the frame budget.
func _update_tiles() -> void:
	var start := Time.get_ticks_usec()
	var live := {}
	for tile in sea_tiles:
		if is_instance_valid(tile) and tile.is_inside_tree():
			live[tile.get_instance_id()] = tile
	for id in _tiles.keys():
		if not live.has(id):
			var gone: _TileCoast = _tiles[id]
			gone.node.queue_free()  # and its fill
			if gone.task_id >= 0:
				_orphan_tasks.append(gone.task_id)
			for key in gone.keys:
				var n: int = _open_edges.get(key, 0) - 1
				if n <= 0:
					_open_edges.erase(key)
				else:
					_open_edges[key] = n
			_tiles.erase(id)
			_dirty = true
	for i in range(_orphan_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_orphan_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_orphan_tasks[i])
			_orphan_tasks.remove_at(i)
	var now := Time.get_ticks_msec()
	for id in live:
		if Time.get_ticks_usec() - start > budget_ms * 1000.0:
			return
		var tc: _TileCoast = _tiles.get(id)
		if tc == null:
			tc = _make_tile(live[id])
			_tiles[id] = tc
		if tc.task_id >= 0:
			if not WorkerThreadPool.is_task_completed(tc.task_id):
				continue
			WorkerThreadPool.wait_for_task_completion(tc.task_id)
			tc.task_id = -1
			_take_job(tc)
		if tc.pending.is_empty() or now < tc.retry_at_ms:
			continue
		_probe(tc, start)
		if tc.coast.size() != tc.coast_drawn:
			_draw_tile(tc)
			_dirty = true


## Collects the open edges of a tile mesh (to be probed).
func _make_tile(tile: MeshInstance3D) -> _TileCoast:
	var tc := _TileCoast.new()
	tc.origin = _origin()
	var frame := _enu_at(tc.origin)
	tc.east = frame[0]
	tc.north = frame[1]
	tc.up = frame[2]
	tc.node = MeshInstance2D.new()
	tc.node.material = _coast_material
	tc.node.z_index = 1  # coast lines over every tile's sea
	_viewport.add_child(tc.node)
	tc.fill = MeshInstance2D.new()
	tc.fill.material = _fill_material
	tc.fill.use_parent_material = false
	tc.fill.z_index = -1
	tc.node.add_child(tc.fill)
	if tile.mesh == null or tile.mesh.get_surface_count() == 0:
		return tc
	# The triangles are fetched here; finding their open edges (a few hundred ms for a big tile in GDScript) runs on
	# a worker thread, on plain data. Tiles with ray data give them without reading the mesh back from the
	# RenderingServer (Mesh.get_faces: 10-40 ms for a sea tile).
	var faces := PackedVector3Array()
	if tile.has_method(&"get_ray_faces"):
		faces = tile.get_ray_faces()
	if faces.is_empty():
		faces = tile.mesh.get_faces()
	tc.job = {
		faces = faces,
		xf = tile.global_transform,
		# engine = basis * (ecef - origin): ecef - origin = basis^-1 * engine (small vectors, float32 is enough)
		inv = georeference.get_tx_ecef_to_engine().basis.inverse(),
		origin = tc.origin,
		origin_height = GeoViewCamera.ecef_to_lla(tc.origin[0], tc.origin[1], tc.origin[2])[2],
		east = tc.east,
		north = tc.north,
		up = tc.up,
		probe_distance = probe_distance,
	}
	tc.task_id = WorkerThreadPool.add_task(_open_edges_job.bind(tc.job), false, "ShoreField open edges")
	return tc


## Worker thread: the open edges of a tile (edges of exactly one triangle, vertices matched to the centimetre),
## each with its probe point (outside, in the surface) and its position key. Fills job.pending / job.keys.
static func _open_edges_job(job: Dictionary) -> void:
	var faces: PackedVector3Array = job.faces
	var xf: Transform3D = job.xf
	var inv: Basis = job.inv
	var up: Vector3 = job.up
	var probe_distance: float = job.probe_distance
	var pts := PackedVector3Array()
	pts.resize(faces.size())
	var east: Vector3 = job.east
	var north: Vector3 = job.north
	var fill := PackedVector2Array()
	fill.resize(faces.size())
	var heights := PackedVector2Array()  # UV.x: ellipsoidal height of the vertex
	heights.resize(faces.size())
	var h0: float = job.origin_height
	for i in faces.size():
		pts[i] = inv * (xf * faces[i])
		fill[i] = Vector2(pts[i].dot(east), pts[i].dot(north))
		var u := pts[i].dot(up)
		heights[i] = Vector2(h0 + u + (pts[i].length_squared() - u * u) / (2.0 * EARTH_RADIUS), 0.0)
	job.fill = fill
	job.heights = heights
	var edges := {}  # key -> [count, a, b, opposite vertex]
	for t in range(0, pts.size(), 3):
		for k in 3:
			var a := pts[t + k]
			var b := pts[t + (k + 1) % 3]
			var ka := Vector3i((a * 100.0).round())
			var kb := Vector3i((b * 100.0).round())
			var key := [ka, kb] if (ka.x < kb.x or (ka.x == kb.x and (ka.y < kb.y or (ka.y == kb.y and ka.z < kb.z)))) else [kb, ka]
			var e = edges.get(key)
			if e == null:
				edges[key] = [1, a, b, pts[t + (k + 2) % 3]]
			else:
				e[0] += 1
	var pending := PackedVector3Array()
	var keys := []
	for key in edges:
		var e: Array = edges[key]
		if e[0] != 1:
			continue
		var a: Vector3 = e[1]
		var b: Vector3 = e[2]
		var c: Vector3 = e[3]
		var m := (a + b) * 0.5
		var out := (b - a).cross(up)
		if out.length_squared() < 1e-8:
			continue
		out = out.normalized()
		if out.dot(m - c) < 0.0:
			out = -out
		pending.append(m + out * probe_distance)
		pending.append(a)
		pending.append(b)
		keys.append(_global_key(job.origin, a, b))
	job.pending = pending
	job.keys = keys
	job.erase(&"faces")


## Main thread: registers a finished job's open edges.
func _take_job(tc: _TileCoast) -> void:
	tc.pending = tc.job.get(&"pending", PackedVector3Array())
	tc.pending_keys = tc.job.get(&"keys", [])
	tc.keys = tc.pending_keys.duplicate()
	for key in tc.keys:
		_open_edges[key] = _open_edges.get(key, 0) + 1
	var fill: PackedVector2Array = tc.job.get(&"fill", PackedVector2Array())
	if fill.size() >= 3:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = fill
		arrays[Mesh.ARRAY_TEX_UV] = tc.job.heights
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		tc.fill.mesh = mesh
		tc.sea_height = tc.job.heights[0].x
		_dirty = true
	tc.job = {}


## Position key of an edge, the same in every tile: its ends in ECEF, to 5 cm, in a fixed order.
static func _global_key(origin: PackedFloat64Array, a: Vector3, b: Vector3) -> Array:
	var ka := [roundi((origin[0] + a.x) * 20.0), roundi((origin[1] + a.y) * 20.0), roundi((origin[2] + a.z) * 20.0)]
	var kb := [roundi((origin[0] + b.x) * 20.0), roundi((origin[1] + b.y) * 20.0), roundi((origin[2] + b.z) * 20.0)]
	return ka + kb if ka < kb else kb + ka


## Probes the tile's undecided edges until the frame budget runs out.
func _probe(tc: _TileCoast, start_us: int) -> void:
	var space := georeference.get_world_3d().direct_space_state
	var basis := georeference.get_tx_ecef_to_engine().basis
	var o := _origin()
	var shift := Vector3(tc.origin[0] - o[0], tc.origin[1] - o[1], tc.origin[2] - o[2])
	var up_e := (basis * tc.up).normalized()
	var query := PhysicsRayQueryParameters3D.new()
	query.hit_back_faces = true
	var left := PackedVector3Array()
	var left_keys := []
	var i := 0
	var undecided := false
	while i < tc.pending.size():
		if Time.get_ticks_usec() - start_us > budget_ms * 1000.0:
			left.append_array(tc.pending.slice(i))
			left_keys.append_array(tc.pending_keys.slice(i / 3))
			break
		var key = tc.pending_keys[i / 3]
		if _open_edges.get(key, 0) >= 2:
			i += 3  # shared with another loaded sea tile: a cut
			continue
		var probe := basis * (tc.pending[i] + shift)
		var a := tc.pending[i + 1]
		var b := tc.pending[i + 2]
		var edge_h := (basis * ((a + b) * 0.5 + shift)).dot(up_e)
		var h = _terrain_height(space, query, probe, up_e)
		if h == null:
			left.append(tc.pending[i])
			left.append(a)
			left.append(b)
			left_keys.append(key)
			undecided = true
		elif is_finite(float(h)) and float(h) - edge_h > -land_threshold:
			tc.coast.append(Vector2(a.dot(tc.east), a.dot(tc.north)))
			tc.coast.append(Vector2(b.dot(tc.east), b.dot(tc.north)))
			tc.beach.append(1 if _is_beach(basis * ((a + b) * 0.5 + shift), probe, up_e) else 0)
		i += 3
	tc.pending = left
	tc.pending_keys = left_keys
	if undecided:
		tc.retry_at_ms = Time.get_ticks_msec() + int(retry_interval * 1000.0)


## Height (along up_e, engine space) of the terrain under `p`, through rivers and lakes; -INF on another sea tile
## (open sea); null where nothing is loaded.
func _terrain_height(space: PhysicsDirectSpaceState3D, query: PhysicsRayQueryParameters3D, p: Vector3, up_e: Vector3) -> Variant:
	if tileset and tileset.build_ray_data:
		return _terrain_height_rays(p, up_e)
	query.from = p + up_e * 300.0
	query.to = p - up_e * 300.0
	var exclude: Array[RID] = []
	for attempt in 6:
		query.exclude = exclude
		var hit := space.intersect_ray(query)
		if hit.is_empty():
			if not _warned_no_physics and tileset and not tileset.create_physics_meshes:
				_warned_no_physics = true
				push_warning("ShoreField: the tileset has neither ray data (build_ray_data) nor physics meshes (create_physics_meshes): no surf")
			return null
		var tile: MeshInstance3D = null
		if hit.collider is Node:
			tile = (hit.collider as Node).get_parent() as MeshInstance3D
		if tile and tile.material_override == material:
			return -INF  # sea
		if tile and _is_water_tile(tile):
			exclude.append(hit.rid)
			continue
		return (hit.position as Vector3).dot(up_e)
	return null


## _terrain_height with Cesium3DTileset.raycast (no physics).
func _terrain_height_rays(p: Vector3, up_e: Vector3) -> Variant:
	var exclude := []
	for attempt in 6:
		var hit: Dictionary = tileset.raycast(p + up_e * 300.0, p - up_e * 300.0, exclude)
		if hit.is_empty():
			return null
		var tile := hit.tile as MeshInstance3D
		if tile.material_override == material:
			return -INF  # sea
		if _is_water_tile(tile):
			exclude.append(tile)
			continue
		return (hit.position as Vector3).dot(up_e)
	return null


## True when the ground from the coast edge at `edge` to the probe point `probe` is mostly sand (`beach_classes`). What stands
## on it (a quay, a building) is hit first and has no land-cover map: not a beach.
func _is_beach(edge: Vector3, probe: Vector3, up_e: Vector3) -> bool:
	if tileset == null or not tileset.build_ray_data:
		return false
	var sand := 0
	for f in [0.15, 0.35, 0.65, 1.0]:
		var p := edge.lerp(probe, f)
		var exclude := []
		for attempt in 4:
			var hit: Dictionary = tileset.raycast(p + up_e * 300.0, p - up_e * 300.0, exclude)
			if hit.is_empty():
				break
			var tile := hit.tile as MeshInstance3D
			if _is_water_tile(tile):
				exclude.append(tile)
				continue
			var map := _class_map(tile)
			if map:
				var c: int = map.at_uv(hit.uv) if hit.has("uv") else map.at(tile.global_transform.affine_inverse() * (hit.position as Vector3))
				if beach_classes.has(c):
					sand += 1
			break
	return sand >= 2


## The land-cover map of a terrain tile, read once (null: the tile has none).
func _class_map(tile: MeshInstance3D) -> _ClassMap:
	var id := tile.get_instance_id()
	if _class_maps.has(id):
		return _class_maps[id]
	var map: _ClassMap = null
	for s in (tile.mesh.get_surface_count() if tile.mesh else 0):
		var m := tile.mesh.surface_get_material(s)
		if m == null or not m.has_meta(&"landcover_class_texture"):
			continue
		var arrays := tile.mesh.surface_get_arrays(s)
		if arrays[Mesh.ARRAY_TEX_UV] == null:
			continue
		var image := (m.get_meta(&"landcover_class_texture") as Texture2D).get_image()
		if image == null:
			continue
		if image.is_compressed():
			image.decompress()
		map = _ClassMap.new()
		map.image = image
		var fit := _fit_uv(arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_TEX_UV])
		map.u = fit[0]
		map.v = fit[1]
		break
	_class_maps[id] = map
	tile.tree_exiting.connect(_forget_class_map.bind(id), CONNECT_ONE_SHOT)
	return map


func _forget_class_map(id: int) -> void:
	_class_maps.erase(id)


## The affine maps from a terrain tile's vertices to u and to v (least squares; the texture lies flat over the tile).
static func _fit_uv(vertices: PackedVector3Array, uvs: PackedVector2Array) -> Array[Vector4]:
	var mean := Vector3.ZERO
	var mean_uv := Vector2.ZERO
	for i in vertices.size():
		mean += vertices[i] / vertices.size()
		mean_uv += uvs[i] / uvs.size()
	var ata := Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	var bu := Vector3.ZERO
	var bv := Vector3.ZERO
	for i in vertices.size():
		var d := vertices[i] - mean
		ata.x += d * d.x
		ata.y += d * d.y
		ata.z += d * d.z
		bu += d * (uvs[i].x - mean_uv.x)
		bv += d * (uvs[i].y - mean_uv.y)
	var e := (ata.x.x + ata.y.y + ata.z.z) * 1e-5 + 1e-9  # a level tile says nothing about the vertical
	ata.x.x += e
	ata.y.y += e
	ata.z.z += e
	var inv := ata.inverse()
	var u := inv * bu
	var v := inv * bv
	return [Vector4(u.x, u.y, u.z, mean_uv.x - u.dot(mean)), Vector4(v.x, v.y, v.z, mean_uv.y - v.dot(mean))]


func _is_water_tile(tile: MeshInstance3D) -> bool:
	if tile.material_override == material:
		return true
	if tileset and tileset.water_material and tile.mesh and tile.mesh.get_surface_count() > 0:
		return tile.get_active_material(0) == tileset.water_material
	return false


## Coast segments as thin quads (1.5 field pixels wide), in the tile frame.
func _draw_tile(tc: _TileCoast) -> void:
	tc.coast_drawn = tc.coast.size()
	var half := extent / size * 0.75
	var verts := PackedVector2Array()
	var colors := PackedColorArray()
	for i in range(0, tc.coast.size(), 2):
		var a := tc.coast[i]
		var b := tc.coast[i + 1]
		var d := b - a
		if d.length_squared() < 1e-6:
			continue
		var n := d.orthogonal().normalized() * half
		var t := d.normalized() * half
		a -= t
		b += t
		verts.append_array([a - n, b - n, b + n, a - n, b + n, a + n])
		var c := BEACH if tc.beach[i / 2] else WALL
		colors.append_array([c, c, c, c, c, c])
	var mesh := ArrayMesh.new()
	if not verts.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_COLOR] = colors
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	tc.node.mesh = mesh


# -------------------------------------------------------------------------------------------------
# Field

func _build_mask(center: PackedFloat64Array) -> void:
	_center_ecef = center
	var h := sea_height_near(center)
	_height_ref = h if not is_nan(h) else _height_ref
	_fill_material.set_shader_parameter(&"height_ref", _height_ref)
	var frame := _enu_at(center)
	_east_ecef = frame[0]
	_north_ecef = frame[1]
	var scale := size / extent
	var half := size * 0.5
	# Tile frame -> field pixels (tangent planes a few km apart: affine to well under a pixel)
	for id in _tiles:
		var tc: _TileCoast = _tiles[id]
		var off := Vector3(tc.origin[0] - center[0], tc.origin[1] - center[1], tc.origin[2] - center[2])
		tc.node.transform = Transform2D(
				Vector2(tc.east.dot(_east_ecef), -tc.east.dot(_north_ecef)) * scale,
				Vector2(tc.north.dot(_east_ecef), -tc.north.dot(_north_ecef)) * scale,
				Vector2(off.dot(_east_ecef) * scale + half, -off.dot(_north_ecef) * scale + half))
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	# The mask is drawn with this frame; flood it in the next one.
	await RenderingServer.frame_post_draw
	_pending_flood = true


## `to`, moved within the tangent plane to the nearest whole pixel of the current field's grid.
func _snapped_center(to: PackedFloat64Array) -> PackedFloat64Array:
	if _center_ecef.is_empty():
		return to
	var d := Vector3(to[0] - _center_ecef[0], to[1] - _center_ecef[1], to[2] - _center_ecef[2])
	var px := extent / size
	var up := _east_ecef.cross(_north_ecef)
	var off := _east_ecef * (roundf(d.dot(_east_ecef) / px) * px) + _north_ecef * (roundf(d.dot(_north_ecef) / px) * px) \
			+ up * d.dot(up)
	return PackedFloat64Array([_center_ecef[0] + off.x, _center_ecef[1] + off.y, _center_ecef[2] + off.z])


func _origin() -> PackedFloat64Array:
	return PackedFloat64Array([georeference.get_ecef_x(), georeference.get_ecef_y(), georeference.get_ecef_z()])


func _ecef_to_engine(e: PackedFloat64Array) -> Vector3:
	var basis := georeference.get_tx_ecef_to_engine().basis
	return basis * Vector3(e[0] - georeference.get_ecef_x(), e[1] - georeference.get_ecef_y(), e[2] - georeference.get_ecef_z())


## Before drawing, after every node has moved (floating origin): the field's frame in engine space.
func _update_uniforms() -> void:
	if not _ready_field or georeference == null or material == null:
		return
	var basis := georeference.get_tx_ecef_to_engine().basis
	material.set_shader_parameter(&"shore_center", _ecef_to_engine(_field_center))
	material.set_shader_parameter(&"shore_east", (basis * _field_east).normalized())
	material.set_shader_parameter(&"shore_north", (basis * _field_north).normalized())
	material.set_shader_parameter(&"shore_extent", extent)


## Unit east, north and up (ECEF) at an ECEF point.
static func _enu_at(ecef: PackedFloat64Array) -> Array[Vector3]:
	var lla := GeoViewCamera.ecef_to_lla(ecef[0], ecef[1], ecef[2])
	var lat := deg_to_rad(lla[0])
	var lon := deg_to_rad(lla[1])
	return [Vector3(-sin(lon), cos(lon), 0.0), Vector3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat)),
			Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))]


# -------------------------------------------------------------------------------------------------
# Jump flooding on the GPU

func _init_compute() -> void:
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		push_warning("ShoreField: no RenderingDevice (Compatibility renderer?): no surf")
		return
	var spirv: RDShaderSPIRV = JFA_SHADER.get_spirv()
	_shader = _rd.shader_create_from_spirv(spirv)
	_pipeline = _rd.compute_pipeline_create(_shader)
	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	_sampler = _rd.sampler_create(ss)

	var fmt := RDTextureFormat.new()
	fmt.width = size
	fmt.height = size
	fmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SINT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	for i in 2:
		_seeds.append(_rd.texture_create(fmt, RDTextureView.new()))
	var dfmt := RDTextureFormat.new()
	dfmt.width = size
	dfmt.height = size
	dfmt.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT  # signed distance, sea height
	dfmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	var init := PackedFloat32Array()
	init.resize(size * size * 2)
	init.fill(-max_distance)  # no sea until the first flood (its heights are unused)
	_distance = _rd.texture_create(dfmt, RDTextureView.new(), [init.to_byte_array()])
	_distance_texture = Texture2DRD.new()
	_distance_texture.texture_rd_rid = _distance
	dfmt.format = RenderingDevice.DATA_FORMAT_R16G16_SFLOAT  # distance to the beach, surf
	var no_surf := PackedByteArray()
	no_surf.resize(size * size * 4)
	no_surf.fill(0)
	_surf = _rd.texture_create(dfmt, RDTextureView.new(), [no_surf])
	_surf_blur = _rd.texture_create(dfmt, RDTextureView.new())
	_surf_texture = Texture2DRD.new()
	_surf_texture.texture_rd_rid = _surf
	if material:
		material.set_shader_parameter(&"shore_distance", _distance_texture)
		material.set_shader_parameter(&"shore_surf", _surf_texture)


func _make_sets(mask_rd: RID) -> void:
	for rid in _sets:
		if rid.is_valid():
			_rd.free_rid(rid)
	_sets.clear()
	for i in 2:
		var mask := RDUniform.new()
		mask.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		mask.binding = 0
		mask.add_id(_sampler)
		mask.add_id(mask_rd)
		var s_in := RDUniform.new()
		s_in.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		s_in.binding = 1
		s_in.add_id(_seeds[i])
		var s_out := RDUniform.new()
		s_out.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		s_out.binding = 2
		s_out.add_id(_seeds[1 - i])
		var dist := RDUniform.new()
		dist.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		dist.binding = 3
		dist.add_id(_distance)
		var surf := RDUniform.new()
		surf.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		surf.binding = 4
		surf.add_id(_surf)
		var blur := RDUniform.new()
		blur.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		blur.binding = 5
		blur.add_id(_surf_blur)
		_sets.append(_rd.uniform_set_create([mask, s_in, s_out, dist, surf, blur], _shader, 0))


func _flood() -> void:
	var mask_rd := RenderingServer.texture_get_rd_texture(_viewport.get_texture().get_rid())
	if not mask_rd.is_valid():
		return
	if mask_rd != _mask_rd or _sets.is_empty():
		_mask_rd = mask_rd
		_make_sets(mask_rd)
	var groups := ceili(size / 16.0)
	var px_size := extent / size
	var cl := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(cl, _pipeline)
	var current := 0
	_dispatch(cl, current, 0, 0, px_size, groups)  # seeds from the mask: set 0 writes seeds[1]
	current = 1
	var step := size / 2
	while step >= 1:
		_rd.compute_list_add_barrier(cl)
		_dispatch(cl, current, 1, step, px_size, groups)  # reads seeds[current], writes seeds[1 - current]
		current = 1 - current
		step /= 2
	for mode in [2, 3, 4, 5]:  # distance, surf, its blur along x and y
		_rd.compute_list_add_barrier(cl)
		_dispatch(cl, current, mode, 0, px_size, groups)
	_rd.compute_list_end()
	# the material samples the new field from this frame on, in the mask's frame
	_field_center = _center_ecef
	_field_east = _east_ecef
	_field_north = _north_ecef


func _dispatch(cl: int, set_index: int, mode: int, step: int, px_size: float, groups: int) -> void:
	var pc := PackedByteArray()
	pc.resize(32)
	pc.encode_s32(0, mode)
	pc.encode_s32(4, step)
	pc.encode_float(8, px_size)
	pc.encode_float(12, max_distance)
	pc.encode_float(16, _height_ref)
	pc.encode_float(20, HEIGHT_BIAS)
	pc.encode_float(24, surf_reach)
	pc.encode_float(28, open_sea_fetch)
	_rd.compute_list_bind_uniform_set(cl, _sets[set_index], 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch(cl, groups, groups, 1)
