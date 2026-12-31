extends SceneTree
## Headless test: triangles without width (three corners in one line) of a double-sided surface are gone from the mesh, without
## a gap: the triangle on their long side is cut at the corner in the middle. Drawn, a pixel of such a triangle has no valid
## position or colour, and the glow spreads it into a white flash. A single-sided surface keeps its triangles.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_slivers.gd

const FOLDER := "user://slivers"
const SIZE := Vector2(8, 3)

var _ok := true
var _bytes := PackedByteArray()
var _views := []
var _accessors := []


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[slivers] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _check(good: bool, what: String) -> void:
	print("[slivers] %s: %s" % ["ok" if good else "FAILED", what])
	_ok = _ok and good


func _run() -> void:
	Engine.max_fps = 60
	_write_tileset()
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(39.7392, -104.9903, 1800.0)
	var tileset := Cesium3DTileset.new()
	tileset.shadow_shapes = false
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
	var meshes := []
	var start := Time.get_ticks_msec()
	while meshes.is_empty() and Time.get_ticks_msec() - start < 20000:
		await process_frame
		meshes = tileset.get_children().filter(func(c: Node) -> bool: return c is Cesium3DTile)
	_check(meshes.size() == 1 and meshes[0].mesh.get_surface_count() == 2, "the tile is loaded")
	if _ok:
		for s in 2:
			var material: BaseMaterial3D = meshes[0].mesh.surface_get_material(s)
			var two_sided := material.cull_mode == BaseMaterial3D.CULL_DISABLED
			var arrays: Array = meshes[0].mesh.surface_get_arrays(s)
			var found := _measure(arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_INDEX])
			if two_sided:
				_check(found.slivers == 0, "two-sided: no sliver left (%s)" % found)
				_check(found.open == _outline().size(), "and no gap: only its outline is open")
			else:
				_check(found.slivers == 4, "single-sided: as the file has it (%s)" % found)
			_check(absf(found.area - SIZE.x * SIZE.y) < 0.001, "it covers what it covered")
	print("[slivers] %s" % ("PASS" if _ok else "FAIL"))
	quit(0 if _ok else 1)


## Triangles thinner than 0.01 mm, the area, and the edges with a triangle on one side only.
func _measure(v: PackedVector3Array, indices: PackedInt32Array) -> Dictionary:
	var out := {"triangles": indices.size() / 3, "slivers": 0, "area": 0.0, "open": 0}
	var edges := {}
	for i in range(0, indices.size(), 3):
		var t := [indices[i], indices[i + 1], indices[i + 2]]
		var twice := (v[t[1]] - v[t[0]]).cross(v[t[2]] - v[t[0]]).length()
		out.area += twice * 0.5
		var longest := maxf(v[t[0]].distance_to(v[t[1]]), maxf(v[t[1]].distance_to(v[t[2]]), v[t[2]].distance_to(v[t[0]])))
		if twice <= longest * 1e-5:
			out.slivers += 1
		for c in 3:
			edges[Vector2i(t[c], t[(c + 1) % 3])] = true
	for e: Vector2i in edges:
		if not edges.has(Vector2i(e.y, e.x)):
			out.open += 1
	return out


## A rectangle with two more points on one side and one on another.
func _outline() -> PackedVector3Array:
	return PackedVector3Array([Vector3(0, 0, 0), Vector3(2, 0, 0), Vector3(5, 0, 0), Vector3(SIZE.x, 0, 0),
		Vector3(SIZE.x, 0, -SIZE.y), Vector3(3, 0, -SIZE.y), Vector3(0, 0, -SIZE.y)])


func _accessor(data: PackedByteArray, component: int, count: int, type: String, more := {}) -> int:
	_views.append({"buffer": 0, "byteOffset": _bytes.size(), "byteLength": data.size()})
	_bytes.append_array(data)
	_accessors.append({"bufferView": _views.size() - 1, "componentType": component, "count": count, "type": type}.merged(more))
	return _accessors.size() - 1


func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var points := _outline()
	# The slivers (0 1 2), (0 2 3) and (4 5 6) as a careless cut makes them, one with two corners in one place, and the rest
	var indices := PackedInt32Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 0, 3, 4, 0, 4, 6, 3, 3, 4])
	var normals := PackedVector3Array()
	for p in points:
		normals.append(Vector3.UP)
	var attributes := {
		"POSITION": _accessor(points.to_byte_array(), 5126, points.size(), "VEC3", {"min": [0, 0, -SIZE.y], "max": [SIZE.x, 0, 0]}),
		"NORMAL": _accessor(normals.to_byte_array(), 5126, points.size(), "VEC3")}
	var corners := _accessor(indices.to_byte_array(), 5125, indices.size(), "SCALAR")
	_write("sheet.gltf", {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
		"meshes": [{"primitives": [{"material": 0, "indices": corners, "attributes": attributes}, {"material": 1, "indices": corners, "attributes": attributes}]}],
		"materials": [{"doubleSided": true}, {}], "accessors": _accessors, "bufferViews": _views,
		"buffers": [{"byteLength": _bytes.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(_bytes)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "sheet.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
