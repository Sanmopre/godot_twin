extends SceneTree
## Headless test of Cesium3DTileset.shadow_shapes and instance_levels: the drawn surfaces cast no shadow and merged,
## simplified ones do, with coarser levels; cut-out surfaces keep their own triangles and material in the shadow maps; a
## detailed instanced model has coarser levels too. With both off, everything is as the file has it.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_shadow_shapes.gd

const FOLDER := "user://shadow_shapes"
const OFF := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
const ON := GeometryInstance3D.SHADOW_CASTING_SETTING_ON
const ONLY := GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY

var _ok := true
var _bytes := PackedByteArray()
var _views := []
var _accessors := []


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[shapes] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _check(good: bool, what: String) -> void:
	print("[shapes] %s: %s" % ["ok" if good else "FAILED", what])
	_ok = _ok and good


func _run() -> void:
	Engine.max_fps = 60
	_write_tileset()
	var with := await _load(true)
	var drawn: Array = with.get("mesh %d" % OFF, [])
	var cast: Array = with.get("mesh %d" % ONLY, [])
	_check(drawn.size() == 3 and not with.has("mesh %d" % ON), "the three drawn surfaces cast nothing")
	_check(cast.size() == 3, "one cut-out, one single-sided and one double-sided surface cast the shadows")
	if cast.size() == 3 and drawn.size() == 3:
		_check(cast[0].transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR and cast[0].triangles == 2 and cast[0].uv, "the cut-out as it is, with its picture's coordinates")
		_check(cast[1].cull == BaseMaterial3D.CULL_BACK and cast[2].cull == BaseMaterial3D.CULL_DISABLED, "each side as it is drawn")
		_check(cast[1].triangles < 200 and cast[1].triangles >= 2, "a flat sheet of 3200 triangles casts with %d" % cast[1].triangles)
		_check(cast[2].triangles < 3000 and not cast[2].levels.is_empty(), "a ball of 4800 with %d, then %s" % [cast[2].triangles, cast[2].levels])
		_check(cast[2].size.is_equal_approx(drawn[1].size) or (cast[2].size - drawn[1].size).length() < 0.1, "and it is as large: %s" % cast[2].size)
	var piece: Array = with.get("piece %d" % OFF, [])
	_check(piece.size() == 3 and not piece[0].levels.is_empty() and not with.has("piece %d" % ON), "the instanced ball has coarser levels")
	var piece_cast: Array = with.get("piece %d" % ONLY, [])
	_check(piece_cast.size() == 3 and piece_cast[0].triangles == 2 and piece_cast[1].cull == BaseMaterial3D.CULL_DISABLED, "its leaf and the ball's shape are only in the shadow maps")
	if piece_cast.size() == 3:
		var areas: Array = piece_cast[2].areas
		_check(areas.min() > 2.0 * 6.0 * 4.0 * 0.9 and piece_cast[2].triangles < 100, "a thin awning covers as much in every level: %s m2" % [areas])

	var without := await _load(false)
	_check(without.get("mesh %d" % ON, []).size() == 3 and without.get("piece %d" % ON, []).size() == 3 and without.size() == 2, "off: the drawn surfaces cast %s" % [without.keys()])
	print("[shapes] %s" % ("PASS" if _ok else "FAIL"))
	quit(0 if _ok else 1)


## The surfaces of the tile: "mesh / piece <shadow setting>" -> [{triangles, levels, ...}]
func _load(shapes: bool) -> Dictionary:
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(39.7392, -104.9903, 1800.0)
	var tileset := Cesium3DTileset.new()
	tileset.shadow_shapes = shapes
	tileset.instance_levels = shapes
	tileset.url = ProjectSettings.globalize_path(FOLDER + "/tileset.json")
	georeference.add_child(tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	scene.add_child(viewport)
	var camera := GeoViewCamera.new()
	viewport.add_child(camera)
	camera.drive_origin = true
	camera.set_lla(39.7392, -104.9903, 1900.0)
	camera.set_view(0.0, -89.0)
	var tiles := []
	var start := Time.get_ticks_msec()
	while tiles.is_empty() and Time.get_ticks_msec() - start < 20000:
		await process_frame
		tiles = tileset.get_children().filter(func(c: Node) -> bool: return c is Cesium3DTile)
	var found := {}
	if not tiles.is_empty():
		for node: GeometryInstance3D in [tiles[0]] + tiles[0].find_children("*", "GeometryInstance3D", true, false):
			var mesh: ArrayMesh = node.multimesh.mesh if node is MultiMeshInstance3D else node.mesh
			var kind := "%s %d" % ["piece" if node is MultiMeshInstance3D else "mesh", node.cast_shadow]
			for s in mesh.get_surface_count():
				var arrays := mesh.surface_get_arrays(s)
				var material: BaseMaterial3D = mesh.surface_get_material(s)
				var levels := []
				var areas := [_area(arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_INDEX])]
				var index_bytes := 2 if mesh.surface_get_array_len(s) <= 65536 else 4
				for level in RenderingServer.mesh_get_surface(mesh.get_rid(), s).get("lods", []):
					levels.append(level.index_data.size() / index_bytes / 3)
					var indices := PackedInt32Array()
					for i in level.index_data.size() / index_bytes:
						indices.append(level.index_data.decode_u16(i * 2) if index_bytes == 2 else level.index_data.decode_u32(i * 4))
					areas.append(_area(arrays[Mesh.ARRAY_VERTEX], indices))
				found.get_or_add(kind, []).append({"triangles": mesh.surface_get_array_index_len(s) / 3, "levels": levels, "areas": areas, "size": mesh.get_aabb().size,
					"transparency": material.transparency, "cull": material.cull_mode, "uv": arrays[Mesh.ARRAY_TEX_UV] != null})
	scene.queue_free()
	await process_frame
	await process_frame
	return found


func _area(vertices: PackedVector3Array, indices: PackedInt32Array) -> float:
	var area := 0.0
	for i in range(0, indices.size(), 3):
		var a := vertices[indices[i]]
		area += (vertices[indices[i + 1]] - a).cross(vertices[indices[i + 2]] - a).length() * 0.5
	return area


func _accessor(data: PackedByteArray, component: int, count: int, type: String, more := {}) -> int:
	_views.append({"buffer": 0, "byteOffset": _bytes.size(), "byteLength": data.size()})
	_bytes.append_array(data)
	_accessors.append({"bufferView": _views.size() - 1, "componentType": component, "count": count, "type": type}.merged(more))
	return _accessors.size() - 1


func _primitive(mesh: PrimitiveMesh, at: Vector3, material: int) -> Dictionary:
	var arrays := mesh.get_mesh_arrays()
	var vertices: PackedVector3Array = Transform3D(Basis.IDENTITY, at) * (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)
	var box := AABB(vertices[0], Vector3.ZERO)
	for v in vertices:
		box = box.expand(v)
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i in range(0, indices.size(), 3): # glTF's winding is the other way round
		var first := indices[i]
		indices[i] = indices[i + 1]
		indices[i + 1] = first
	return {"material": material, "indices": _accessor(indices.to_byte_array(), 5125, indices.size(), "SCALAR"), "attributes": {
		"POSITION": _accessor(vertices.to_byte_array(), 5126, vertices.size(), "VEC3",
				{"min": [box.position.x, box.position.y, box.position.z], "max": [box.end.x, box.end.y, box.end.z]}),
		"NORMAL": _accessor((arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array).to_byte_array(), 5126, vertices.size(), "VEC3"),
		"TEXCOORD_0": _accessor((arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array).to_byte_array(), 5126, vertices.size(), "VEC2")}}


## tileset.json with one tile: a fine flat sheet, a fine ball (double-sided) and a cut-out, and the ball as instanced pieces.
func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var sheet := PlaneMesh.new()
	sheet.size = Vector2(20, 20)
	sheet.subdivide_width = 39
	sheet.subdivide_depth = 39
	var ball := SphereMesh.new()
	ball.radial_segments = 60
	ball.rings = 39
	ball.radius = 1.5
	ball.height = 3.0
	var leaf := PlaneMesh.new()
	var awning := BoxMesh.new()
	awning.size = Vector3(6, 0.03, 4)
	awning.subdivide_width = 11
	awning.subdivide_depth = 7
	var picture := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	picture.fill(Color(0.2, 0.6, 0.2, 1.0))
	var merged := [_primitive(sheet, Vector3.ZERO, 0), _primitive(ball, Vector3(0, 3, 0), 1), _primitive(leaf, Vector3(6, 3, 0), 2)]
	var single := [_primitive(ball, Vector3.ZERO, 1), _primitive(leaf, Vector3(0, 2, 0), 2)]
	var plate := [_primitive(awning, Vector3.ZERO, 0)]
	var places := _accessor(PackedVector3Array([Vector3(-6, 3, 0), Vector3(6, 6, 0)]).to_byte_array(), 5126, 2, "VEC3")
	_write("shapes.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing"], "scene": 0, "scenes": [{"nodes": [0, 1, 2]}],
		"nodes": [{"mesh": 0}, {"mesh": 1, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": places}}}},
			{"mesh": 2, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": places}}}}],
		"meshes": [{"primitives": merged}, {"primitives": single, "extras": {"prototype": "ball"}},
			{"primitives": plate, "extras": {"prototype": "awning"}}],
		"materials": [{}, {"doubleSided": true}, {"doubleSided": true, "alphaMode": "MASK", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}],
		"textures": [{"source": 0}], "images": [{"uri": "data:image/png;base64," + Marshalls.raw_to_base64(picture.save_png_to_buffer())}],
		"accessors": _accessors, "bufferViews": _views,
		"buffers": [{"byteLength": _bytes.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(_bytes)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "shapes.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
