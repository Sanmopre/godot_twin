extends SceneTree
## Headless test of what moves by itself (glTF material extras.motion and motion_values): the materials carry both as metas,
## an instanced model keeps the places of its copies, and what moves casts its own shadow instead of a part of the merged one.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_motion.gd

const FOLDER := "user://motion"


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[motion] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	Engine.max_fps = 60
	_write_tileset()
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(39.7392, -104.9903, 1800.0)
	var tileset := Cesium3DTileset.new()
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
	var drawn := {}
	var shadows := {}
	var places := []
	if not tiles.is_empty():
		for node: GeometryInstance3D in [tiles[0]] + tiles[0].find_children("*", "GeometryInstance3D", true, false):
			var mesh: Mesh = node.multimesh.mesh if node is MultiMeshInstance3D else node.mesh
			if mesh == null:
				continue
			for s in mesh.get_surface_count():
				var material := mesh.surface_get_material(s)
				var kind := str(material.get_meta(&"motion", "none"))
				if node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
					shadows[kind] = true
				else:
					drawn[kind] = material.get_meta(&"motion_values", Vector4.ZERO)
				if kind == "rotor":
					places = Array(node.multimesh.get_meta(&"transforms", PackedFloat32Array()))
	var ok := drawn == {"none": Vector4.ZERO, "flag": Vector4(1.5, 0, 0, 0), "signal": Vector4(2, 0, 0, 0), "rotor": Vector4(4, 16, 0, 0)}
	print("[motion] drawn: %s %s" % [drawn, "ok" if ok else "FAIL"])
	# The flag and the rotor cast shadows of their own; the wall and the lamp, which stay where they are, share one
	var own := shadows.has("flag") and shadows.has("rotor") and shadows.has("none") and not shadows.has("signal")
	print("[motion] shadows: %s %s" % [shadows.keys(), "ok" if own else "FAIL"])
	var kept := places.size() == 24
	print("[motion] places of the copies: %d numbers %s" % [places.size(), "ok" if kept else "FAIL"])
	print("[motion] %s" % ("PASS" if ok and own and kept else "FAIL"))
	quit(0 if ok and own and kept else 1)


## tileset.json with one tile: a wall, a flag and a lamp in the mesh of the tile, a tower of two parts and its rotor as instanced pieces.
func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var corners := PackedVector3Array([Vector3(-5, 1, -5), Vector3(5, 1, -5), Vector3(0, 1, 5)]).to_byte_array()
	var places := PackedVector3Array([Vector3(-10, 0, 0), Vector3(10, 0, 0)]).to_byte_array()
	var bytes := corners + places
	var part := func(material: int) -> Dictionary: return {"attributes": {"POSITION": 0}, "material": material}
	_write("moves.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing"], "scene": 0, "scenes": [{"nodes": [0, 1]}],
		"nodes": [{"mesh": 0}, {"mesh": 1, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 1}}}}],
		"meshes": [{"primitives": [part.call(0), part.call(1), part.call(2)]}, {"primitives": [part.call(0), part.call(2), part.call(3)], "extras": {"prototype": "turbine"}}],
		"materials": [{"doubleSided": true}, {"doubleSided": true, "extras": {"motion": "flag", "motion_values": [1.5]}},
			{"doubleSided": true, "extras": {"motion": "signal", "motion_values": [2]}},
			{"doubleSided": true, "extras": {"motion": "rotor", "motion_values": [4, 16]}}],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-5, 1, -5], "max": [5, 1, 5]},
			{"bufferView": 1, "componentType": 5126, "count": 2, "type": "VEC3"}],
		"bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 24}],
		"buffers": [{"byteLength": 60, "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(bytes)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "moves.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
