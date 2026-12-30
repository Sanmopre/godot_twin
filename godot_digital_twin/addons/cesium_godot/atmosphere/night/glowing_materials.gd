extends RefCounted
## What glows by itself in NightLights: the heads of lamps, the rooms of detailed buildings, lit signs and shop windows. Their
## materials are shared by the city, so where an area is dark their meshes are given copies that do not glow.

const Tiles := preload("tile_reader.gd")

var _night: NightLights
var _lamps := {} # StandardMaterial3D instance id -> WeakRef
var _rooms := {} # StandardMaterial3D instance id -> [WeakRef, share of lit windows from which on it is lit]
var _signs := {} # StandardMaterial3D instance id -> [WeakRef, its own emission energy]
var _nodes := {} # instance id of the meshes and batches with such a material -> node
var _with_copies := [] # WeakRefs of the materials and meshes that have a dark copy (in their metadata)
var _dark := false


func _init(night: NightLights) -> void:
	_night = night


func lamp_material_count() -> int:
	return _lamps.size()


func groups() -> Array:
	return _rooms.values().map(func(r: Array) -> Object: return r[0].get_ref()).filter(func(m: Object) -> bool: return m != null).map(
			func(m: Object) -> String: return m.get_meta(&"light_group", NightLights.WINDOWS))


## The head of a lamp in `node`.
func add_lamp(m: StandardMaterial3D, node: GeometryInstance3D) -> void:
	_lamps[m.get_instance_id()] = weakref(m)
	_nodes[node.get_instance_id()] = node


func is_lamp_lit(m: Material) -> bool:
	return _lamps.has(m.get_instance_id())


func add_rooms(node: GeometryInstance3D) -> void:
	var mesh := Tiles.mesh_of(node)
	if mesh == null:
		return
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s) as StandardMaterial3D
		if m == null:
			continue
		var id := m.get_instance_id()
		if m.has_meta(&"lit_share"):
			if not _rooms.has(id):
				# The picture as it is: exporters write a weak factor, so that rooms do not glow by day in other viewers
				m.emission = Color.WHITE
				_rooms[id] = [weakref(m), float(m.get_meta(&"lit_share"))]
			_nodes[node.get_instance_id()] = node
		elif m.emission_enabled and m.has_meta(&"light_group") and not m.has_meta(&"emissive_strength") and not _night.is_lamp(m):
			if not _signs.has(id):
				_signs[id] = [weakref(m), m.emission_energy_multiplier]
			_nodes[node.get_instance_id()] = node


## How much a room is lit (0..1) when `share` of all windows are: it switches on around its own lit_share.
static func room_light(lit_share: float, share: float) -> float:
	return smoothstep(lit_share - 0.02, lit_share + 0.02, share)


func update(exposure: float) -> void:
	var lamp_energy := minf(PI * _night.lamp_luminance * exposure, _night.lamp_max_display) * _night.night
	for id in _lamps:
		var m: StandardMaterial3D = _lamps[id].get_ref()
		if m != null:
			m.emission_enabled = _night.night > 0.0
			m.emission = _night.lamp_color
			m.emission_energy_multiplier = lamp_energy * _night.light_level(m.get_meta(&"light_group", NightLights.STREET_LAMPS))
	var room_energy := minf(PI * _night.room_luminance * exposure, _night.room_max_display) * _night.night
	for id in _rooms:
		var m: StandardMaterial3D = _rooms[id][0].get_ref()
		if m != null:
			m.emission_energy_multiplier = room_energy * room_light(_rooms[id][1], _night.lit_fraction) \
					* _night.light_level(m.get_meta(&"light_group", NightLights.WINDOWS))
	for id in _signs:
		var m: StandardMaterial3D = _signs[id][0].get_ref()
		if m != null:
			m.emission_energy_multiplier = _signs[id][1] * _night.light_level(m.get_meta(&"light_group"))


## Forgets the materials and nodes of tiles that are gone.
func prune() -> void:
	for id in _lamps.keys():
		if _lamps[id].get_ref() == null:
			_lamps.erase(id)
	for known: Dictionary in [_rooms, _signs]:
		for id in known.keys():
			if known[id][0].get_ref() == null:
				known.erase(id)
	for id in _nodes.keys():
		if not is_instance_valid(_nodes[id]):
			_nodes.erase(id)


# --- Dark areas ---------------------------------------------------------------------------

## The lamp heads and rooms of a mesh go dark together, by the middle of the mesh.
func darken_areas() -> void:
	if _night.areas.is_empty() and not _dark:
		return
	_dark = not _night.areas.is_empty()
	for id in _nodes:
		var node: GeometryInstance3D = _nodes[id] if is_instance_valid(_nodes[id]) else null
		if node != null and node.is_inside_tree(): # tiles out of view leave the tree without being freed
			_darken(node, _night.area_level(node.global_transform * node.get_aabb().get_center()) < 0.5)
	if not _dark:
		for ref: WeakRef in _with_copies:
			if ref.get_ref() != null:
				ref.get_ref().remove_meta(&"dark_copy")
		_with_copies.clear()


func _darken(node: GeometryInstance3D, dark: bool) -> void:
	if node is MultiMeshInstance3D:
		var instances := (node as MultiMeshInstance3D).multimesh
		if dark and not node.has_meta(&"lit_mesh") and instances != null and instances.mesh != null:
			node.set_meta(&"lit_mesh", instances.mesh)
			instances.mesh = _dark_mesh(instances.mesh)
		elif not dark and node.has_meta(&"lit_mesh"):
			instances.mesh = node.get_meta(&"lit_mesh")
			node.remove_meta(&"lit_mesh")
		return
	var mi := node as MeshInstance3D
	if mi.mesh == null:
		return
	for s in mi.mesh.get_surface_count():
		var m := mi.mesh.surface_get_material(s)
		# Another override: the tile is being faded in or out
		var now := mi.get_surface_override_material(s)
		if dark and now == null and _glows(m):
			mi.set_surface_override_material(s, _dark_material(m))
		elif not dark and now != null and m.has_meta(&"dark_copy") and now == m.get_meta(&"dark_copy"):
			mi.set_surface_override_material(s, null)


func _glows(m: Material) -> bool:
	return m != null and (_rooms.has(m.get_instance_id()) or _signs.has(m.get_instance_id()) or _lamps.has(m.get_instance_id()))


func _dark_material(m: StandardMaterial3D) -> StandardMaterial3D:
	if not m.has_meta(&"dark_copy"):
		var copy: StandardMaterial3D = m.duplicate()
		copy.emission_enabled = false
		_keep_copy(m, copy)
		if _night.tileset != null and _night.tileset.has_signal(&"material_copied"):
			_night.tileset.emit_signal(&"material_copied", copy) # for TileMaterials: bounced light and weather on it too
	return m.get_meta(&"dark_copy")


func _dark_mesh(mesh: Mesh) -> Mesh:
	if not mesh.has_meta(&"dark_copy"):
		var copy: Mesh = mesh.duplicate()
		for s in copy.get_surface_count():
			var m := mesh.surface_get_material(s)
			if _glows(m):
				copy.surface_set_material(s, _dark_material(m))
		_keep_copy(mesh, copy)
	return mesh.get_meta(&"dark_copy")


func _keep_copy(of: Resource, copy: Resource) -> void:
	of.set_meta(&"dark_copy", copy)
	_with_copies.append(weakref(of))
