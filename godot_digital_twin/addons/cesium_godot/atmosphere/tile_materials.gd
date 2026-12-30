class_name TileMaterials
extends Node
## Adds code to the shaders of the tiles' materials, for the nodes that ask for it (BouncedLight, GroundWeather, PlantWind).
##
## The materials of the tiles stay StandardMaterial3D; only the shader behind them gets a few lines more. There is one
## of these nodes per tileset (or one for the whole scene), shared by its users: a material has a single shader, so what
## they add has to go into it together. A user is a node with these methods:
##
##   patches_materials() -> bool                          false: nothing is added for it now
##   material_key(m: BaseMaterial3D) -> String            materials with the same own shader and key share the result
##   patch_material_code(code: String, key: String) -> String   the code with its lines, or "" to leave it as it is
##   material_patched(m: BaseMaterial3D) -> void          the material's shader has changed (its parameters go here)
##
## The code of a user with a lower `order` runs first.

## The tileset whose materials are changed; null: those of the whole scene.
var tileset: Node3D
var count := 0

# StandardMaterial3D instance id -> {ref: WeakRef, own: Godot's shader, state: _shader_state for it}
var _materials := {}
var _asked: Array[int] = [] # materials whose shader is on its way (_ask_shader)
var _shaders := {} # key -> Shader
var _users: Array[Node] = []
var _orders := {}
var _check := 0
static var _all: Array = [] # WeakRefs of these nodes


## The node for `of` (null: the whole scene), made when there is none yet, with `user` added to it.
static func share(user: Node, of: Node3D, order: int) -> TileMaterials:
	var found: TileMaterials = null
	_all = _all.filter(func(ref): return ref.get_ref() != null and not ref.get_ref().is_queued_for_deletion())
	for ref in _all: # not by its group: a node made in this frame is not in the tree yet
		if ref.get_ref().tileset == of:
			found = ref.get_ref()
	if found == null:
		found = TileMaterials.new()
		found.name = "TileMaterials"
		found.tileset = of
		_all.append(weakref(found))
		user.get_tree().root.add_child.call_deferred(found)
	found._users.append(user)
	found._orders[user.get_instance_id()] = order
	found._users.sort_custom(func(a, b): return found._orders[a.get_instance_id()] < found._orders[b.get_instance_id()])
	found.update()
	return found


## `user` needs nothing any more; without users the materials are as they were.
func leave(user: Node) -> void:
	_users.erase(user)
	_orders.erase(user.get_instance_id())
	update()
	if _users.is_empty():
		queue_free()


## To be called when what a user adds has changed (it was switched on or off).
func update() -> void:
	if _active():
		for id in _materials:
			var m: BaseMaterial3D = _materials[id].ref.get_ref()
			if m == null:
				continue
			if (_materials[id].own as RID).is_valid() and _materials[id].state == _shader_state(m):
				_patch(m, _materials[id])
			else:
				_ask_shader(m, _materials[id])
	else:
		_restore()


func _ready() -> void:
	add_to_group(&"_native_shader_source_visualizer") # see _ask_shader
	process_priority = 125
	get_tree().node_added.connect(_on_node_added)
	if tileset != null and tileset.has_signal(&"material_copied"):
		tileset.connect(&"material_copied", add_material)
	var top: Node = tileset if tileset != null else get_tree().root
	for n in top.find_children("*", "GeometryInstance3D", true, false):
		_on_node_added(n)


func _exit_tree() -> void:
	_restore()


func _process(_delta: float) -> void:
	_check += 1
	if _check % 3 == 0:
		_check_materials()


func _active() -> bool:
	return _users.any(func(u): return is_instance_valid(u) and u.patches_materials())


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


## `material` gets the users' code (a lit StandardMaterial3D or a plant's; others are left as they are).
func add_material(material: Material) -> void:
	var m := material as BaseMaterial3D
	# (what only casts the shadows of plants is unlit, and moves)
	if m == null or _materials.has(m.get_instance_id()) \
			or (m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED and not m.has_meta(&"plant")):
		return
	var entry := {"ref": weakref(m), "own": RID(), "state": -1}
	_materials[m.get_instance_id()] = entry
	if _active():
		_ask_shader(m, entry)


## Whether `material` has the users' code now.
func is_patched(material: Material) -> bool:
	return _active() and (_materials.get(material.get_instance_id(), {}).get("own", RID()) as RID).is_valid()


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
	if m == null or not own.is_valid() or not _active():
		return
	entry.own = own
	_patch(m, entry)


func _patch(m: BaseMaterial3D, entry: Dictionary) -> void:
	var active := _users.filter(func(u): return is_instance_valid(u) and u.patches_materials())
	var own := RenderingServer.shader_get_code(entry.own)
	var keys := active.map(func(u): return u.material_key(m))
	var key := "%s|%s|%s" % [active.map(func(u): return _orders[u.get_instance_id()]), keys, own]
	if not _shaders.has(key):
		var code := own
		for i in active.size():
			var more: String = active[i].patch_material_code(code, keys[i])
			if more != "":
				code = more
		var made: Shader = null
		if code != own:
			made = Shader.new()
			made.code = code
		_shaders[key] = made
	var shader: Shader = _shaders[key]
	RenderingServer.material_set_shader(m.get_rid(), shader.get_rid() if shader != null else entry.own)
	if shader != null:
		for u in active:
			u.material_patched(m)


## Materials that got another shader since (a lamp that starts to glow) are given the users' code again.
func _check_materials() -> void:
	count = _materials.size()
	var active := _active()
	for id in _materials.keys():
		var entry: Dictionary = _materials[id]
		var m: BaseMaterial3D = entry.ref.get_ref()
		if m == null:
			_materials.erase(id)
		elif active and entry.state != _shader_state(m):
			_ask_shader(m, entry)


func _restore() -> void:
	for id in _materials:
		var entry: Dictionary = _materials[id]
		var m: BaseMaterial3D = entry.ref.get_ref()
		if m != null and entry.state == _shader_state(m) and (entry.own as RID).is_valid():
			RenderingServer.material_set_shader(m.get_rid(), entry.own)
		entry.own = RID()
		entry.state = -1


## Inserts `head` before the fragment() of a lit spatial shader and `tail` at its end; "" if it cannot be done.
static func insert(code: String, head: String, tail: String) -> String:
	var start := code.find("void fragment()")
	if start < 0 or code.contains("unshaded"):
		return ""
	var depth := 0
	for i in range(code.find("{", start), code.length()):
		var c := code.unicode_at(i)
		if c == 123: # {
			depth += 1
		elif c == 125: # }
			depth -= 1
			if depth == 0:
				return code.substr(0, start) + head + code.substr(start, i - start) + tail + code.substr(i)
	return ""
