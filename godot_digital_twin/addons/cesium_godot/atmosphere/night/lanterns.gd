extends RefCounted
## The lanterns, road lights and floodlights of NightLights: real lights that are children of their mesh, so they move, hide
## and go with their tile.

const Tiles := preload("tile_reader.gd")

var lanterns: Array[Light3D] = []
var floods: Array[SpotLight3D] = []

var _night: NightLights


func _init(night: NightLights) -> void:
	_night = night


func groups() -> Array:
	return lanterns.filter(func(l: Variant) -> bool: return is_instance_valid(l)).map(
			func(l: Light3D) -> String: return l.get_meta(&"light_group"))


# --- Lanterns -----------------------------------------------------------------------------

func add(node: GeometryInstance3D) -> void:
	var mesh := Tiles.mesh_of(node)
	if mesh == null or node.has_node(^"Lantern"):
		return
	var instances := (node as MultiMeshInstance3D).multimesh if node is MultiMeshInstance3D else null
	# A material of lamps is glass, or shines, or is the head of a lamp seen elsewhere
	var surfaces := []
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s) as StandardMaterial3D
		if m != null and not m.has_meta(&"emissive_strength") and _night.is_lamp(m) and (m.emission_enabled \
				or m.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or _night.glow.is_lamp_lit(m)):
			surfaces.append(s)
	# Instanced posts that have a street lamp's light are street lamps
	if surfaces.is_empty() or (instances != null and (instances.instance_count == 0 or not _night.lamps.model(mesh).is_empty())):
		return
	var places: Array[Transform3D] = [Transform3D.IDENTITY]
	if instances != null:
		places = Tiles.places_of(instances)
	# The mesh of a tile may be stored in Earth-centred axes: which way is up in it
	var up := ((node.global_basis * places[0].basis).inverse() * Vector3.UP).normalized()
	for s: int in surfaces:
		var m: StandardMaterial3D = mesh.surface_get_material(s)
		_night.glow.add_lamp(m, node)
		for piece: Array in Tiles.lamps_of(mesh, s, up).pieces:
			var size: Vector3 = piece[1] # along x, up and z
			if maxf(size.x, size.z) < _night.min_lantern_width:
				continue
			var panel := size.y < 0.1 and Vector2(size.x, size.z).length() >= _night.min_panel_width
			for at in places:
				_add_lantern(node, Transform3D((at.basis * _looking(-up)).orthonormalized(), at * (piece[0] as Vector3)),
						panel, str(m.get_meta(&"light_group", NightLights.STREET_LAMPS)))


static func _looking(way: Vector3) -> Basis:
	return Basis.looking_at(way, Vector3.RIGHT if absf(way.x) < 0.9 else Vector3.BACK)


func _add_lantern(node: Node3D, at: Transform3D, panel: bool, group: String) -> void:
	var light: Light3D
	if panel:
		var spot := SpotLight3D.new()
		spot.spot_range = _night.lamp_light_range
		spot.spot_angle = _night.lamp_light_angle
		spot.spot_attenuation = 2.0 # inverse square
		spot.spot_angle_attenuation = 0.6
		light = spot
	else:
		var omni := OmniLight3D.new()
		omni.omni_range = _night.lantern_range
		# Softer than the inverse square: a lantern hangs close to its wall, and in a narrow street its light also
		# comes back from the walls
		omni.omni_attenuation = 1.0
		light = omni
	light.name = "Lantern"
	light.set_meta(&"light_group", group)
	light.transform = at
	light.light_color = _night.lamp_color
	light.light_specular = 0.3
	light.distance_fade_enabled = true
	light.distance_fade_begin = _night.lantern_distance * 2.0 / 3.0
	light.distance_fade_length = _night.lantern_distance / 3.0
	light.visible = false
	node.add_child(light)
	lanterns.append(light)


# --- Floodlights --------------------------------------------------------------------------

func add_floods(node: MeshInstance3D) -> void:
	var mesh := Tiles.mesh_of(node)
	if mesh == null or node.has_node(^"Flood"):
		return
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s)
		if m == null or not m.has_meta(&"emissive_strength") or not m is ShaderMaterial or m.get_shader_parameter(&"intensity") == null:
			continue # not the points of light (Loader/TileLights: one per lamp, with the way its lens faces as the normal)
		var group := str(m.get_meta(&"light_group", ""))
		if group.get_file() in _night.flood_groups:
			for mast in _masts(Tiles.points_of(mesh, s)):
				_add_flood(node, mast[0], mast[1], group)


## The lamps of a surface of light points, by mast: [the middle of its lamps, the way they face].
func _masts(points: Dictionary) -> Array:
	var masts := [] # [sum of the points, sum of the normals, count]
	for i in points.positions.size():
		var at: Vector3 = points.positions[i]
		var found := false
		for mast in masts:
			if (mast[0] / mast[2]).distance_to(at) <= _night.flood_spread:
				mast[0] += at
				mast[1] += points.normals[i]
				mast[2] += 1.0
				found = true
				break
		if not found:
			masts.append([at, points.normals[i], 1.0])
	return masts.filter(func(m: Array) -> bool: return m[1].length() > 0.01).map(func(m: Array) -> Array: return [m[0] / m[2], m[1].normalized()])


func _add_flood(node: Node3D, at: Vector3, facing: Vector3, group: String) -> void:
	var light := SpotLight3D.new()
	light.name = "Flood"
	light.set_meta(&"light_group", group)
	light.transform = Transform3D(_looking(facing), at + facing * 1.2) # in front of the lamps, which cast no shadow on the ground
	light.light_color = _night.flood_color
	light.light_specular = 0.3
	light.spot_range = _night.flood_range
	light.spot_angle = _night.flood_angle
	light.spot_attenuation = 2.0 # inverse square
	light.spot_angle_attenuation = 0.7
	light.shadow_enabled = _night.flood_shadow_distance > 0.0
	light.distance_fade_enabled = true
	light.distance_fade_begin = _night.flood_distance * 0.8
	light.distance_fade_length = _night.flood_distance * 0.2
	light.distance_fade_shadow = _night.flood_shadow_distance
	light.visible = false
	node.add_child(light)
	floods.append(light)


# --- Per frame ----------------------------------------------------------------------------

func update(exposure: float) -> void:
	# At 3 m the light of a lantern is a third of its energy (omni_attenuation 1)
	var energy := minf(_night.lantern_intensity / 9.0 * exposure, _night.lantern_pool_max_display) * 3.0 * _night.night
	var panel_energy := minf(_night.lamp_intensity * exposure, _night.panel_pool_max_display * 81.0) * _night.night
	for i in range(lanterns.size() - 1, -1, -1):
		if not is_instance_valid(lanterns[i]):
			lanterns.remove_at(i)
			continue
		var light := lanterns[i]
		_set_level(light, panel_energy if light is SpotLight3D else energy, true)
	var flood_energy := minf(_night.flood_intensity * exposure, _night.flood_pool_max_display * 625.0) * _night.night
	for i in range(floods.size() - 1, -1, -1):
		if is_instance_valid(floods[i]):
			_set_level(floods[i], flood_energy, false)
		else:
			floods.remove_at(i)


func _set_level(light: Light3D, energy: float, in_areas: bool) -> void:
	var level := _night.light_level(light.get_meta(&"light_group")) if energy > 0.0 else 0.0
	if level > 0.0 and in_areas and light.is_inside_tree():
		level *= _night.area_level(light.global_position)
	light.visible = level > 0.0
	light.light_energy = energy * level
