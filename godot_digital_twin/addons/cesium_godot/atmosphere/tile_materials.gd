class_name TileMaterials
extends Node
## Adds code to the shaders of the tiles' materials, for the nodes that ask for it (in Iris: bounced light, wet ground,
## plants in the wind).
##
## The materials of the tiles stay StandardMaterial3D; only the shader behind them is replaced by one of the same look
## (surface_shader.gd) with a few lines more. There is one of these nodes per tileset (or one for the whole scene), shared by
## its users: a material has a single shader, so what they add has to go into it together. A user is a node with these methods:
##
##   patches_materials() -> bool                          false: nothing is added for it now
##   material_key(m: BaseMaterial3D) -> String            materials of one kind with the same key share the shader
##   material_lines(kind, key: String) -> Lines           what it adds (SurfaceShader.Kind, SurfaceShader.Lines), or null
##   material_patched(m: BaseMaterial3D) -> void          the material has its shader (its parameters go here)
##
## The code of a user with a lower `order` runs first.

const SurfaceShader := preload("surface_shader.gd")

## The tileset whose materials are changed; null: those of the whole scene.
var tileset: Node3D
## Materials known, and shaders made for them.
var count := 0
var shader_count: int:
	get: return _shaders.size()

# StandardMaterial3D instance id -> {ref: WeakRef, state: _shader_state when it got its shader, or -1, patched: lines were added}
var _materials := {}
var _shaders := {} # [kind, orders and keys of the users] -> Shader, also in the metadata of its materials
var _users: Array[Node] = []
var _orders := {}
var _check := 0
static var _told := {} # what the shader does not have and has been warned about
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
	found.join(user, order)
	return found


## `user` adds its code from now on.
func join(user: Node, order: int) -> void:
	_users.append(user)
	_orders[user.get_instance_id()] = order
	_users.sort_custom(func(a, b): return _orders[a.get_instance_id()] < _orders[b.get_instance_id()])
	update()


## `user` needs nothing any more; without users the materials look as they were.
func leave(user: Node) -> void:
	_users.erase(user)
	_orders.erase(user.get_instance_id())
	update()
	if _users.is_empty():
		queue_free()


## To be called when what a user adds has changed (it was switched on or off).
func update() -> void:
	if not _active():
		_restore()
		return
	for id in _materials:
		var m: BaseMaterial3D = _materials[id].ref.get_ref()
		if m != null:
			_patch(m, _materials[id])


func _ready() -> void:
	process_priority = 125
	TileNodes.follow(self, tileset, _add_node)
	if tileset != null and tileset.has_signal(&"material_copied"):
		tileset.connect(&"material_copied", add_material)


func _exit_tree() -> void:
	_restore()


func _process(_delta: float) -> void:
	_check += 1
	if _check % 3 == 0:
		_check_materials()


func _active() -> bool:
	return _users.any(func(u): return is_instance_valid(u) and u.patches_materials())


func _add_node(node: GeometryInstance3D) -> void:
	_add_materials.call_deferred(node) # (after whoever gives it other materials)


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


## `material` gets the users' code (a lit StandardMaterial3D, or one of a thing that moves; others are left as they are).
func add_material(material: Material) -> void:
	var m := material as BaseMaterial3D
	# (what only casts the shadows of plants, flags and the like is unlit, and moves)
	if m == null or _materials.has(m.get_instance_id()) \
			or (m.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED and not m.has_meta(&"plant") and not m.has_meta(&"motion")):
		return
	var entry := {"ref": weakref(m), "state": -1, "patched": false}
	_materials[m.get_instance_id()] = entry
	if _active():
		_patch(m, entry)


## Whether `material` has the users' code now.
func is_patched(material: Material) -> bool:
	return _materials.get(material.get_instance_id(), {}).get("patched", false)


## What decides the shader of a tile's StandardMaterial3D and may change while it is in use.
static func _shader_state(m: BaseMaterial3D) -> int:
	return int(m.emission_enabled) | m.transparency << 1 | m.distance_fade_mode << 4 | m.shading_mode << 7


func _patch(m: BaseMaterial3D, entry: Dictionary) -> void:
	entry.state = _shader_state(m)
	entry.patched = false
	var missing := SurfaceShader.missing(m)
	if missing != "":
		if not _told.has(missing):
			_told[missing] = true
			push_warning("TileMaterials: materials with %s keep Godot's shader, without bounced light, weather and wind" % missing)
		return
	var active := _users.filter(func(u): return is_instance_valid(u) and u.patches_materials())
	var kind := SurfaceShader.Kind.new(m)
	var keys := active.map(func(u): return u.material_key(m))
	var shader := _shader(kind, active, keys)
	if shader == null:
		_give_back(m)
		return
	_set_shader(m, shader)
	entry.patched = true
	for u in active:
		u.material_patched(m)


## The shader for a kind of material with the lines of `users`; null when they add none.
func _shader(kind: SurfaceShader.Kind, users: Array, keys: Array) -> Shader:
	var key := [kind.key(), users.map(func(u): return _orders[u.get_instance_id()]), keys]
	if not _shaders.has(key):
		var added: Array[SurfaceShader.Lines] = []
		for i in users.size():
			var lines: SurfaceShader.Lines = users[i].material_lines(kind, keys[i])
			if lines != null:
				added.append(lines)
		_shaders[key] = _make(kind, added) if not added.is_empty() else null
	return _shaders[key]


static func _make(kind: SurfaceShader.Kind, added: Array[SurfaceShader.Lines]) -> Shader:
	var shader := Shader.new()
	shader.code = SurfaceShader.code(kind, added)
	return shader


static func _set_shader(m: BaseMaterial3D, shader: Shader) -> void:
	# get_rid() makes Godot's own shader where a property has changed, or it would come later and replace this one
	RenderingServer.material_set_shader(m.get_rid(), shader.get_rid())
	m.set_meta(&"tile_shader", shader) # lives as long as the material


## A material with added lines gets the shader without any (Godot's own cannot be asked for).
func _give_back(m: BaseMaterial3D) -> void:
	if m.has_meta(&"tile_shader"):
		var kind := SurfaceShader.Kind.new(m)
		var key := [kind.key()]
		if not _shaders.has(key):
			_shaders[key] = _make(kind, [])
		_set_shader(m, _shaders[key])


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
			_patch(m, entry)


func _restore() -> void:
	for id in _materials:
		var entry: Dictionary = _materials[id]
		var m: BaseMaterial3D = entry.ref.get_ref()
		if m != null and entry.patched:
			_give_back(m)
		entry.patched = false
		entry.state = -1
