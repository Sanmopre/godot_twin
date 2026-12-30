extends RefCounted
## The lit windows of NightLights on facades whose windows are painted on: an additive pass (next_pass) over their material.

const Tiles := preload("tile_reader.gd")
const WINDOW_SHADER := preload("../night_windows.gdshader")

var _night: NightLights
var _facades := {} # StandardMaterial3D instance id -> [WeakRef to it, window ShaderMaterial or null (no windows)]
var _attached := false
var _given := [] # what the window materials have been told last


func _init(night: NightLights) -> void:
	_night = night


func is_empty() -> bool:
	return _facades.is_empty()


func add(node: MeshInstance3D) -> void:
	if node.mesh == null:
		return
	for s in node.mesh.get_surface_count():
		# Not the active material: while a tile fades in, that is a copy the fade throws away
		var m := node.mesh.surface_get_material(s) as StandardMaterial3D
		if m == null or _facades.has(m.get_instance_id()) or m.albedo_texture == null \
				or m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA \
				or not str(m.get_meta(&"surface_material", "")) in _night.window_surfaces: # (blended: grime on a wall)
			continue
		var glass := Tiles.glass_of(m.albedo_texture)
		if glass.share < 0.01:
			_facades[m.get_instance_id()] = [weakref(m), null]
			continue
		var windows := ShaderMaterial.new()
		windows.shader = WINDOW_SHADER
		windows.set_shader_parameter(&"glass_mask", glass.mask)
		windows.set_shader_parameter(&"uv_scale", Vector2(m.uv1_scale.x, m.uv1_scale.y))
		windows.set_shader_parameter(&"uv_offset", Vector2(m.uv1_offset.x, m.uv1_offset.y))
		windows.set_shader_parameter(&"grid", _night.window_grid)
		windows.set_shader_parameter(&"glass_fraction", glass.share)
		windows.render_priority = 1
		_facades[m.get_instance_id()] = [weakref(m), windows]
		_given.clear()
		if _attached:
			m.next_pass = windows


func attach(on: bool) -> void:
	_attached = on
	for id in _facades:
		var m: StandardMaterial3D = _facades[id][0].get_ref()
		var windows: ShaderMaterial = _facades[id][1]
		if m != null and windows != null and (on or m.next_pass == windows):
			m.next_pass = windows if on else null


func update(exposure: float, extinction: float) -> void:
	var on := _night.night > 0.0 and _night.enabled and _night.window_luminance > 0.0
	if on != _attached:
		attach(on)
	if not on:
		return
	var energy := minf(PI * _night.window_luminance * exposure, _night.window_max_display) * _night.night * _night.light_level(NightLights.WINDOWS)
	var now := [energy, _night.lit_fraction, _night.window_color, extinction, _night.areas.now()]
	if now == _given:
		return
	_given = now
	for id in _facades:
		var w: ShaderMaterial = _facades[id][1]
		if w == null:
			continue
		w.set_shader_parameter(&"energy", energy)
		w.set_shader_parameter(&"lit_fraction", _night.lit_fraction)
		w.set_shader_parameter(&"color", Vector3(_night.window_color.r, _night.window_color.g, _night.window_color.b))
		w.set_shader_parameter(&"extinction", extinction)
		_night.areas.give_to(w)


## Forgets the materials of tiles that are gone.
func prune() -> void:
	for id in _facades.keys():
		if _facades[id][0].get_ref() == null:
			_facades.erase(id)
