class_name NightLights
extends Node
## Night lighting of a tileset, from what its tiles already carry:
##
## - Street lamps: instanced models (EXT_mesh_gpu_instancing) at least min_lamp_height tall whose materials are
##   lamp_surfaces (meta surface_material) and not already emissive (the tileset's own lights, e.g. airport lights,
##   have meta emissive_strength) get a glowing lamp (the smallest surface at the top of the model), a glow sprite
##   that keeps a few pixels wide and fades with distance, and the nearest lamp_lights of them a real light
##   (SpotLight3D) that lights the street below.
## - Lanterns: other lamps, also those merged into the mesh of a tile (detailed districts). Their glass is a material of
##   lamp_surfaces that is transparent or has an emission; each piece of glass wide enough to be a lantern (not the
##   bulbs of a string of lights) gets an OmniLight3D of its own, which lights the walls and the street around it.
##   A flat panel is the lamp of a tall road light: it gets a SpotLight3D that lights the road below.
## - Lit windows: textured materials of window_surfaces (plaster, stone, brick facades) get an additive pass
##   (next_pass) that lights the glass of their texture (dark, bluish texels, a pane of them: bricks and stones are too small),
##   a random share of windows lit by the local time of day.
## - Rooms: detailed buildings carry their windows as materials with their own picture of the lit room (emission) and
##   the share of all windows from which on it is lit (meta lit_share): each kind of room is on or off as a whole.
## - The city's glow: the lamps around the camera light the fog and the clouds from below
##   (Atmosphere.ground_glow_luminance) and count in the exposure (Atmosphere.artificial_illuminance_lux).
## - The tileset's own lights (airports, warning lights of tall structures): NightLights tells the tileset the time of
##   day, the time of the flashes and the haze (Cesium3DTileset.update_lights).
##
## - Floodlights: the tileset's own lights whose group ends in one of flood_groups (the lamps on the masts of an airport's
##   aprons, "airport/SVQ/apron") light the ground: a SpotLight3D for the lamps of each mast, the way their lenses face.
##
## The host switches lights by group (set_light_group: a path such as "airport/SVQ/09-27/papi" or the start of one; the
## street lamps and windows without a group of their own are "city/street_lamps" and "city/windows") and the city's lights by
## area (set_light_area: a circle on the ground).
##
## Everything is in physical units times the Atmosphere's exposure (cd/m2 for surfaces, cd for lamps), so lamps and
## windows are invisible by day and keep their brightness relative to the moonlit scene at night. Lamps switch on
## as the sun goes below lights_on_elevation.

const SPRITE_SHADER := preload("night_light_sprite.gdshader")
const WINDOW_SHADER := preload("night_windows.gdshader")

@export var atmosphere: Atmosphere
## The tileset whose tiles are lit (a Cesium3DTileset); empty: every tile under the scene.
@export var tileset: Node3D
@export var clock: CelestialClock
## Lamps and windows on or off.
@export var enabled := true
## Lamps switch on when the sun is below this elevation (degrees), fully a few degrees lower.
@export_range(-12.0, 10.0) var lights_on_elevation := 2.0

@export_group("Street lamps")
## Surface materials (meta surface_material) of a lamp's light: the instanced models made of them are lamps, also on a post
## of another material when the light is right above it.
@export var lamp_surfaces := PackedStringArray(["light"])
## Shortest model that is a street lamp (m): lower lamp models (bollards, crosses) are left dark.
@export var min_lamp_height := 2.5
## The light is this far below the top of the lamp model (m).
@export var lamp_drop := 0.45
## Luminous intensity of a lamp downwards (cd).
@export var lamp_intensity := 2500.0
## Luminance of the lit lamp (cd/m2).
@export var lamp_luminance := 30000.0
@export var lamp_color := Color(1.0, 0.78, 0.52)
## Real lights at the lamps nearest the camera (each lights the street around it).
@export_range(0, 256) var lamp_lights := 48
## Reach of each lamp's light (m) and its cone (degrees from the vertical).
@export var lamp_light_range := 40.0
@export_range(10.0, 89.0) var lamp_light_angle := 70.0
## Brightest a white street under a lamp is drawn (display units, 1 = white; 4 m below the light): the night's
## exposure is raised to keep the scene readable, and would turn the pools of light into glare.
@export var lamp_pool_max_display := 0.8
## Brightest the lamp's head and its glow are drawn (display units, 1 = white): their physical luminance is
## thousands of times the moonlit scene's, which would only glare.
@export var lamp_max_display := 4.0
## Glow sprite: size (m), and the distances where it starts and ends fading out (m).
@export var sprite_size := 0.9
@export var sprite_fade := Vector2(3000.0, 9000.0)

@export_group("Lanterns")
## Narrowest glass that is a lantern (m).
@export var min_lantern_width := 0.15
## Narrowest flat panel that is the lamp of a road light (m); its light is lamp_intensity, like that of a street lamp.
@export var min_panel_width := 0.42
## Brightest a white road 9 m below a road light is drawn (display units, 1 = white): over 1, because asphalt is dark.
@export var panel_pool_max_display := 1.2
## Luminous intensity of a lantern (cd), and how far its light reaches (m).
@export var lantern_intensity := 400.0
@export var lantern_range := 14.0
## Brightest a white surface 3 m from a lantern is drawn (display units, 1 = white).
@export var lantern_pool_max_display := 0.5
## Lanterns farther than this from the camera light nothing (m); they fade out over the last third.
@export var lantern_distance := 120.0

@export_group("Floodlights")
## Last part of the light groups that light the ground around them.
@export var flood_groups := PackedStringArray(["apron"])
@export var flood_color := Color(1.0, 0.94, 0.84)
## Luminous intensity of the lamps of a mast together (cd).
@export var flood_intensity := 90000.0
## Reach of a mast's light (m) and its cone (degrees from the middle of the beam).
@export var flood_range := 140.0
@export_range(10.0, 89.0) var flood_angle := 76.0
## Brightest a white surface 25 m from the lamps is drawn (display units, 1 = white): over 1, because concrete is grey and
## most of it is farther away.
@export var flood_pool_max_display := 2.4
## Lamps of one mast are at most this far apart (m).
@export var flood_spread := 6.0
## Masts farther than this from the camera light nothing (m), and those nearer than the second number cast shadows.
@export var flood_distance := 1500.0
@export var flood_shadow_distance := 180.0

@export_group("Windows")
## Surface materials (meta surface_material) of facades that may have windows (textured ones only).
@export var window_surfaces := PackedStringArray(["plaster", "stone", "brick"])
## Windows per texture repeat (across, up), for the random choice of the lit ones.
@export var window_grid := Vector2(2.0, 2.0)
## Luminance of a lit window (cd/m2) and its colour.
@export var window_luminance := 3.0
## Brightest a lit window is drawn (display units, 1 = white): the night's exposure is raised to keep the scene
## readable, which would blow lit windows out into glare.
@export var window_max_display := 0.7
## The same for the rooms behind the windows of detailed buildings, whose pictures are darker than one flat colour.
@export var room_luminance := 6.0
@export var room_max_display := 1.1
@export var window_color := Color(1.0, 0.68, 0.32)
## Share of windows lit at each local hour (0 = midnight), interpolated.
@export var window_lit_by_hour := PackedFloat32Array([0.30, 0.22, 0.15, 0.10, 0.08, 0.10, 0.25, 0.35, 0.25, 0.15,
		0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.15, 0.25, 0.45, 0.60, 0.65, 0.62, 0.52, 0.40])

@export_group("City glow")
## Reflectance of the lit ground (for the glow on the fog and clouds).
@export_range(0.0, 1.0) var ground_albedo := 0.15
## Luminous flux of a lamp (lm), for the average illuminance of the lit ground.
@export var lamp_flux := 8000.0
## Share of the lamps' average illuminance counted in the exposure: small, so the night stays readable (the
## street under the nearest lamps is lit by real lights, the rest of the scene only by the moon and the sky).
@export_range(0.0, 1.0) var exposure_weight := 0.1

## Groups of the city lights whose tiles name none.
const STREET_LAMPS := "city/street_lamps"
const WINDOWS := "city/windows"
const MAX_AREAS := 16 # night_light_areas.gdshaderinc

## Time of the flashing lights (s); NAN: UTC of this computer, so that images side by side flash together.
var flash_time := NAN

## Lamps known (in loaded tiles), real lights placed, lit windows' share now: for tests and the debug panel.
var lamp_count := 0
var lights_placed := 0
var lit_fraction := 0.0
var night := 0.0

# Lamp batches: MultiMeshInstance3D instance id -> {node, positions (local), lights (local), group}
var _batches := {}
# Facade materials with windows: StandardMaterial3D instance id -> [material, window ShaderMaterial]
var _facades := {}
# Rooms with a light: StandardMaterial3D instance id -> [material, share of lit windows from which on it is lit]
var _rooms := {}
# Lit signs and shop windows, with a light group and an emission of their own: instance id -> [material, its emission energy]
var _signs := {}
var _sprite_materials := {} # light group -> ShaderMaterial
var _lamp_lit_materials := {} # instance id -> StandardMaterial3D (the lamp's light material)
var _lights: Array[SpotLight3D] = []
# Lights of the lanterns, children of their mesh: they move, hide and go with their tile
var _lanterns: Array[Light3D] = []
var _light_root: Node3D
var _next_update := 0.0
var _windows_attached := false


func _ready() -> void:
	add_to_group(&"night_lights")
	process_priority = 115 # after Atmosphere (110): its exposure
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	if clock == null:
		clock = get_tree().get_first_node_in_group(&"celestial_clock") as CelestialClock
	_light_root = Node3D.new()
	_light_root.name = "LampLights"
	_light_root.top_level = true
	add_child(_light_root)
	get_tree().node_added.connect(_on_node_added)
	_scan.call_deferred()


func _exit_tree() -> void:
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)
	_detach_windows()


func _scan() -> void:
	var root: Node = tileset if tileset != null else get_tree().current_scene
	if root == null:
		return
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		_on_node_added(n)


func _on_node_added(node: Node) -> void:
	if not (node is MeshInstance3D or node is MultiMeshInstance3D):
		return
	if tileset != null and not TileBuildings.is_part_of(tileset, node):
		return
	if node is MultiMeshInstance3D:
		_add_lamp_batch.call_deferred(node)
		_add_lanterns.call_deferred(node)
		_add_rooms.call_deferred(node)
	else:
		_add_rooms.call_deferred(node)
		_add_lanterns.call_deferred(node)
		_add_floods.call_deferred(node)
		_add_facades.call_deferred(node)


# --- Street lamps -------------------------------------------------------------------------

# Lamp models already looked at: Mesh instance id -> [light height, the lamp's light material] or [] (not a lamp)
var _lamp_models := {}


## Whether `mesh` is a street lamp model: [height of its light, its light material] or [].
func _lamp_model(mesh: Mesh) -> Array:
	var id := mesh.get_instance_id()
	if _lamp_models.has(id):
		return _lamp_models[id]
	var result := []
	var box := mesh.get_aabb()
	var ok := box.end.y >= min_lamp_height and mesh.get_surface_count() > 0
	var plain := false # has surfaces of other materials: a metal post, a base
	var on_axis := false
	var heads := [] # [volume, material] of the surfaces in the top quarter
	var low := {} # materials used below the light: the post, and a bulb that shares its pictures with it
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s)
		if m == null or m.has_meta(&"emissive_strength"):
			ok = false
			break
		if not str(m.get_meta(&"surface_material", "")) in lamp_surfaces:
			plain = true
			continue
		# The lamp's light: the smallest surface in the top quarter of the model
		var arrays := mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if v.is_empty():
			continue
		var sb := AABB(v[0], Vector3.ZERO)
		for p in v:
			sb = sb.expand(p)
		var volume := maxf(sb.size.x, 0.01) * maxf(sb.size.y, 0.01) * maxf(sb.size.z, 0.01)
		if sb.position.y < box.position.y + box.size.y * 0.5:
			low[m] = true
		elif sb.get_center().y > box.position.y + box.size.y * 0.75:
			# On a post of another material the light must stand right above its foot, where the light of a street
			# lamp is put: the heads of arms are lanterns (_mesh_lanterns)
			var middle := sb.get_center()
			if Vector2(middle.x, middle.z).length() < 0.25:
				on_axis = true
			heads.append([volume, m])
	if ok and (not plain or on_axis):
		var best: Material = null
		var best_volume := INF
		for head in heads:
			if head[0] < best_volume and not low.has(head[1]):
				best_volume = head[0]
				best = head[1]
		result = [box.end.y - lamp_drop, best]
		# Transparent parts (the lantern's glass) get a depth pre-pass: otherwise they write no depth, and the
		# clouds' composite (after the transparent pass) paints a cloud far behind over them
		for s in mesh.get_surface_count():
			var sm := mesh.surface_get_material(s) as BaseMaterial3D
			if sm != null and sm.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
				sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	_lamp_models[id] = result
	return result


func _add_lamp_batch(mmi: MultiMeshInstance3D) -> void:
	if not is_instance_valid(mmi) or not mmi.is_inside_tree() or _batches.has(mmi.get_instance_id()):
		return
	var mm := mmi.multimesh
	if mm == null or mm.mesh == null or mm.instance_count == 0:
		return
	var model := _lamp_model(_own_mesh(mmi))
	if model.is_empty():
		return
	var lamp_height: float = model[0]
	var group := STREET_LAMPS
	if model[1] is StandardMaterial3D:
		_lamp_lit_materials[model[1].get_instance_id()] = model[1]
		group = str(model[1].get_meta(&"light_group", group))
		_glowing_node(mmi)
	var positions := PackedVector3Array()
	positions.resize(mm.instance_count)
	var lights: Array[Transform3D] = []
	for i in mm.instance_count:
		var xf := mm.get_instance_transform(i)
		positions[i] = xf * Vector3(0.0, lamp_height, 0.0)
		# The light at the lamp's head, shining down the lamp's own axis (-Z of a SpotLight3D along -up)
		var up := xf.basis.y.normalized()
		var side := xf.basis.x.normalized()
		lights.append(Transform3D(Basis.looking_at(-up, side), positions[i]))
	# Glow sprites: the same instances, a camera-facing quad at each lamp's light
	var sprites := MultiMeshInstance3D.new()
	sprites.name = "LampSprites"
	var smm := MultiMesh.new()
	smm.transform_format = MultiMesh.TRANSFORM_3D
	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)
	smm.mesh = quad
	smm.instance_count = mm.instance_count
	for i in mm.instance_count:
		smm.set_instance_transform(i, Transform3D(Basis.IDENTITY, positions[i]))
	smm.custom_aabb = mm.get_aabb().grow(sprite_size * 50.0)
	sprites.multimesh = smm
	sprites.material_override = _sprite_material(group)
	sprites.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var old := mmi.get_node_or_null(^"LampSprites")
	if old != null: # of the last time the tile was in the tree
		mmi.remove_child(old)
		old.queue_free()
	mmi.add_child(sprites)
	_batches[mmi.get_instance_id()] = {"node": mmi, "positions": positions, "lights": lights, "group": group}
	lamp_count += mm.instance_count
	mmi.tree_exiting.connect(_remove_lamp_batch.bind(mmi.get_instance_id()), CONNECT_ONE_SHOT)


func _sprite_material(group: String) -> ShaderMaterial:
	if not _sprite_materials.has(group):
		var m := ShaderMaterial.new()
		m.shader = SPRITE_SHADER
		_sprite_materials[group] = m
	return _sprite_materials[group]


func _remove_lamp_batch(id: int) -> void:
	var b: Dictionary = _batches.get(id, {})
	if not b.is_empty():
		lamp_count -= (b.positions as PackedVector3Array).size()
		_batches.erase(id)


## The lamps lit within `radius` of `point`, nearest first (at most `limit`): [squared distance, world position, node,
## local transform of the light, brightness 0..1].
func _lamps_near(point: Vector3, radius: float, limit: int) -> Array:
	var found := []
	var r2 := radius * radius
	for id in _batches:
		var b: Dictionary = _batches[id]
		var node: MultiMeshInstance3D = b.node
		# Tiles going out of view leave the tree without being freed
		if not is_instance_valid(node) or not node.is_inside_tree() or not node.is_visible_in_tree():
			continue
		var group_level := light_level(b.group)
		if group_level <= 0.0:
			continue
		var xf := node.global_transform
		var box := xf * node.multimesh.get_aabb()
		if box.grow(radius).has_point(point) == false:
			continue
		var positions: PackedVector3Array = b.positions
		for i in positions.size():
			var p := xf * positions[i]
			var d2 := p.distance_squared_to(point)
			if d2 < r2:
				var level := group_level * area_level(p)
				if level > 0.0:
					found.append([d2, p, node, b.lights[i], level])
	found.sort_custom(func(a, b): return a[0] < b[0])
	if found.size() > limit:
		found.resize(limit)
	return found


func _update_lights(camera: Vector3, exposure: float) -> void:
	var wanted := lamp_lights if night > 0.0 and enabled else 0
	while _lights.size() < wanted:
		var light := SpotLight3D.new()
		light.shadow_enabled = false
		light.light_specular = 0.3
		_light_root.add_child(light)
		_lights.append(light)
	var near := _lamps_near(camera, maxf(lamp_light_range * 25.0, 1000.0), wanted) if wanted > 0 else []
	lights_placed = near.size()
	# Lamps that keep their light keep the same one (no light jumps between lamps)
	var keep := {}
	for i in near.size():
		keep[_lamp_key(near[i][2], near[i][3])] = i
	var taken := {}
	var free_lights: Array[int] = []
	for j in _lights.size():
		var key: String = _light_lamps[j][2] if j < _light_lamps.size() and not _light_lamps[j].is_empty() else ""
		if key != "" and keep.has(key) and not taken.has(key):
			taken[key] = j
		else:
			free_lights.append(j)
	_light_lamps.resize(_lights.size())
	for i in near.size():
		var key := _lamp_key(near[i][2], near[i][3])
		if not taken.has(key) and not free_lights.is_empty():
			var j: int = free_lights.pop_front()
			taken[key] = j
			_light_lamps[j] = [near[i][2], near[i][3], key, 1.0]
	for i in near.size():
		var key := _lamp_key(near[i][2], near[i][3])
		if taken.has(key):
			_light_lamps[taken[key]][3] = near[i][4]
	for j in free_lights:
		_light_lamps[j] = []
	_place_lights()
	for j in _lights.size():
		var light := _lights[j]
		light.spot_range = lamp_light_range
		light.spot_angle = lamp_light_angle
		light.spot_attenuation = 2.0 # inverse square
		light.spot_angle_attenuation = 0.6
		light.light_color = lamp_color
		# Energy: the illuminance at 1 m in display units
		light.light_energy = _lamp_light_energy(exposure) * _light_lamp_level(j)


## Light energy (display units at 1 m) of a lamp's light: lamp_intensity, pre-exposed, at most
## lamp_pool_max_display on a white street 4 m below.
func _lamp_light_energy(exposure: float) -> float:
	return minf(lamp_intensity * exposure, lamp_pool_max_display * 16.0) * night


# Lamp of each light: [MultiMeshInstance3D, local Transform3D, key, brightness 0..1] or [] (unused)
var _light_lamps: Array = []


func _light_lamp_level(j: int) -> float:
	return _light_lamps[j][3] if j < _light_lamps.size() and not _light_lamps[j].is_empty() else 0.0


static func _lamp_key(node: Node, local: Transform3D) -> String:
	return "%d:%s" % [node.get_instance_id(), local.origin]


## Every frame: each light at its lamp, which moves with its tile (the floating origin shifts the world under the
## camera every frame).
func _place_lights() -> void:
	for j in _lights.size():
		var light := _lights[j]
		var lamp: Array = _light_lamps[j] if j < _light_lamps.size() else []
		if lamp.is_empty() or not is_instance_valid(lamp[0]) or not (lamp[0] as Node3D).is_inside_tree() \
				or not (lamp[0] as Node3D).is_visible_in_tree():
			light.visible = false
			continue
		light.global_transform = (lamp[0] as Node3D).global_transform * (lamp[1] as Transform3D)
		light.visible = true


# --- Lanterns -----------------------------------------------------------------------------

# Lanterns of the meshes already looked at: Mesh instance id -> [centre (local), whether it is a panel, light group] of each
var _lantern_meshes := {}


func _add_lanterns(node: GeometryInstance3D) -> void:
	if not is_instance_valid(node) or not node.is_inside_tree() or node.has_node(^"Lantern"):
		return
	var instances := (node as MultiMeshInstance3D).multimesh if node is MultiMeshInstance3D else null
	var mesh := _own_mesh(node)
	if mesh == null:
		return
	if instances != null and instances.instance_count == 0:
		return
	# The mesh of a tile may be stored in Earth-centred axes: which way is up in it
	var first := instances.get_instance_transform(0).basis if instances != null else Basis.IDENTITY
	var up := ((node.global_basis * first).inverse() * Vector3.UP).normalized()
	var lanterns := _mesh_lanterns(mesh, instances != null, up)
	if not lanterns.is_empty():
		_glowing_node(node)
	for lantern in lanterns:
		if instances == null:
			_add_lantern(node, Transform3D(_looking_down(up), lantern[0]), lantern[1], lantern[2])
		else:
			for i in instances.instance_count:
				var at := instances.get_instance_transform(i)
				_add_lantern(node, Transform3D((at.basis * _looking_down(up)).orthonormalized(), at * lantern[0]), lantern[1], lantern[2])


static func _looking_down(up: Vector3) -> Basis:
	return Basis.looking_at(-up, Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.BACK)


func _add_lantern(node: Node3D, at: Transform3D, panel: bool, group: String) -> void:
	var light: Light3D
	if panel:
		var spot := SpotLight3D.new()
		spot.spot_range = lamp_light_range
		spot.spot_angle = lamp_light_angle
		spot.spot_attenuation = 2.0 # inverse square
		spot.spot_angle_attenuation = 0.6
		light = spot
	else:
		var omni := OmniLight3D.new()
		omni.omni_range = lantern_range
		# Softer than the inverse square: a lantern hangs close to its wall, and in a narrow street its light also
		# comes back from the walls
		omni.omni_attenuation = 1.0
		light = omni
	light.name = "Lantern"
	light.set_meta(&"light_group", group)
	light.transform = at
	light.light_color = lamp_color
	light.light_specular = 0.3
	light.distance_fade_enabled = true
	light.distance_fade_begin = lantern_distance * 2.0 / 3.0
	light.distance_fade_length = lantern_distance / 3.0
	light.visible = false
	node.add_child(light)
	_lanterns.append(light)


## The lanterns' glass in `mesh`. Instanced lamp posts that have a street lamp's light are left out.
func _mesh_lanterns(mesh: Mesh, instanced: bool, up: Vector3) -> Array:
	var id := mesh.get_instance_id()
	if _lantern_meshes.has(id):
		return _lantern_meshes[id]
	var result := []
	var upright := Basis(Quaternion(up, Vector3.UP)) # turns the mesh so that Y is up
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s) as StandardMaterial3D
		if m == null or m.has_meta(&"emissive_strength") or not str(m.get_meta(&"surface_material", "")) in lamp_surfaces:
			continue
		if m.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and not m.emission_enabled \
				and not _lamp_lit_materials.has(m.get_instance_id()):
			continue
		if instanced and not _lamp_model(mesh).is_empty():
			break
		_lamp_lit_materials[m.get_instance_id()] = m
		var arrays := mesh.surface_get_arrays(s)
		var points: PackedVector3Array = Transform3D(upright, Vector3.ZERO) * (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)
		for box in _pieces(points, arrays[Mesh.ARRAY_INDEX]):
			if maxf(box.size.x, box.size.z) >= min_lantern_width:
				var panel := box.size.y < 0.1 and Vector2(box.size.x, box.size.z).length() >= min_panel_width
				result.append([upright.inverse() * box.get_center(), panel, str(m.get_meta(&"light_group", STREET_LAMPS))])
	_lantern_meshes[id] = result
	return result


## Groups triangles into the boxes of the pieces they belong to: pieces are at least `gap` apart.
static func _pieces(points: PackedVector3Array, indices: Variant, gap := 0.35) -> Array[AABB]:
	var boxes: Array[AABB] = []
	var order: PackedInt32Array = indices if indices != null else PackedInt32Array(range(points.size()))
	for t in range(0, order.size() - 2, 3):
		var triangle := AABB(points[order[t]], Vector3.ZERO).expand(points[order[t + 1]]).expand(points[order[t + 2]])
		var found := false
		for i in range(boxes.size() - 1, -1, -1):
			if boxes[i].grow(gap).intersects(triangle):
				boxes[i] = boxes[i].merge(triangle)
				found = true
				break
		if not found:
			boxes.append(triangle)
	return boxes


func _update_lanterns(exposure: float) -> void:
	# At 3 m the light is a third of its energy (omni_attenuation 1)
	var energy := minf(lantern_intensity / 9.0 * exposure, lantern_pool_max_display) * 3.0 * night
	var panel_energy := minf(lamp_intensity * exposure, panel_pool_max_display * 81.0) * night
	for i in range(_lanterns.size() - 1, -1, -1):
		var light := _lanterns[i]
		if not is_instance_valid(light):
			_lanterns.remove_at(i)
			continue
		var level := light_level(light.get_meta(&"light_group", STREET_LAMPS)) if energy > 0.0 else 0.0
		if level > 0.0 and not _areas_now.is_empty() and light.is_inside_tree():
			level *= area_level(light.global_position)
		light.visible = level > 0.0
		light.light_energy = (panel_energy if light is SpotLight3D else energy) * level


# --- Floodlights --------------------------------------------------------------------------

var _floods: Array[SpotLight3D] = []


func _add_floods(node: MeshInstance3D) -> void:
	if not is_instance_valid(node) or not node.is_inside_tree() or node.has_node(^"Flood"):
		return
	var mesh := _own_mesh(node)
	if mesh == null:
		return
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s)
		if m == null or not m.has_meta(&"emissive_strength") or not m is ShaderMaterial or m.get_shader_parameter(&"intensity") == null:
			continue # not the points of light (CesiumGDModelLoader: one per lamp, with the way its lens faces as the normal)
		var group := str(m.get_meta(&"light_group", ""))
		if not group.get_file() in flood_groups:
			continue
		for mast in _masts(mesh.surface_get_arrays(s)):
			_add_flood(node, mast[0], mast[1], group)


## The lamps of a surface of light points, by mast: [the middle of its lamps, the way they face].
func _masts(arrays: Array) -> Array:
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var masts := [] # [sum of the points, sum of the normals, count]
	for i in range(0, points.size(), 4):
		var found := false
		for mast in masts:
			if (mast[0] / mast[2]).distance_to(points[i]) <= flood_spread:
				mast[0] += points[i]
				mast[1] += normals[i]
				mast[2] += 1.0
				found = true
				break
		if not found:
			masts.append([points[i], normals[i], 1.0])
	return masts.filter(func(m: Array) -> bool: return m[1].length() > 0.01).map(func(m: Array) -> Array: return [m[0] / m[2], m[1].normalized()])


func _add_flood(node: Node3D, at: Vector3, facing: Vector3, group: String) -> void:
	var light := SpotLight3D.new()
	light.name = "Flood"
	light.set_meta(&"light_group", group)
	light.transform = Transform3D(_looking_down(-facing), at + facing * 1.2) # in front of the lamps, which cast no shadow on the ground
	light.light_color = flood_color
	light.light_specular = 0.3
	light.spot_range = flood_range
	light.spot_angle = flood_angle
	light.spot_attenuation = 2.0 # inverse square
	light.spot_angle_attenuation = 0.7
	light.shadow_enabled = flood_shadow_distance > 0.0
	light.distance_fade_enabled = true
	light.distance_fade_begin = flood_distance * 0.8
	light.distance_fade_length = flood_distance * 0.2
	light.distance_fade_shadow = flood_shadow_distance
	light.visible = false
	node.add_child(light)
	_floods.append(light)


func _update_floods(exposure: float) -> void:
	var energy := minf(flood_intensity * exposure, flood_pool_max_display * 625.0) * night
	for i in range(_floods.size() - 1, -1, -1):
		var light := _floods[i]
		if not is_instance_valid(light):
			_floods.remove_at(i)
			continue
		var level := light_level(light.get_meta(&"light_group")) if energy > 0.0 else 0.0
		light.visible = level > 0.0
		light.light_energy = energy * level


# --- Windows ------------------------------------------------------------------------------

func _is_window_material(m: Material) -> bool:
	if not (m is StandardMaterial3D) or (m as StandardMaterial3D).albedo_texture == null:
		return false
	if (m as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_ALPHA: # grime on a wall
		return false
	return str(m.get_meta(&"surface_material", "")) in window_surfaces


func _add_facades(mi: MeshInstance3D) -> void:
	if not is_instance_valid(mi) or mi.mesh == null:
		return
	for s in mi.mesh.get_surface_count():
		# Not the active material: while a tile fades in, that is a copy the fade throws away
		var m := mi.mesh.surface_get_material(s)
		if m == null or _facades.has(m.get_instance_id()) or not _is_window_material(m):
			continue
		var standard := m as StandardMaterial3D
		var mask: Array = _glass_mask(standard.albedo_texture)
		var glass: float = mask[1]
		if glass < 0.01:
			_facades[m.get_instance_id()] = [standard, null] # no windows in its texture
			continue
		var windows := ShaderMaterial.new()
		windows.shader = WINDOW_SHADER
		windows.set_shader_parameter(&"glass_mask", mask[0])
		windows.set_shader_parameter(&"uv_scale", Vector2(standard.uv1_scale.x, standard.uv1_scale.y))
		windows.set_shader_parameter(&"uv_offset", Vector2(standard.uv1_offset.x, standard.uv1_offset.y))
		windows.set_shader_parameter(&"grid", window_grid)
		windows.set_shader_parameter(&"glass_fraction", glass)
		windows.render_priority = 1
		_facades[m.get_instance_id()] = [standard, windows]
		if _windows_attached:
			standard.next_pass = windows


func _add_rooms(node: GeometryInstance3D) -> void:
	if not is_instance_valid(node):
		return
	var mesh := _own_mesh(node)
	if mesh == null:
		return
	for s in mesh.get_surface_count():
		var m := mesh.surface_get_material(s)
		if m is StandardMaterial3D and m.has_meta(&"lit_share"):
			# The picture as it is: exporters write a weak factor, so that rooms do not glow by day in other viewers
			(m as StandardMaterial3D).emission = Color.WHITE
			_rooms[m.get_instance_id()] = [m, float(m.get_meta(&"lit_share"))]
			_glowing_node(node)
		elif m is StandardMaterial3D and (m as StandardMaterial3D).emission_enabled and m.has_meta(&"light_group") \
				and not m.has_meta(&"emissive_strength") and not str(m.get_meta(&"surface_material", "")) in lamp_surfaces:
			if not _signs.has(m.get_instance_id()):
				_signs[m.get_instance_id()] = [m, (m as StandardMaterial3D).emission_energy_multiplier]
			_glowing_node(node)


## How much a room is lit (0..1) when `share` of all windows are: it switches on around its own lit_share.
static func room_light(lit_share: float, share: float) -> float:
	return smoothstep(lit_share - 0.02, lit_share + 0.02, share)


const MASK_SIZE := 128
const PANE_SIZE := 8 # texels of the mask: smaller than a window, larger than a brick
# Glass mask of each facade texture: Texture2D instance id -> [ImageTexture or null, glass share]
var _glass_masks := {}


## The glass of `texture` (window panes: dark, bluish texels) as a smooth MASK_SIZE mask with mipmaps, and its share
## of the texture. The texture is box-filtered down first (halvings), so curtains and reflections painted on the glass
## average out instead of speckling. A wall without windows can have dark, bluish texels too (single bricks, joints of
## old stone): unless some square of PANE_SIZE texels is mostly glass, there are no windows in it.
func _glass_mask(texture: Texture2D) -> Array:
	var id := texture.get_instance_id()
	if _glass_masks.has(id):
		return _glass_masks[id]
	var result: Array = [null, 0.0]
	var image := texture.get_image()
	if image != null and not image.is_empty():
		image = image.duplicate()
		if image.is_compressed():
			image.decompress()
		image.clear_mipmaps()
		image.convert(Image.FORMAT_RGBA8)
		while image.get_width() > MASK_SIZE * 2 or image.get_height() > MASK_SIZE * 2:
			image.resize(maxi(image.get_width() / 2, MASK_SIZE), maxi(image.get_height() / 2, MASK_SIZE), Image.INTERPOLATE_BILINEAR)
		image.resize(MASK_SIZE, MASK_SIZE, Image.INTERPOLATE_BILINEAR)
		var mask := Image.create(MASK_SIZE, MASK_SIZE, false, Image.FORMAT_L8)
		var total := 0.0
		var panes := PackedFloat32Array()
		@warning_ignore("integer_division")
		var across := MASK_SIZE / PANE_SIZE
		panes.resize(across * across)
		for y in MASK_SIZE:
			for x in MASK_SIZE:
				var c := image.get_pixel(x, y).srgb_to_linear()
				var luma := 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
				var g := smoothstep(0.30, 0.14, luma) * smoothstep(-0.03, 0.04, c.b - c.r)
				mask.set_pixel(x, y, Color(g, g, g))
				total += g
				@warning_ignore("integer_division")
				panes[y / PANE_SIZE * across + x / PANE_SIZE] += g / (PANE_SIZE * PANE_SIZE)
		var most := 0.0
		for pane in panes:
			most = maxf(most, pane)
		result[1] = total / (MASK_SIZE * MASK_SIZE) if most >= 0.5 else 0.0
		if result[1] >= 0.01:
			mask.generate_mipmaps()
			result[0] = ImageTexture.create_from_image(mask)
	_glass_masks[id] = result
	return result


func _attach_windows() -> void:
	for id in _facades:
		var pair: Array = _facades[id]
		if is_instance_valid(pair[0]):
			if pair[1] != null:
				(pair[0] as StandardMaterial3D).next_pass = pair[1]
	_windows_attached = true


func _detach_windows() -> void:
	for id in _facades:
		var pair: Array = _facades[id]
		if pair[1] != null and is_instance_valid(pair[0]) and (pair[0] as StandardMaterial3D).next_pass == pair[1]:
			(pair[0] as StandardMaterial3D).next_pass = null
	_windows_attached = false


## Share of windows lit at the local (mean solar) time.
func window_share() -> float:
	if window_lit_by_hour.is_empty():
		return 0.0
	var hours := 12.0
	if clock != null and atmosphere != null and atmosphere.celestial_lights != null:
		var jd := clock.get_julian_date()
		var lon: float = atmosphere.celestial_lights.georeference.longitude if atmosphere.celestial_lights.georeference != null else 0.0
		hours = fposmod((jd - floor(jd) - 0.5) * 24.0 + lon / 15.0, 24.0)
	var n := window_lit_by_hour.size()
	var x := hours / 24.0 * n
	var i := int(floor(x)) % n
	return lerpf(window_lit_by_hour[i], window_lit_by_hour[(i + 1) % n], x - floor(x))


# --- Switching ----------------------------------------------------------------------------

# Areas by name: {latitude, longitude, radius, level}, in the order they were set
var _areas := {}
# The same in the world of this frame (the floating origin moves it): [centre, radius, up, level]
var _areas_now := []
# Levels of the groups asked for in this frame
var _levels := {}
# Meshes with a material that glows (lamp heads, rooms): node instance id -> node
var _glowing := {}
var _dark_materials := {} # Material -> its dark copy
var _dark_meshes := {} # Mesh -> its copy with the dark materials
var _nodes_dark := false


## Brightness (0 off .. 1) of a group of lights and all under it: a path such as "airport/SVQ/09-27/papi", "obstruction",
## "district/madrid_latina", "city/street_lamps" or "city/windows". A longer path wins over a shorter one.
func set_light_group(group: String, level: float) -> void:
	if tileset != null and tileset.has_method(&"set_light_group_level"):
		tileset.set_light_group_level(group, level)
	_levels.clear()


## All groups at full brightness again.
func clear_light_groups() -> void:
	if tileset != null and tileset.has_method(&"clear_light_group_levels"):
		tileset.clear_light_group_levels()
	_levels.clear()


## The brightness of a group now.
func light_level(group: String) -> float:
	if not _levels.has(group):
		_levels[group] = tileset.get_light_group_level(group) if tileset != null and tileset.has_method(&"get_light_group_level") else 1.0
	return _levels[group]


## The groups of the loaded tiles, sorted.
func light_groups() -> PackedStringArray:
	var found := {}
	if tileset != null and tileset.has_method(&"get_light_groups"):
		for group in tileset.get_light_groups():
			found[group] = true
	for id in _batches:
		found[_batches[id].group] = true
	for light in _lanterns:
		if is_instance_valid(light):
			found[light.get_meta(&"light_group")] = true
	for id in _rooms:
		if is_instance_valid(_rooms[id][0]):
			found[_rooms[id][0].get_meta(&"light_group", WINDOWS)] = true
	if not _facades.is_empty():
		found[WINDOWS] = true
	var out := PackedStringArray(found.keys())
	out.sort()
	return out


## Brightness (0 off .. 1) of the street lamps, lanterns, windows and rooms in a circle on the ground (radius in m): a
## district without power, for example. An area set later wins where two overlap. False when there are MAX_AREAS already.
func set_light_area(area: String, latitude: float, longitude: float, radius: float, level: float) -> bool:
	if not _areas.has(area) and _areas.size() >= MAX_AREAS:
		return false
	_areas.erase(area) # to the end of the order
	_areas[area] = {"latitude": latitude, "longitude": longitude, "radius": maxf(radius, 0.0), "level": clampf(level, 0.0, 1.0)}
	_next_update = 0.0
	return true


## False when there is no such area.
func clear_light_area(area: String) -> bool:
	_next_update = 0.0
	return _areas.erase(area)


func clear_light_areas() -> void:
	_areas.clear()
	_next_update = 0.0


## The areas set: name -> {latitude, longitude, radius, level}.
func light_areas() -> Dictionary:
	return _areas.duplicate(true)


## The brightness the areas leave at a place of the world.
func area_level(world: Vector3) -> float:
	for i in range(_areas_now.size() - 1, -1, -1):
		var area: Array = _areas_now[i]
		var d: Vector3 = world - area[0]
		d -= area[2] * d.dot(area[2])
		if d.length_squared() <= area[1] * area[1]:
			return area[3]
	return 1.0


func _place_areas() -> void:
	_areas_now.clear()
	var georeference: CesiumGeoreference = atmosphere.celestial_lights.georeference
	if georeference == null or _areas.is_empty():
		return
	var to_engine := georeference.get_tx_ecef_to_engine().basis
	for area in _areas.values():
		var ecef := GeoViewCamera.lla_to_ecef(area.latitude, area.longitude, 0.0)
		var lat := deg_to_rad(area.latitude)
		var lon := deg_to_rad(area.longitude)
		_areas_now.append([to_engine * Vector3(ecef[0] - georeference.get_ecef_x(), ecef[1] - georeference.get_ecef_y(),
				ecef[2] - georeference.get_ecef_z()), area.radius,
				(to_engine * Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))).normalized(), area.level])


func _set_areas(m: ShaderMaterial) -> void:
	m.set_shader_parameter(&"light_area_count", _areas_now.size())
	if _areas_now.is_empty():
		return
	var places := PackedVector4Array()
	var levels := PackedVector4Array()
	for area in _areas_now:
		places.append(Vector4(area[0].x, area[0].y, area[0].z, area[1]))
		levels.append(Vector4(area[2].x, area[2].y, area[2].z, area[3]))
	places.resize(MAX_AREAS)
	levels.resize(MAX_AREAS)
	m.set_shader_parameter(&"light_areas", places)
	m.set_shader_parameter(&"light_area_levels", levels)


func _glowing_node(node: GeometryInstance3D) -> void:
	_glowing[node.get_instance_id()] = node


## The mesh of a node as its tile has it, also while an area has put a dark copy in its place.
static func _own_mesh(node: Node) -> Mesh:
	if node.has_meta(&"lit_mesh"):
		return node.get_meta(&"lit_mesh")
	if node is MultiMeshInstance3D:
		return (node as MultiMeshInstance3D).multimesh.mesh if (node as MultiMeshInstance3D).multimesh != null else null
	return (node as MeshInstance3D).mesh if node is MeshInstance3D else null


## The lamp heads and rooms of a mesh go dark together, by the middle of the mesh: their materials are shared by the city.
func _switch_glowing_nodes() -> void:
	if _areas_now.is_empty() and not _nodes_dark:
		return
	_nodes_dark = not _areas_now.is_empty()
	for id in _glowing.keys():
		var node: GeometryInstance3D = _glowing[id]
		if not is_instance_valid(node):
			_glowing.erase(id)
			continue
		if not node.is_inside_tree(): # tiles out of view leave the tree without being freed
			continue
		var dark := area_level(node.global_transform * node.get_aabb().get_center()) < 0.5
		if node is MultiMeshInstance3D:
			var mm := (node as MultiMeshInstance3D).multimesh
			if mm == null or mm.mesh == null:
				continue
			if dark and not node.has_meta(&"lit_mesh"):
				node.set_meta(&"lit_mesh", mm.mesh)
				mm.mesh = _dark_mesh(mm.mesh)
			elif not dark and node.has_meta(&"lit_mesh"):
				mm.mesh = node.get_meta(&"lit_mesh")
				node.remove_meta(&"lit_mesh")
		elif node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
			var mi := node as MeshInstance3D
			for s in mi.mesh.get_surface_count():
				var m := mi.mesh.surface_get_material(s)
				var copy: Material = _dark_materials.get(m)
				# Another override: the tile is being faded in or out
				var now := mi.get_surface_override_material(s)
				if dark and now == null and _glows(m):
					mi.set_surface_override_material(s, _dark_material(m))
				elif not dark and copy != null and now == copy:
					mi.set_surface_override_material(s, null)
	if not _nodes_dark:
		_dark_materials.clear()
		_dark_meshes.clear()


func _glows(m: Material) -> bool:
	return m != null and (_rooms.has(m.get_instance_id()) or _signs.has(m.get_instance_id()) or _lamp_lit_materials.has(m.get_instance_id()))


func _dark_material(m: Material) -> Material:
	if not _dark_materials.has(m):
		var copy: StandardMaterial3D = m.duplicate()
		copy.emission_enabled = false
		_dark_materials[m] = copy
	return _dark_materials[m]


func _dark_mesh(mesh: Mesh) -> Mesh:
	if not _dark_meshes.has(mesh):
		var copy: Mesh = mesh.duplicate()
		for s in copy.get_surface_count():
			var m := mesh.surface_get_material(s)
			if _glows(m):
				copy.surface_set_material(s, _dark_material(m))
		_dark_meshes[mesh] = copy
	return _dark_meshes[mesh]


# --- Per frame ----------------------------------------------------------------------------

func _process(_delta: float) -> void:
	if atmosphere == null or atmosphere.celestial_lights == null:
		return
	var sun_el: float = atmosphere.celestial_lights.sun_azimuth_elevation.y
	var dark := smoothstep(lights_on_elevation, lights_on_elevation - 4.0, sun_el)
	night = dark if enabled else 0.0
	var exposure := atmosphere.exposure
	var cam := get_viewport().get_camera_3d()
	var cam_pos := cam.global_position if cam != null else Vector3.ZERO
	# Haze and fog between the camera and the lights (they are drawn after the aerial perspective)
	var extinction := atmosphere.haze_extinction_km() / 1000.0
	if atmosphere.fog_light_transmittance(atmosphere.camera_radius_km) < 1.0:
		extinction += atmosphere.fog_extinction_km() / 1000.0
	_levels.clear()
	_place_areas()
	if tileset != null and tileset.has_method(&"update_lights"):
		# Every hour the count starts again, so that it stays exact in the shaders
		tileset.update_lights(dark, flash_time if not is_nan(flash_time) else fmod(Time.get_unix_time_from_system(), 3600.0), extinction)

	# Lamps: their light material glows, the sprites, the real lights near the camera
	for id in _lamp_lit_materials.keys():
		var m: StandardMaterial3D = _lamp_lit_materials[id]
		if not is_instance_valid(m):
			_lamp_lit_materials.erase(id)
			continue
		m.emission_enabled = night > 0.0
		m.emission = lamp_color
		m.emission_energy_multiplier = minf(PI * lamp_luminance * exposure, lamp_max_display) * night \
				* light_level(m.get_meta(&"light_group", STREET_LAMPS))
	# A sprite of sprite_size stands for the lamp: its brightness at the core, at most lamp_max_display
	var sprite_energy := minf(PI * lamp_intensity / (sprite_size * sprite_size * 0.25) * exposure, lamp_max_display) * night
	for group in _sprite_materials:
		var m: ShaderMaterial = _sprite_materials[group]
		m.set_shader_parameter(&"color", Vector3(lamp_color.r, lamp_color.g, lamp_color.b))
		m.set_shader_parameter(&"energy", sprite_energy * light_level(group))
		m.set_shader_parameter(&"size", sprite_size)
		m.set_shader_parameter(&"fade", sprite_fade)
		m.set_shader_parameter(&"extinction", extinction)
		_set_areas(m)
	var now := Time.get_ticks_msec() * 0.001
	if now >= _next_update:
		_next_update = now + 0.25
		_update_lights(cam_pos, exposure)
		_update_glow(cam_pos)
		_switch_glowing_nodes()
	else:
		_place_lights()
		for j in _lights.size():
			if _lights[j].visible:
				_lights[j].light_energy = _lamp_light_energy(exposure) * _light_lamp_level(j)

	_update_lanterns(exposure)
	_update_floods(exposure)

	# Windows
	lit_fraction = window_share()
	var windows_on := night > 0.0 and enabled and window_luminance > 0.0
	if windows_on != _windows_attached:
		if windows_on:
			_attach_windows()
		else:
			_detach_windows()
	if windows_on:
		var energy := minf(PI * window_luminance * exposure, window_max_display) * night * light_level(WINDOWS)
		for id in _facades:
			var w: ShaderMaterial = _facades[id][1]
			if w == null:
				continue
			w.set_shader_parameter(&"energy", energy)
			w.set_shader_parameter(&"lit_fraction", lit_fraction)
			w.set_shader_parameter(&"color", Vector3(window_color.r, window_color.g, window_color.b))
			w.set_shader_parameter(&"extinction", extinction)
			_set_areas(w)

	# Rooms
	var room_energy := minf(PI * room_luminance * exposure, room_max_display) * night
	for id in _rooms.keys():
		var room: StandardMaterial3D = _rooms[id][0]
		if not is_instance_valid(room):
			_rooms.erase(id)
			continue
		room.emission_energy_multiplier = room_energy * room_light(_rooms[id][1], lit_fraction) \
				* light_level(room.get_meta(&"light_group", WINDOWS))
	for id in _signs.keys():
		if is_instance_valid(_signs[id][0]):
			(_signs[id][0] as StandardMaterial3D).emission_energy_multiplier = _signs[id][1] * light_level(_signs[id][0].get_meta(&"light_group"))
		else:
			_signs.erase(id)


## Average illuminance of the lit ground around the camera, from the lamps within a radius that grows with the
## camera's height above them: the fog's and clouds' glow from below, and the exposure.
func _update_glow(camera: Vector3) -> void:
	if night <= 0.0 or lamp_count == 0:
		atmosphere.ground_glow_luminance = 0.0
		atmosphere.artificial_illuminance_lux = 0.0
		return
	var nearest := _lamps_near(camera, 20000.0, 1)
	var height := 50.0
	if not nearest.is_empty():
		height = maxf(camera.y - (nearest[0][1] as Vector3).y, 50.0)
	var radius := clampf(height * 2.0, 300.0, 15000.0)
	var lamps := _lamps_near(camera, radius, 100000).size()
	var lux := lamps * lamp_flux * 0.6 / (PI * radius * radius)
	atmosphere.artificial_illuminance_lux = lux * exposure_weight * night
	atmosphere.ground_glow_luminance = lux * ground_albedo / PI * night
