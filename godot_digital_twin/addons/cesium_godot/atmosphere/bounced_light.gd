class_name BouncedLight
extends Node
## Bounced light and real reflections around the camera, for scenes of any size with a floating origin.
##
## The surroundings of the camera are drawn a few times, one small picture a frame, from the sun, from above, from four
## sides (for two boxes: 192 m and 768 m wide) and all around the camera. Compute shaders turn the pictures into boxes
## of voxels (what is solid, and how bright), and follow rays from a grid of probes through them: how much of the sky
## each place sees, and the light that sunlit walls and paving give back, from every side. Because the pictures already
## have the bounced light of the time before, light bounces again each time.
##
## The picture around the camera (a mirror, with distances) is what smooth surfaces reflect: windows show the street in
## front of them, also what is behind the camera.
##
## The materials of the tiles keep their StandardMaterial3D; only the shader behind them gets a few lines more, which
## write IRRADIANCE and RADIANCE. The open sky stays the engine's. Beyond the far box everything is as without this node.
##
## Nothing is baked and nothing depends on world coordinates: probes keep their place on the ground (an anchor in
## Earth-centred coordinates) while the origin moves. Pictures are only taken again when the camera has moved on, the
## light has changed or tiles have loaded.
##
## Needs Forward+. Without a RenderingDevice (headless, Compatibility) the node does nothing.

const Shaders := preload("bounced_light_shaders.gd")
const Capture := preload("bounced_light_capture.gd")

## Cameras in this group help to choose tiles (GeoViews): the surroundings must be there also behind the camera.
const TILE_VIEWS := &"geo_tile_views"
const GLOBALS := {
	&"bounced_light_frame": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"bounced_light_near": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"bounced_light_far": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"bounced_light_scale": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"bounced_light_mirror_places": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"bounced_light_probes": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D,
	&"bounced_light_mirrors": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY,
}
## Directions and up vectors of a mirror's faces (the same as RIGHT and UP in the MIRROR shader).
const FACES := [[Vector3.RIGHT, Vector3.UP], [Vector3.LEFT, Vector3.UP], [Vector3.UP, Vector3.BACK],
		[Vector3.DOWN, Vector3.BACK], [Vector3.BACK, Vector3.UP], [Vector3.FORWARD, Vector3.UP]]
## Size of a voxel in the near and the far box (m).
const VOXEL := [1.0, 4.0]
## Slices of probes traced per frame (of 96), for a volume.
const SLICES := 8
const SPREADS := 8

@export var atmosphere: Atmosphere
@export var georeference: Node3D
## The tileset whose materials get bounced light, and whose tiles are kept loaded around the camera.
@export var tileset: Node3D
## The camera the light is worked out around; empty: the current one of the viewport.
@export var camera: Camera3D
@export var enabled := true:
	set(value):
		enabled = value
		if is_node_ready():
			_apply_enabled()
## 1 = as it is in reality, 0 = none.
@export_range(0.0, 1.0) var strength := 1.0
## Reflections of the surroundings in smooth surfaces.
@export var reflections := true
## The camera has to move this far for new pictures (m); more when it is high up.
@export_range(1.0, 50.0) var mirror_distance := 4.0
@export_range(4.0, 60.0) var volume_distance := 16.0
## Degrees that the sun moves until the light is worked out again.
@export_range(0.05, 10.0) var sun_step := 0.5
## Seconds in which new light takes the place of the old.
@export_range(0.0, 5.0) var blend_seconds := 0.6

## For tests and the debug panel: how often the light was worked out, materials with bounced light.
var updates := 0
var material_count := 0
var busy := false

var _rd: RenderingDevice
var _active := false
var _viewport: SubViewport
var _eye: Camera3D
var _effects: Array[Capture] = []
var _environment: Environment
var _tile_view: SubViewport
var _tile_camera: Camera3D

# Anchor: where the axes of the probes are fixed to the ground. ECEF of its origin (doubles) and its axes in ECEF
var _anchor_ecef := PackedFloat64Array()
var _anchor_basis := Basis.IDENTITY
var _to_engine := Transform3D.IDENTITY

# One update: a queue of steps, one a frame
var _steps: Array[Callable] = []
var _pending_step := Callable() # what to do with the picture drawn in the last frame
var _corners := [Vector3.INF, Vector3.INF] # of the volumes being worked out
var _shown_corners := [Vector3.INF, Vector3.INF]
var _views := [[], []]
var _capture_exposure := 1.0
var _probe_exposure := 1.0
var _mirrors: Array[Dictionary] = [] # newest first: layer, place, exposure, age
var _mirror_next := 0
var _blend := 1.0
var _again := 0
var _last := {}
var _quiet := 0.0
var _since := 1e9

# Materials: StandardMaterial3D instance id -> {ref: WeakRef, glass, own: Godot's shader, state: _shader_state for it}
var _materials := {}
var _asked: Array[int] = [] # materials whose shader is on its way (_ask_shader)
var _shaders := {} # code -> Shader
var _check := 0

# Render thread
var _pipelines := {}
var _textures := {}
var _sampler := RID()
var _linear := RID()
var _view_buffers: Array[RID] = []
var _probes_texture: Texture3DRD
var _mirrors_texture: Texture2DArrayRD
static var _globals_added := false


func _ready() -> void:
	add_to_group(&"bounced_light")
	add_to_group(&"_native_shader_source_visualizer") # see _ask_shader
	process_priority = 130 # after GeoViews (50), Atmosphere (110) and NightLights (115)
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return
	_probes_texture = Texture3DRD.new()
	_mirrors_texture = Texture2DArrayRD.new()
	RenderingServer.call_on_render_thread(_create_gpu_resources)
	RenderingServer.force_sync()
	if not _globals_added:
		_globals_added = true
		for key in GLOBALS:
			RenderingServer.global_shader_parameter_add(key, GLOBALS[key], _global_default(key))
	RenderingServer.global_shader_parameter_set(&"bounced_light_probes", _probes_texture.get_rid())
	RenderingServer.global_shader_parameter_set(&"bounced_light_mirrors", _mirrors_texture.get_rid())
	_make_cameras()
	_active = true
	get_tree().node_added.connect(_on_node_added)
	if tileset != null and tileset.has_signal(&"material_copied"):
		tileset.connect(&"material_copied", _on_material_copied)
	_scan.call_deferred()
	_apply_enabled()


func _global_default(key: StringName) -> Variant:
	match GLOBALS[key]:
		RenderingServer.GLOBAL_VAR_TYPE_MAT4:
			return Projection(Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO)
		RenderingServer.GLOBAL_VAR_TYPE_VEC4:
			return Vector4.ZERO
	return RID()


func _exit_tree() -> void:
	if not _active:
		return
	_active = false
	RenderingServer.global_shader_parameter_set(&"bounced_light_scale", Vector4.ZERO)
	RenderingServer.global_shader_parameter_set(&"bounced_light_near", Vector4.ZERO)
	RenderingServer.global_shader_parameter_set(&"bounced_light_far", Vector4.ZERO)
	_restore_materials()
	RenderingServer.call_on_render_thread(_free_gpu_resources)


func is_active() -> bool:
	return _active and enabled


func _apply_enabled() -> void:
	if not _active:
		return
	if enabled:
		_last.clear()
	else:
		_steps.clear()
		_pending_step = Callable()
		busy = false
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_restore_materials()


## The light is worked out again, as soon as what is running has finished.
func refresh() -> void:
	_last.clear()


# --- Materials ----------------------------------------------------------------------------

func _scan() -> void:
	var root: Node = tileset if tileset != null else get_tree().root
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		_on_node_added(n)


func _on_node_added(node: Node) -> void:
	if not (node is MeshInstance3D or node is MultiMeshInstance3D):
		return
	if tileset != null and not TileBuildings.is_part_of(tileset, node):
		return
	_add_materials.call_deferred(node)


func _add_materials(node: GeometryInstance3D) -> void:
	if not is_instance_valid(node):
		return
	var mesh: Mesh = null
	if node is MultiMeshInstance3D:
		mesh = (node as MultiMeshInstance3D).multimesh.mesh if (node as MultiMeshInstance3D).multimesh != null else null
	elif node is MeshInstance3D:
		mesh = (node as MeshInstance3D).mesh
	add_material(node.material_override)
	if mesh == null:
		return
	for s in mesh.get_surface_count():
		add_material(mesh.surface_get_material(s))
		if node is MeshInstance3D and s < (node as MeshInstance3D).get_surface_override_material_count():
			add_material((node as MeshInstance3D).get_surface_override_material(s))


## A copy that the tileset made of one of its materials (to fade a tile in or out).
func _on_material_copied(copy: Material) -> void:
	add_material(copy)


## `material` gets bounced light and reflections (a lit StandardMaterial3D; others are left as they are).
func add_material(material: Material) -> void:
	var m := material as BaseMaterial3D
	if m == null or _materials.has(m.get_instance_id()) or m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		return
	var entry := {"ref": weakref(m), "glass": _is_glass(m), "own": RID(), "state": -1}
	_materials[m.get_instance_id()] = entry
	if enabled:
		_ask_shader(m, entry)


## Panes, and pictures of a room or a shop's display with the pane painted on: textured, very smooth and not a metal.
static func _is_glass(m: BaseMaterial3D) -> bool:
	return str(m.get_meta(&"surface_material", "")) == "glass" \
			or (m.albedo_texture != null and m.roughness <= 0.06 and m.metallic < 0.1)


## What decides the shader of a tile's StandardMaterial3D and may change while it is in use.
static func _shader_state(m: BaseMaterial3D) -> int:
	return int(m.emission_enabled) | m.transparency << 1 | m.distance_fade_mode << 4 | m.shading_mode << 7


## The shader that Godot made for a StandardMaterial3D is not in the API. inspect_native_shader_code() hands it to the
## nodes of a group (in the editor, the window that shows it), at the end of the frame, in the order of the calls.
func _ask_shader(m: BaseMaterial3D, entry: Dictionary) -> void:
	entry.state = _shader_state(m)
	_asked.append(m.get_instance_id())
	m.inspect_native_shader_code()


func _inspect_shader(own: RID) -> void:
	if _asked.is_empty():
		return
	var entry: Dictionary = _materials.get(_asked.pop_front(), {})
	var m: BaseMaterial3D = entry.ref.get_ref() if not entry.is_empty() else null
	if m == null or not own.is_valid() or not is_active():
		return
	entry.own = own
	var code := RenderingServer.shader_get_code(own)
	var key := ("glass:" if entry.glass else "") + code
	if not _shaders.has(key):
		var patched := Shaders.with_bounced_light(code, entry.glass)
		var made: Shader = null
		if patched != "":
			made = Shader.new()
			made.code = patched
		_shaders[key] = made
	if _shaders[key] != null:
		RenderingServer.material_set_shader(m.get_rid(), (_shaders[key] as Shader).get_rid())


## Materials that got another shader since (a lamp that starts to glow) are given bounced light again.
func _check_materials() -> void:
	material_count = _materials.size()
	for id in _materials.keys():
		var entry: Dictionary = _materials[id]
		var m: BaseMaterial3D = entry.ref.get_ref()
		if m == null:
			_materials.erase(id)
		elif entry.state != _shader_state(m):
			_ask_shader(m, entry)


func _restore_materials() -> void:
	for id in _materials:
		var entry: Dictionary = _materials[id]
		var m: BaseMaterial3D = entry.ref.get_ref()
		if m != null and entry.state == _shader_state(m) and (entry.own as RID).is_valid():
			RenderingServer.material_set_shader(m.get_rid(), entry.own)
		entry.own = RID()
		entry.state = -1


# --- Cameras ------------------------------------------------------------------------------

func _make_cameras() -> void:
	_viewport = SubViewport.new()
	_viewport.name = "Capture"
	_viewport.size = Vector2i(Shaders.VIEW_SIZE, Shaders.VIEW_SIZE)
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_viewport.positional_shadow_atlas_size = 0
	_viewport.gui_disable_input = true
	_viewport.set_meta(&"own_render_settings", true)
	_eye = Camera3D.new()
	_effects = [Capture.new(false), Capture.new(true)]
	var compositor := Compositor.new()
	compositor.compositor_effects = [_effects[0], _effects[1]]
	_eye.compositor = compositor
	_viewport.add_child(_eye)
	add_child(_viewport)
	_eye.current = true
	if tileset != null:
		# Never drawn: it only chooses tiles, from above
		_tile_view = SubViewport.new()
		_tile_view.name = "TilesAround"
		_tile_view.size = Vector2i(640, 640)
		_tile_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_tile_view.set_meta(&"own_render_settings", true)
		_tile_camera = Camera3D.new()
		_tile_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
		_tile_camera.size = Shaders.VOXELS.x * VOXEL[0]
		_tile_camera.near = 1.0
		_tile_camera.far = 1000.0
		_tile_view.add_child(_tile_camera)
		add_child(_tile_view)
		_tile_camera.current = true
		add_to_group(TILE_VIEWS)


## For GeoViews: the cameras that need tiles without drawing them, per tileset.
func tile_views() -> Dictionary:
	if not is_active() or tileset == null or _tile_camera == null:
		return {}
	var eye := _camera()
	if eye == null or _height_above_ground(eye) > 250.0:
		return {}
	_tile_camera.global_transform = Transform3D(Basis(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP), eye.global_position + Vector3.UP * 400.0)
	return {tileset: [_tile_camera]}


func _camera() -> Camera3D:
	if camera != null and is_instance_valid(camera) and camera.is_inside_tree():
		return camera
	return get_viewport().get_camera_3d()


func _height_above_ground(eye: Camera3D) -> float:
	if &"terrain_height" in eye and &"height" in eye:
		var ground: float = eye.get(&"terrain_height")
		if not is_nan(ground):
			return maxf(float(eye.get(&"height")) - ground, 0.0)
	return 2.0


# --- The frame of the probes --------------------------------------------------------------

func _ecef() -> PackedFloat64Array:
	return PackedFloat64Array([georeference.get(&"ecefX"), georeference.get(&"ecefY"), georeference.get(&"ecefZ")])


func _update_frame() -> void:
	if georeference == null:
		_to_engine = Transform3D.IDENTITY
		return
	var here := _ecef()
	var turn: Basis = georeference.get_tx_ecef_to_engine().basis
	var offset := Vector3.ZERO
	if not _anchor_ecef.is_empty():
		offset = Vector3(_anchor_ecef[0] - here[0], _anchor_ecef[1] - here[1], _anchor_ecef[2] - here[2])
	if _anchor_ecef.is_empty() or offset.length() > 4000.0:
		_anchor_ecef = here
		_anchor_basis = turn.inverse()
		offset = Vector3.ZERO
		_shown_corners = [Vector3.INF, Vector3.INF]
		_mirrors.clear()
		_steps.clear()
		_pending_step = Callable()
		busy = false
		_last.clear()
	_to_engine = Transform3D((turn * _anchor_basis).orthonormalized(), turn * offset)


# --- Per frame ----------------------------------------------------------------------------

func _process(delta: float) -> void:
	if not is_active() or not RenderingServer.render_loop_enabled:
		return
	var eye := _camera()
	if eye == null or eye.get_world_3d() == null:
		return
	_check += 1
	if _check % 3 == 0:
		_check_materials()
	_update_frame()
	var place := _to_engine.affine_inverse() * eye.global_position
	_since += delta
	# The picture ordered in the last frame has been drawn
	if _pending_step.is_valid():
		_pending_step.call()
		_pending_step = Callable()
	if _steps.is_empty() and busy:
		busy = false
	if not busy:
		_start_if_needed(eye, place, delta)
	if not _steps.is_empty():
		(_steps.pop_front() as Callable).call()
	_update_blend(delta)
	_publish(delta)


func _start_if_needed(eye: Camera3D, place: Vector3, delta: float) -> void:
	var high := _height_above_ground(eye)
	var sun := _light_direction()
	var night := _night()
	var tiles := _tiles_shown()
	_quiet = _quiet + delta if tiles == _last.get(&"tiles_now", -1) else 0.0
	_last[&"tiles_now"] = tiles
	var first: bool = not _last.has(&"near")
	var moved := first or place.distance_to(_last.near) > maxf(volume_distance, high * 0.2)
	var light: bool = first or sun.angle_to(_last.sun) > deg_to_rad(sun_step) or absf(night - float(_last.night)) > 0.08 \
			or absf(_sun_share() - float(_last.sun_share)) > 0.15
	# While tiles load: now and then; once more when they are all there
	var loaded: bool = not first and tiles != _last.tiles and (_quiet > 0.5 or _since > 5.0)
	var mirror: bool = reflections and (first or place.distance_to(_last.mirror) > maxf(mirror_distance, high * 0.15))
	if _again > 0 and not (moved or light or loaded):
		_again -= 1
		_start(eye, place, high, true, false)
	elif moved or light or loaded:
		_again = 2 if light or loaded else 1
		_last[&"tiles"] = tiles
		_last[&"sun"] = sun
		_last[&"night"] = night
		_last[&"sun_share"] = _sun_share()
		_start(eye, place, high, true, reflections)
	elif mirror:
		_start(eye, place, high, false, true)


func _start(eye: Camera3D, place: Vector3, high: float, volumes: bool, mirror: bool) -> void:
	busy = true
	_since = 0.0
	_prepare_environment(eye)
	_capture_exposure = _exposure()
	if mirror:
		_last[&"mirror"] = place
		for i in 6:
			_steps.append(_draw_face.bind(i, place))
	elif not _last.has(&"mirror"):
		_last[&"mirror"] = place
	if not volumes:
		return
	_last[&"near"] = place
	for v in 2:
		# On the grid of the probes, so that they stay where they are when the box moves; most of the box is above ground
		var step: float = VOXEL[v] * Shaders.PROBE_STEP
		var size: Vector3 = Vector3(Shaders.VOXELS) * VOXEL[v]
		var ground := place.y - minf(high, size.y * 0.5)
		var corner := Vector3(place.x - size.x * 0.5, ground - size.y * 0.2, place.z - size.z * 0.5)
		_corners[v] = (corner / step).round() * step
		_views[v] = _view_places(_corners[v] + size * 0.5, size)
		for i in Shaders.VIEWS:
			if not (_views[v][i] as Dictionary).is_empty():
				_steps.append(_draw_view.bind(v, i))
	for v in 2:
		_steps.append(_voxelise.bind(v))
	for v in 2:
		for s in range(0, Shaders.PROBES.z, SLICES):
			_steps.append(_trace.bind(v, s))
	_steps.append(_finish)


## Where the pictures of a box are taken from: the sun (or the moon), above, four sides.
func _view_places(centre: Vector3, size: Vector3) -> Array:
	var result := []
	var sun := _light_direction()
	var directions := [sun, Vector3.UP]
	for i in 4:
		var a := TAU * (i + 0.5) / 4.0 + 0.3
		directions.append(Vector3(cos(a), 1.0, sin(a)).normalized())
	for i in directions.size():
		var d: Vector3 = directions[i]
		if d.y < 0.02:
			result.append({})
			continue
		var up := Vector3.FORWARD if absf(d.y) > 0.99 else Vector3.UP
		var axes := Basis.looking_at(-d, up)
		var half := Vector3.ZERO
		for k in 3:
			var axis: Vector3 = axes[k].abs()
			half[k] = axis.dot(size * 0.5)
		var side := maxf(half.x, half.y)
		# The sun's picture also has what shades the box from outside
		var back := half.z + (size.x if i == 0 else 0.0)
		result.append({"at": Transform3D(axes, centre + d * back), "half": side, "far": back + half.z})
	return result


func _prepare_environment(eye: Camera3D) -> void:
	var source := eye.environment
	if source == null and eye.get_world_3d() != null:
		source = eye.get_world_3d().environment
	if source == null and atmosphere != null and atmosphere.world_environment != null:
		source = atmosphere.world_environment.environment
	_environment = source.duplicate() if source != null else Environment.new()
	for effect in [&"ssao_enabled", &"ssil_enabled", &"ssr_enabled", &"glow_enabled", &"sdfgi_enabled", &"fog_enabled",
			&"volumetric_fog_enabled", &"adjustment_enabled"]:
		_environment.set(effect, false)
	_environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_eye.environment = _environment
	_eye.cull_mask = eye.cull_mask


func _draw_view(volume: int, index: int) -> void:
	var view: Dictionary = _views[volume][index]
	_eye.projection = Camera3D.PROJECTION_ORTHOGONAL
	_eye.size = view.half * 2.0
	_eye.near = 0.05
	_eye.far = view.far
	_draw(view.at, &"views_near" if volume == 0 else &"views_far", index, false)


func _draw_face(face: int, place: Vector3) -> void:
	_eye.projection = Camera3D.PROJECTION_PERSPECTIVE
	_eye.fov = 90.0
	_eye.near = 0.1
	_eye.far = 4000.0
	_draw(Transform3D(Basis.looking_at(FACES[face][0], FACES[face][1]), place), &"faces", face, true)
	if face == 5:
		_pending_step = _make_mirror.bind(place)


func _draw(at: Transform3D, texture: StringName, layer: int, radial: bool) -> void:
	_eye.global_transform = _to_engine * at
	RenderingServer.call_on_render_thread(_set_capture_target.bind(texture, layer, radial))
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


func _make_mirror(place: Vector3) -> void:
	var layer := _mirror_next
	_mirror_next = (_mirror_next + 1) % Shaders.MIRRORS
	for i in range(_mirrors.size() - 1, -1, -1):
		if _mirrors[i].layer == layer:
			_mirrors.remove_at(i)
	_mirrors.push_front({"layer": layer, "place": place, "exposure": _capture_exposure, "age": 0.0})
	RenderingServer.call_on_render_thread(_dispatch_mirror.bind(layer))


func _voxelise(volume: int) -> void:
	var corner: Vector3 = _corners[volume]
	var data := PackedFloat32Array([corner.x, corner.y, corner.z, VOXEL[volume]])
	if reflections and not _mirrors.is_empty():
		var m := _mirrors[0]
		data.append_array([m.place.x, m.place.y, m.place.z, float(m.layer)])
	else:
		data.append_array([0.0, 0.0, 0.0, -1.0])
	for view: Dictionary in _views[volume]:
		if view.is_empty():
			data.append_array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
			continue
		var at: Transform3D = view.at
		var x := at.basis.x / float(view.half)
		var y := at.basis.y / float(view.half)
		var z := -at.basis.z
		data.append_array([at.origin.x, at.origin.y, at.origin.z, 1.0, x.x, x.y, x.z, 0.0, y.x, y.y, y.z, 0.0, z.x, z.y, z.z, 0.0])
	if not _mirrors.is_empty():
		data[8 + 7] = _capture_exposure / float(_mirrors[0].exposure) # right.w of the first view
	RenderingServer.call_on_render_thread(_dispatch_voxels.bind(volume, data.to_byte_array()))


func _trace(volume: int, slice: int) -> void:
	var a: Vector3 = _corners[0]
	var b: Vector3 = _corners[1]
	var push := PackedFloat32Array([a.x, a.y, a.z, VOXEL[0], b.x, b.y, b.z, VOXEL[1]]).to_byte_array()
	push.append_array(PackedInt32Array([volume, slice, Shaders.PROBE_STEP, Shaders.RAYS]).to_byte_array())
	RenderingServer.call_on_render_thread(_dispatch_trace.bind(push))


func _finish() -> void:
	var push := PackedInt32Array()
	for v in 2:
		var had: bool = (_shown_corners[v] as Vector3).is_finite()
		var moved := Vector3i.ZERO
		if had:
			moved = Vector3i(((_corners[v] - _shown_corners[v]) / (VOXEL[v] * Shaders.PROBE_STEP)).round())
		push.append_array([moved.x, moved.y, moved.z, 1 if had else 0])
	_shown_corners = _corners.duplicate()
	RenderingServer.call_on_render_thread(_dispatch_finish)
	_blend_push = push
	_blend_scale = _capture_exposure / _probe_exposure
	_probe_exposure = _capture_exposure
	_blend = 0.0
	updates += 1


var _blend_push := PackedInt32Array()
var _blend_scale := 1.0


func _update_blend(delta: float) -> void:
	if _blend >= 1.0 or _blend_push.is_empty():
		return
	_blend = 1.0 if blend_seconds <= 0.0 else minf(_blend + maxf(delta, 0.001) / blend_seconds, 1.0)
	var push := _blend_push.to_byte_array()
	push.append_array(PackedFloat32Array([smoothstep(0.0, 1.0, _blend), _blend_scale, 0.0, 0.0]).to_byte_array())
	RenderingServer.call_on_render_thread(_dispatch_blend.bind(push))


func _publish(delta: float) -> void:
	var frame := _to_engine.affine_inverse()
	RenderingServer.global_shader_parameter_set(&"bounced_light_frame", Projection(frame))
	for v in 2:
		var c: Vector3 = _shown_corners[v]
		RenderingServer.global_shader_parameter_set([&"bounced_light_near", &"bounced_light_far"][v],
				Vector4(c.x, c.y, c.z, VOXEL[v] * Shaders.PROBE_STEP) if c.is_finite() else Vector4.ZERO)
	var exposure := _exposure()
	var places := [Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO]
	var layers := 0
	var newest := 1.0
	if reflections:
		for i in _mirrors.size():
			var m := _mirrors[i]
			m.age += delta
			places[i] = Vector4(m.place.x, m.place.y, m.place.z, exposure / m.exposure)
			layers |= m.layer << (i * 2)
		if _mirrors.size() > 1 and blend_seconds > 0.0:
			newest = clampf(_mirrors[0].age / blend_seconds, 0.0, 1.0)
	RenderingServer.global_shader_parameter_set(&"bounced_light_mirror_places", Projection(places[0], places[1], places[2], places[3]))
	RenderingServer.global_shader_parameter_set(&"bounced_light_scale", Vector4(exposure / _probe_exposure, strength, newest, layers))


## What the brightness of the pictures goes with: the exposure, and the clouds before the sun (what sunlit walls give
## back is most of the light, the rest is from the sky).
func _exposure() -> float:
	return maxf(atmosphere.exposure, 1e-12) * lerpf(0.3, 1.0, _sun_share()) if atmosphere != null else 1.0


func _sun_share() -> float:
	return atmosphere.cloud_sun_share if atmosphere != null else 1.0


## Towards the sun, or the moon at night, in the frame of the probes.
func _light_direction() -> Vector3:
	var d := Vector3.UP
	if atmosphere != null and atmosphere.celestial_lights != null:
		d = atmosphere.celestial_lights.sun_direction
		if d.y < 0.0:
			d = atmosphere.celestial_lights.moon_direction
	else:
		for light in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
			d = (light as DirectionalLight3D).global_basis.z
			break
	return (_to_engine.basis.inverse() * d).normalized()


func _night() -> float:
	var lights := get_tree().get_first_node_in_group(&"night_lights")
	return lights.night if lights != null else 0.0


func _tiles_shown() -> int:
	if tileset == null or not tileset.has_method(&"get_frame_stats"):
		return 0
	return int(tileset.get_frame_stats().get("tiles_rendered", 0))


# --- Render thread ------------------------------------------------------------------------

func _set_capture_target(texture: StringName, layer: int, radial: bool) -> void:
	for effect in _effects:
		effect.set_target(_textures.get(texture, RID()), layer, radial)


func _create_gpu_resources() -> void:
	var state := RDSamplerState.new()
	_sampler = _rd.sampler_create(state)
	state = RDSamplerState.new()
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	_linear = _rd.sampler_create(state)
	for shader in [[&"mirror", Shaders.MIRROR], [&"mirror_mip", Shaders.MIRROR_MIP], [&"voxelise", Shaders.VOXELISE],
			[&"spread", Shaders.SPREAD], [&"trace", Shaders.TRACE], [&"repair", Shaders.REPAIR], [&"blend", Shaders.BLEND]]:
		var source := RDShaderSource.new()
		source.source_compute = shader[1]
		var spirv := _rd.shader_compile_spirv_from_source(source)
		if spirv.compile_error_compute != "":
			push_error("BouncedLight: shader %s failed to compile:\n%s" % [shader[0], spirv.compile_error_compute])
			continue
		var rid := _rd.shader_create_from_spirv(spirv, "bounced_light_" + shader[0])
		_pipelines[shader[0]] = [rid, _rd.compute_pipeline_create(rid)]
	var view := Vector3i(Shaders.VIEW_SIZE, Shaders.VIEW_SIZE, 1)
	_texture(&"views_near", view, Shaders.VIEWS)
	_texture(&"views_far", view, Shaders.VIEWS)
	_texture(&"faces", Vector3i(Shaders.FACE_SIZE, Shaders.FACE_SIZE, 1), 6)
	_texture(&"mirrors", Vector3i(Shaders.MIRROR_SIZE, Shaders.MIRROR_SIZE, 1), Shaders.MIRRORS, Shaders.MIRROR_MIPS)
	for v in [&"voxels_near", &"voxels_far", &"voxels_scratch"]:
		_texture(v, Shaders.VOXELS, 0)
	var probes := Vector3i(Shaders.PROBES.x, Shaders.PROBES.y, Shaders.PROBES.z * 4 * Shaders.VOLUMES)
	for v in [&"probes_raw", &"probes_new", &"probes_old", &"probes"]:
		_texture(v, probes, 0)
	for v in 2:
		_view_buffers.append(_rd.storage_buffer_create((8 + 16 * Shaders.VIEWS) * 4))
	_probes_texture.texture_rd_rid = _textures[&"probes"]
	_mirrors_texture.texture_rd_rid = _textures[&"mirrors"]


## layers 0: a 3D texture.
func _texture(key: StringName, size: Vector3i, layers: int, mips := 1) -> void:
	var f := RDTextureFormat.new()
	f.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	f.width = size.x
	f.height = size.y
	f.depth = size.z
	f.mipmaps = mips
	f.texture_type = RenderingDevice.TEXTURE_TYPE_3D if layers == 0 else RenderingDevice.TEXTURE_TYPE_2D_ARRAY
	f.array_layers = maxi(layers, 1)
	f.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	_textures[key] = _rd.texture_create(f, RDTextureView.new())
	_rd.texture_clear(_textures[key], Color(0, 0, 0, 0), 0, mips, 0, maxi(layers, 1))


func _free_gpu_resources() -> void:
	_probes_texture.texture_rd_rid = RID()
	_mirrors_texture.texture_rd_rid = RID()
	for key in _slices:
		if _rd.texture_is_valid(_slices[key]):
			_rd.free_rid(_slices[key])
	for key in _textures:
		_rd.free_rid(_textures[key])
	for key in _pipelines:
		_rd.free_rid(_pipelines[key][0]) # its pipeline goes with it
	for rid in _view_buffers + [_sampler, _linear]:
		_rd.free_rid(rid)
	_textures.clear()
	_pipelines.clear()


## uniforms: [RID of a storage image], [sampler, texture] or [buffer, null]
func _dispatch(pipeline: StringName, uniforms: Array, groups: Vector3i, push := PackedByteArray()) -> void:
	if not _pipelines.has(pipeline):
		return
	var list_of: Array[RDUniform] = []
	for i in uniforms.size():
		var u := RDUniform.new()
		u.binding = i
		var given: Array = uniforms[i]
		if given.size() == 1:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
			u.add_id(given[0])
		elif given[1] == null:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
			u.add_id(given[0])
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(given[0])
			u.add_id(given[1])
		list_of.append(u)
	var shader: RID = _pipelines[pipeline][0]
	var uniform_set := UniformSetCacheRD.get_cache(shader, 0, list_of)
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[pipeline][1])
	_rd.compute_list_bind_uniform_set(list, uniform_set, 0)
	if not push.is_empty():
		_rd.compute_list_set_push_constant(list, push, push.size())
	_rd.compute_list_dispatch(list, groups.x, groups.y, groups.z)
	_rd.compute_list_end()


var _slices := {}


func _slice(layer: int, mip: int) -> RID:
	var key := layer * 16 + mip
	if not _slices.has(key):
		_slices[key] = _rd.texture_create_shared_from_slice(RDTextureView.new(), _textures[&"mirrors"], layer, mip)
	return _slices[key]


func _dispatch_mirror(layer: int) -> void:
	var side := Shaders.MIRROR_SIZE
	_dispatch(&"mirror", [[_linear, _textures[&"faces"]], [_slice(layer, 0)]], Vector3i(side / 8, side / 8, 1))
	for mip in range(1, Shaders.MIRROR_MIPS):
		side /= 2
		_dispatch(&"mirror_mip", [[_linear, _slice(layer, mip - 1)], [_slice(layer, mip)]], Vector3i(ceili(side / 8.0), ceili(side / 8.0), 1))


func _dispatch_voxels(volume: int, views: PackedByteArray) -> void:
	_rd.buffer_update(_view_buffers[volume], 0, views.size(), views)
	var voxels: RID = _textures[[&"voxels_near", &"voxels_far"][volume]]
	var scratch: RID = _textures[&"voxels_scratch"]
	var groups := Shaders.VOXELS / 4
	_dispatch(&"voxelise", [[_sampler, _textures[[&"views_near", &"views_far"][volume]]], [_sampler, _textures[&"mirrors"]],
			[voxels], [_view_buffers[volume], null]], groups)
	for i in SPREADS / 2:
		_dispatch(&"spread", [[voxels], [scratch]], groups)
		_dispatch(&"spread", [[scratch], [voxels]], groups)


func _dispatch_trace(push: PackedByteArray) -> void:
	_dispatch(&"trace", [[_sampler, _textures[&"voxels_near"]], [_sampler, _textures[&"voxels_far"]], [_textures[&"probes_raw"]]],
			Vector3i(Shaders.PROBES.x / 4, Shaders.PROBES.y / 4, SLICES), push)


func _dispatch_finish() -> void:
	var groups := Shaders.PROBES / 4
	for volume in 2:
		_dispatch(&"repair", [[_textures[&"probes_raw"]], [_textures[&"probes_new"]]], groups, PackedInt32Array([volume, 0, 0, 0]).to_byte_array())
	for volume in 2:
		_dispatch(&"repair", [[_textures[&"probes_new"]], [_textures[&"probes_raw"]]], groups, PackedInt32Array([volume, 1, 0, 0]).to_byte_array())
	var size := Vector3(Shaders.PROBES.x, Shaders.PROBES.y, Shaders.PROBES.z * 4 * Shaders.VOLUMES)
	_rd.texture_copy(_textures[&"probes_raw"], _textures[&"probes_new"], Vector3.ZERO, Vector3.ZERO, size, 0, 0, 0, 0)
	_rd.texture_copy(_textures[&"probes"], _textures[&"probes_old"], Vector3.ZERO, Vector3.ZERO, size, 0, 0, 0, 0)


func _dispatch_blend(push: PackedByteArray) -> void:
	_dispatch(&"blend", [[_textures[&"probes_old"]], [_textures[&"probes_new"]], [_textures[&"probes"]]],
			Vector3i(Shaders.PROBES.x / 4, Shaders.PROBES.y / 4, Shaders.PROBES.z * 4 * Shaders.VOLUMES / 4), push)
