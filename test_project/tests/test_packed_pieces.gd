extends SceneTree
## Headless test of instanced pieces that lie packed (EXT_meshopt_compression) in a file of their own, as in the detailed
## districts, where many tiles share them: a tile written by the test shows all its instances with all their triangles.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_packed_pieces.gd

const FOLDER := "user://packed_pieces"
## A box: 8 positions (68 bytes) and 12 triangles (36 bytes), packed with meshoptimizer
const PIECE := "oAAAAAEAwAAA/wAAAAEMzAAAgH+AAAAAAT//AAD/////////AAAAAAAAAAAAAAAAAAAAAAAAAAAAAIC/AAAAAAAAgL/h/gD/DwcWoQIHE5EFDwb/AgQCAwB2h1ZneKmGZYlomAFpAAA="
const PLACES := [Vector3(-10, 0, 0), Vector3(0, 0, 0), Vector3(10, 0, 0)]


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[pieces] FAIL: GDExtension not loaded")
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
	var instances := 0
	var triangles := 0
	var box := AABB()
	if not tiles.is_empty():
		for batch: MultiMeshInstance3D in tiles[0].get_instanced_batches():
			instances += batch.multimesh.instance_count
			triangles += batch.multimesh.mesh.get_faces().size() / 3
			box = batch.multimesh.mesh.get_aabb()
	var ok := instances == PLACES.size() and triangles == 12 and box.size.is_equal_approx(Vector3(2, 2, 2))
	print("[pieces] %s: %d instances of a piece with %d triangles, %s" % ["PASS" if ok else "FAIL", instances, triangles, box])
	quit(0 if ok else 1)


## tileset.json with one tile, pieces.gltf, whose instanced mesh lies in piece.bin.
func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var f := FileAccess.open(FOLDER + "/piece.bin", FileAccess.WRITE)
	f.store_buffer(Marshalls.base64_to_raw(PIECE))
	f.close()
	var places := PackedVector3Array(PLACES).to_byte_array()
	_write("pieces.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing", "EXT_meshopt_compression"],
		"extensionsRequired": ["EXT_meshopt_compression"], "scene": 0, "scenes": [{"nodes": [0]}],
		"nodes": [{"mesh": 0, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 0}}}}],
		"meshes": [{"primitives": [{"attributes": {"POSITION": 1}, "indices": 2}], "extras": {"prototype": "piece"}}],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": PLACES.size(), "type": "VEC3"},
			{"bufferView": 1, "componentType": 5126, "count": 8, "type": "VEC3", "min": [-1, 0, -1], "max": [1, 2, 1]},
			{"bufferView": 2, "componentType": 5123, "count": 36, "type": "SCALAR"}],
		"bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": places.size()},
			{"buffer": 2, "byteOffset": 0, "byteLength": 96, "byteStride": 12, "extensions": {"EXT_meshopt_compression":
				{"buffer": 1, "byteOffset": 0, "byteLength": 68, "byteStride": 12, "count": 8, "mode": "ATTRIBUTES"}}},
			{"buffer": 2, "byteOffset": 96, "byteLength": 72, "extensions": {"EXT_meshopt_compression":
				{"buffer": 1, "byteOffset": 68, "byteLength": 36, "byteStride": 2, "count": 36, "mode": "TRIANGLES"}}}],
		"buffers": [{"byteLength": places.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(places)},
			{"byteLength": 104, "uri": "piece.bin"}, {"byteLength": 168, "extensions": {"EXT_meshopt_compression": {"fallback": true}}}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "pieces.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()
