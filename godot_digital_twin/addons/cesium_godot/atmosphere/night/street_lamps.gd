extends RefCounted
## The street lamps of NightLights: instanced models with a glowing head, a glow sprite each, and real lights at the nearest.

const Tiles := preload("tile_reader.gd")
const SPRITE_SHADER := preload("../night_light_sprite.gdshader")

## Lamps known (in loaded tiles), and real lights placed.
var count := 0
var placed := 0

var _night: NightLights
var _batches := {} # MultiMeshInstance3D instance id -> {node, positions (local), lights (local), group}
var _sprite_materials := {} # light group -> ShaderMaterial
var _lights: Array[SpotLight3D] = []
var _lamp_of_light: Array = [] # of each light: [MultiMeshInstance3D, local Transform3D, key, brightness 0..1] or [] (unused)
var _root: Node3D


func _init(night: NightLights) -> void:
	_night = night


func groups() -> Array:
	return _batches.values().map(func(b: Dictionary) -> String: return b.group)


## Whether `mesh` is a street lamp model: [height of its light, its light material] or [].
func model(mesh: Mesh) -> Array:
	if not mesh.has_meta(&"street_lamp"):
		mesh.set_meta(&"street_lamp", _look_at(mesh))
	return mesh.get_meta(&"street_lamp")


func _look_at(mesh: Mesh) -> Array:
	var box := mesh.get_aabb()
	if box.end.y < _night.min_lamp_height:
		return []
	var plain := false # has surfaces of other materials: a metal post, a base
	var on_axis := false
	var heads := [] # [volume, material] of the surfaces in the top quarter
	var low := {} # materials used below the light: the post, and a bulb that shares its pictures with it
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s)
		if m == null or m.has_meta(&"emissive_strength"):
			return []
		if not _night.is_lamp(m):
			plain = true
			continue
		var bounds: AABB = Tiles.lamps_of(mesh, s, Vector3.UP).bounds
		var size := bounds.size.max(Vector3.ONE * 0.01)
		var middle := bounds.get_center()
		if bounds.position.y < box.position.y + box.size.y * 0.5:
			low[m] = true
		elif middle.y > box.position.y + box.size.y * 0.75:
			# On a post of another material the light must stand right above its foot, where the light of a street
			# lamp is put: the heads of arms are lanterns
			on_axis = on_axis or Vector2(middle.x, middle.z).length() < 0.25
			heads.append([size.x * size.y * size.z, m])
	if mesh.get_surface_count() == 0 or (plain and not on_axis):
		return []
	# The lamp's light: the smallest surface at the top
	var best: Material = null
	var best_volume := INF
	for head in heads:
		if head[0] < best_volume and not low.has(head[1]):
			best_volume = head[0]
			best = head[1]
	# Transparent parts (the lantern's glass) get a depth pre-pass: otherwise they write no depth, and the
	# clouds' composite (after the transparent pass) paints a cloud far behind over them
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s) as BaseMaterial3D
		if m != null and m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	return [box.end.y - _night.lamp_drop, best]


func add(batch: MultiMeshInstance3D) -> void:
	if _batches.has(batch.get_instance_id()):
		return
	var instances := batch.multimesh
	if instances == null or instances.mesh == null or instances.instance_count == 0:
		return
	var found := model(Tiles.mesh_of(batch))
	if found.is_empty():
		return
	var group := NightLights.STREET_LAMPS
	if found[1] is StandardMaterial3D:
		_night.glow.add_lamp(found[1], batch)
		group = str(found[1].get_meta(&"light_group", group))
	var positions := PackedVector3Array()
	var lights: Array[Transform3D] = []
	for at in Tiles.places_of(instances):
		var head := at * Vector3(0.0, found[0], 0.0)
		positions.append(head)
		# The light at the lamp's head, shining down the lamp's own axis (-Z of a SpotLight3D along -up)
		lights.append(Transform3D(Basis.looking_at(-at.basis.y.normalized(), at.basis.x.normalized()), head))
	var old := batch.get_node_or_null(^"LampSprites")
	if old != null: # of the last time the tile was in the tree
		batch.remove_child(old)
		old.queue_free()
	batch.add_child(_sprites(positions, instances.get_aabb(), group))
	_batches[batch.get_instance_id()] = {"node": batch, "positions": positions, "lights": lights, "group": group}
	count += positions.size()
	batch.tree_exiting.connect(_remove.bind(batch.get_instance_id()), CONNECT_ONE_SHOT)


func _remove(id: int) -> void:
	count -= (_batches[id].positions as PackedVector3Array).size()
	_batches.erase(id)


## Glow sprites: a camera-facing quad at each lamp's light.
func _sprites(positions: PackedVector3Array, bounds: AABB, group: String) -> MultiMeshInstance3D:
	var quads := MultiMesh.new()
	quads.transform_format = MultiMesh.TRANSFORM_3D
	quads.mesh = QuadMesh.new()
	quads.instance_count = positions.size()
	var buffer := PackedFloat32Array()
	for p in positions:
		buffer.append_array([1.0, 0.0, 0.0, p.x, 0.0, 1.0, 0.0, p.y, 0.0, 0.0, 1.0, p.z])
	quads.buffer = buffer
	quads.custom_aabb = bounds.grow(_night.sprite_size * 50.0)
	var sprites := MultiMeshInstance3D.new()
	sprites.name = "LampSprites"
	sprites.multimesh = quads
	sprites.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if not _sprite_materials.has(group):
		_sprite_materials[group] = ShaderMaterial.new()
		_sprite_materials[group].shader = SPRITE_SHADER
	sprites.material_override = _sprite_materials[group]
	return sprites


## The lamps lit within `radius` of `point`, nearest first (at most `limit`): [squared distance, world position, node,
## local transform of the light, brightness 0..1].
func near(point: Vector3, radius: float, limit: int) -> Array:
	var found := []
	var r2 := radius * radius
	for id in _batches:
		var b: Dictionary = _batches[id]
		var node: MultiMeshInstance3D = b.node
		var group_level := _night.light_level(b.group)
		if group_level <= 0.0 or not node.is_visible_in_tree():
			continue
		var xf := node.global_transform
		if not (xf * node.multimesh.get_aabb()).grow(radius).has_point(point):
			continue
		var positions: PackedVector3Array = b.positions
		for i in positions.size():
			var p := xf * positions[i]
			var d2 := p.distance_squared_to(point)
			if d2 < r2:
				var level := group_level * _night.area_level(p)
				if level > 0.0:
					found.append([d2, p, node, b.lights[i], level])
	found.sort_custom(func(a, b): return a[0] < b[0])
	if found.size() > limit:
		found.resize(limit)
	return found


## Gives the lights to the lamps nearest the camera (a few times a second).
func choose(camera: Vector3) -> void:
	var wanted := _night.lamp_lights if _night.night > 0.0 and _night.enabled else 0
	if _root == null and wanted > 0:
		_root = Node3D.new()
		_root.name = "LampLights"
		_root.top_level = true
		_night.add_child(_root)
	while _lights.size() < wanted:
		var light := SpotLight3D.new()
		light.shadow_enabled = false
		light.light_specular = 0.3
		_root.add_child(light)
		_lights.append(light)
	_lamp_of_light.resize(_lights.size())
	var lamps := near(camera, maxf(_night.lamp_light_range * 25.0, 1000.0), wanted) if wanted > 0 else []
	placed = lamps.size()
	# Lamps that keep their light keep the same one (no light jumps between lamps)
	var waiting := {} # key -> lamp
	for lamp in lamps:
		waiting["%d:%s" % [lamp[2].get_instance_id(), (lamp[3] as Transform3D).origin]] = [lamp[2], lamp[3], "", lamp[4]]
	var free_lights: Array[int] = []
	for j in _lights.size():
		var key: String = _lamp_of_light[j][2] if _lamp_of_light[j] != null and not _lamp_of_light[j].is_empty() else ""
		_lamp_of_light[j] = []
		if waiting.has(key):
			_lamp_of_light[j] = waiting[key]
			_lamp_of_light[j][2] = key
			waiting.erase(key)
		else:
			free_lights.append(j)
	for key: String in waiting:
		var j: int = free_lights.pop_front()
		_lamp_of_light[j] = waiting[key]
		_lamp_of_light[j][2] = key
	for light in _lights:
		light.spot_range = _night.lamp_light_range
		light.spot_angle = _night.lamp_light_angle
		light.spot_attenuation = 2.0 # inverse square
		light.spot_angle_attenuation = 0.6
		light.light_color = _night.lamp_color


## Every frame: each light at its lamp, which moves with its tile (the floating origin shifts the world under the
## camera every frame), and the sprites.
func update(exposure: float, extinction: float) -> void:
	# Energy: the illuminance at 1 m in display units, at most lamp_pool_max_display on a white street 4 m below
	var energy := minf(_night.lamp_intensity * exposure, _night.lamp_pool_max_display * 16.0) * _night.night
	for j in _lights.size():
		var light := _lights[j]
		var lamp: Array = _lamp_of_light[j] if j < _lamp_of_light.size() else []
		light.visible = not lamp.is_empty() and is_instance_valid(lamp[0]) and (lamp[0] as Node3D).is_visible_in_tree()
		if light.visible:
			light.global_transform = (lamp[0] as Node3D).global_transform * (lamp[1] as Transform3D)
			light.light_energy = energy * lamp[3]
	# A sprite of sprite_size stands for the lamp: its brightness at the core, at most lamp_max_display
	var size := _night.sprite_size
	var glare := minf(PI * _night.lamp_intensity / (size * size * 0.25) * exposure, _night.lamp_max_display) * _night.night
	for group in _sprite_materials:
		var m: ShaderMaterial = _sprite_materials[group]
		m.set_shader_parameter(&"color", Vector3(_night.lamp_color.r, _night.lamp_color.g, _night.lamp_color.b))
		m.set_shader_parameter(&"energy", glare * _night.light_level(group))
		m.set_shader_parameter(&"size", size)
		m.set_shader_parameter(&"fade", _night.sprite_fade)
		m.set_shader_parameter(&"extinction", extinction)
		_night.areas.give_to(m)
