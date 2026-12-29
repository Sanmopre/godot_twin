extends SceneTree
## Headless test of stand-ins for shadows (glTF material extras.shadow_stand_in and shadow_only): the detailed surface is
## drawn and casts no shadow, the simple one is only in the shadow maps, opaque although the file says transparent.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_shadow_stand_in.gd

const FOLDER := "user://shadow_stand_in"


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[shadows] FAIL: GDExtension not loaded")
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
	var ok := not tiles.is_empty()
	if ok:
		var found := {}                    # shadow setting -> [meshes, triangles, transparency]
		for node: GeometryInstance3D in [tiles[0]] + tiles[0].find_children("*", "GeometryInstance3D", true, false):
			var one: Mesh = node.multimesh.mesh if node is MultiMeshInstance3D else node.mesh
			if one == null:
				continue
			var kind := "piece" if node is MultiMeshInstance3D else "mesh"
			found["%s %d" % [kind, node.cast_shadow]] = [one.get_surface_count(), one.surface_get_material(0).transparency, one.surface_get_material(0).albedo_color.a]
		var off := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var only := GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		print("[shadows] ", found)
		ok = found.size() == 4
		for kind in ["mesh", "piece"]:
			ok = ok and found.has("%s %d" % [kind, off]) and found.get("%s %d" % [kind, only]) == [1, BaseMaterial3D.TRANSPARENCY_DISABLED, 1.0]
	print("[shadows] %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)


## tileset.json with one tile: a triangle and its stand-in, once in the mesh of the tile and once as instanced pieces.
func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var corners := PackedVector3Array([Vector3(-5, 1, -5), Vector3(5, 1, -5), Vector3(0, 1, 5)]).to_byte_array()
	var places := PackedVector3Array([Vector3(-10, 0, 0), Vector3(10, 0, 0)]).to_byte_array()
	var bytes := corners + places
	var at := {"POSITION": 0}
	var instancing := {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 1}}}
	_write("stand_in.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing"], "scene": 0, "scenes": [{"nodes": [0, 1, 2, 3]}],
		"nodes": [{"mesh": 0}, {"mesh": 1}, {"mesh": 2, "extensions": instancing}, {"mesh": 3, "extensions": instancing}],
		"meshes": [{"primitives": [{"attributes": at, "material": 0}]}, {"primitives": [{"attributes": at, "material": 1}]},
			{"primitives": [{"attributes": at, "material": 0}], "extras": {"prototype": "detail"}},
			{"primitives": [{"attributes": at, "material": 1}], "extras": {"prototype": "simple"}}],
		"materials": [{"doubleSided": true, "extras": {"shadow_stand_in": true}},
			{"doubleSided": true, "alphaMode": "BLEND", "pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1, 0]}, "extras": {"shadow_only": true}}],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-5, 1, -5], "max": [5, 1, 5]},
			{"bufferView": 1, "componentType": 5126, "count": 2, "type": "VEC3"}],
		"bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 24}],
		"buffers": [{"byteLength": 60, "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(bytes)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "stand_in.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
