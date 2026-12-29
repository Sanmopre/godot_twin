extends SceneTree
## Headless test of NightLights with street lamps, on a small tileset written by the test: three instanced lamps, each a post
## (of the surface material "light" or "painted_metal") and a bulb of "light". With and without
## Cesium3DTileset.lod_fade_seconds (which cuts instanced models in pieces, one per material) there are three lamps, and
## their light is at the top of the post.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_night_lamps.gd

const FOLDER := "user://night_lamps"
const HEIGHT := 5.0
const PLACES := [Vector3(-10, 0, 0), Vector3(0, 0, 0), Vector3(10, 0, 0)]

var _failures: Array[String] = []


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[lamps] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	Engine.max_fps = 60
	for post in ["light", "painted_metal"]:
		_write_tileset(post)
		for seconds in [0.0, 0.5]:
			await _count(seconds, post)
	print("[lamps] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _count(fade: float, post: String) -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(39.7392, -104.9903, 1800.0)
	var tileset := Cesium3DTileset.new()
	tileset.url = ProjectSettings.globalize_path(FOLDER + "/tileset.json")
	tileset.lod_fade_seconds = fade
	georeference.add_child(tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	scene.add_child(viewport)
	var camera := GeoViewCamera.new()
	viewport.add_child(camera)
	camera.drive_origin = true
	camera.set_lla(39.7392, -104.9903, 1900.0)
	camera.set_view(0.0, -89.0)
	var lights := NightLights.new()
	lights.tileset = tileset
	scene.add_child(lights)
	var start := Time.get_ticks_msec()
	while lights.lamp_count == 0 and Time.get_ticks_msec() - start < 20000:
		await process_frame
	for i in 5:
		await process_frame
	var what := "post of %s, lod_fade_seconds %.1f" % [post, fade]
	_check(lights.lamp_count == PLACES.size(), "%s: %d lamps" % [what, lights.lamp_count])
	_check(lights._lamp_lit_materials.size() == 1, "%s: the bulb is the light" % what)
	scene.queue_free()
	await process_frame


## tileset.json with one tile, lamps.gltf: boxes for the post and the bulb, instanced (EXT_mesh_gpu_instancing).
func _write_tileset(post: String) -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var data := PackedByteArray()
	var views := []
	var accessors := []
	var add := func(values: PackedByteArray, info: Dictionary) -> int:
		views.append({"buffer": 0, "byteOffset": data.size(), "byteLength": values.size()})
		data.append_array(values)
		info["bufferView"] = views.size() - 1
		accessors.append(info)
		return accessors.size() - 1
	var primitives := []
	for part in [[AABB(Vector3(-0.1, 0, -0.1), Vector3(0.2, HEIGHT - 0.4, 0.2)), 0], [AABB(Vector3(-0.2, HEIGHT - 0.4, -0.2), Vector3(0.4, 0.4, 0.4)), 1]]:
		var box: AABB = part[0]
		var points := PackedVector3Array()
		for i in 8:
			points.append(box.get_endpoint(i))
		var sides := PackedInt32Array([0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3])
		primitives.append({"material": part[1], "attributes": {"POSITION": add.call(points.to_byte_array(), {"componentType": 5126, "count": 8,
				"type": "VEC3", "min": [box.position.x, box.position.y, box.position.z], "max": [box.end.x, box.end.y, box.end.z]})},
			"indices": add.call(sides.to_byte_array(), {"componentType": 5125, "count": sides.size(), "type": "SCALAR"})})
	var places := add.call(PackedVector3Array(PLACES).to_byte_array(), {"componentType": 5126, "count": PLACES.size(), "type": "VEC3"}) as int
	var material := func(colour: Array, surface: String) -> Dictionary:
		return {"pbrMetallicRoughness": {"baseColorFactor": colour}, "extras": {"surface_material": surface}}
	_write("lamps.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing"], "scene": 0, "scenes": [{"nodes": [0]}],
		"nodes": [{"mesh": 0, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": places}}}}],
		"meshes": [{"primitives": primitives, "extras": {"prototype": "lamp"}}], "materials": [material.call([0.1, 0.1, 0.1, 1], post), material.call([1, 0.9, 0.7, 1], "light")],
		"accessors": accessors, "bufferViews": views,
		"buffers": [{"byteLength": data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(data)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "lamps.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()


func _check(ok: bool, what: String) -> void:
	print("[lamps] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
