extends SceneTree
## Test of PlantWind: the lines for the materials, the clock it shares, where the tile loader finds the foot of each plant,
## and how a pole bends: its top goes downwind, its foot stays, and the same instant is the same picture.
##
## Needs a RenderingDevice (a window or xvfb) for the pictures; headless, only the other parts are tested.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --path test_project --resolution 320x320 --script res://tests/test_plant_wind.gd

const Shaders := preload("res://addons/cesium_godot/atmosphere/plant_wind_shaders.gd")
const FOLDER := "user://plant_wind"

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	Engine.max_fps = 60
	_test_code()
	_test_clock()
	if ClassDB.class_exists("Cesium3DTileset"):
		await _test_loader()
	else:
		_check(false, "GDExtension not loaded")
	if RenderingServer.get_rendering_device() != null:
		await _test_pole()
	else:
		print("[wind] no RenderingDevice: no pictures")
	print("[wind] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _test_code() -> void:
	var code := "shader_type spatial;\nvoid vertex() {\n\tif (true) { UV = UV; }\n}\nvoid fragment() {\n}\n"
	var out := Shaders.with_wind(code, true)
	_check(out.contains("plant_wind_bend(VERTEX, NORMAL, CUSTOM1, MODEL_MATRIX, 1.0)") and out.rfind("CUSTOM1") < out.find("void fragment()"), "code goes into vertex()")
	_check(Shaders.with_wind(code, false).contains("MODEL_MATRIX, 0.0)"), "wood does not flutter")
	_check(Shaders.with_wind(out, true) == "", "code is added once")


func _test_clock() -> void:
	PlantWind.register_globals()
	var a := PlantWind.new()
	var b := PlantWind.new()
	a.shared_time = 1234.5
	b.shared_time = 1234.5
	a._process(0.1)
	b._process(0.7)
	_check(a._wind == b._wind and a.uniforms(a._wind, a._time) == b.uniforms(b._wind, b._time), "computers with one clock draw the same")
	_check(is_equal_approx(a._wind.length(), a.breeze), "a breeze without an Atmosphere")
	# A turn of the wind late in the day moves the gusts a little, not by kilometres
	var worst := 0.0
	for i in 720:
		var angle := i * TAU / 720.0
		var now := _gust_ways(a.uniforms(Vector2.from_angle(angle) * 10.0, 80000.0))
		var then := _gust_ways(a.uniforms(Vector2.from_angle(angle + 0.001) * 10.0, 80000.0))
		for way in 8:
			worst = maxf(worst, absf(now[way] - then[way]))
	_check(worst < 0.01, "gusts do not jump when the wind turns (%.4f)" % worst)
	a.free()
	b.free()


## The share of each of the eight ways in which gusts travel.
func _gust_ways(u: Dictionary) -> Array:
	var shares := []
	for way in 8:
		var angle := way * TAU / 8.0
		var at := Vector3(cos(angle), 0, -sin(angle)) * 80000.0 * Shaders.GUSTS
		var share := 0.0
		for key in [&"plant_wind_gusts_a", &"plant_wind_gusts_b"]:
			var v: Vector4 = u[key]
			if Vector3(v.x, v.y, v.z).distance_to(at.posmod(Shaders.WRAP)) < 1.0:
				share += v.w if key == &"plant_wind_gusts_b" else 1.0 - u[&"plant_wind_gusts_b"].w
		shares.append(share)
	return shares


# --- The loader -----------------------------------------------------------------------------

## Two trees on ground of different height and a bench in the mesh of the tile, and an instanced tree.
func _test_loader() -> void:
	var bark := []
	var leaves := []
	for tree: Vector3 in [Vector3(-6, 0, 0), Vector3(6, 1, 0)]:
		_block(bark, tree + Vector3(0, 3, 0), Vector3(0.3, 6, 0.3))
		_block(bark, tree + Vector3(1, 4, 0), Vector3(2.2, 0.1, 0.1)) # boughs: one touches the trunk, the other the first
		_block(bark, tree + Vector3(2, 4.6, 0), Vector3(0.1, 1.4, 0.1))
		_block(leaves, tree + Vector3(2, 5.5, 0), Vector3(0.6, 0.6, 0.6))
	var bench := []
	_block(bench, Vector3(0, 0.3, 3), Vector3(2, 0.6, 0.5))
	var model := []
	_block(model, Vector3(0, 2, 0), Vector3(0.2, 4, 0.2))
	_write_tileset([[bark, 0], [leaves, 1], [bench, 2]], model)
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
	if tiles.is_empty():
		_check(false, "the tile was loaded")
		return
	var seen := {}
	for node: GeometryInstance3D in [tiles[0]] + tiles[0].find_children("*", "GeometryInstance3D", true, false):
		var mesh: Mesh = node.multimesh.mesh if node is MultiMeshInstance3D else node.mesh
		if mesh == null or node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue
		for s in mesh.get_surface_count():
			var plant := int(mesh.surface_get_material(s).get_meta(&"plant", 0))
			var arrays := mesh.surface_get_arrays(s)
			if node is MultiMeshInstance3D:
				_check(plant == 1 and _foot(arrays, 0).is_equal_approx(Vector4(0, 0, 0, 4)), "an instanced tree stands at its origin")
				continue
			seen[plant] = true
			if plant == 0:
				_check(arrays[Mesh.ARRAY_CUSTOM1] == null or arrays[Mesh.ARRAY_CUSTOM1].is_empty(), "a bench stands still")
				continue
			var good := true
			var up: Vector3 = georeference.get_tx_ecef_to_engine().basis.orthonormalized().inverse() * Vector3.UP
			var feet := {}
			for i in arrays[Mesh.ARRAY_VERTEX].size():
				var foot := _foot(arrays, i)
				var arm: Vector3 = arrays[Mesh.ARRAY_VERTEX][i] - Vector3(foot.x, foot.y, foot.z)
				var high := arm.dot(up)
				feet[foot] = true
				good = good and high > -0.05 and high < 6.1 and (arm - up * high).length() < 3.0 and absf(foot.w - 6.0) < 0.05
			_check(good and feet.size() == 2, "%s: each vertex belongs to its own tree (%d)" % ["wood" if plant == 1 else "leaves", feet.size()])
	_check(seen.size() == 3, "bark, leaves and bench were found")
	scene.queue_free()
	await process_frame


func _foot(arrays: Array, vertex: int) -> Vector4:
	var bytes: PackedByteArray = arrays[Mesh.ARRAY_CUSTOM1]
	return Vector4(bytes.decode_half(vertex * 8), bytes.decode_half(vertex * 8 + 2), bytes.decode_half(vertex * 8 + 4), bytes.decode_half(vertex * 8 + 6))


## Corners of a box as triangles.
func _block(to: Array, middle: Vector3, size: Vector3) -> void:
	var box := BoxMesh.new()
	box.size = size
	for v in box.get_faces():
		to.append(v + middle)


func _write_tileset(merged: Array, model: Array) -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var bytes := PackedByteArray()
	var views := []
	var accessors := []
	for corners: Array in merged.map(func(m): return m[0]) + [model, [Vector3(0, 0, 8), Vector3(3, 0, 8)]]:
		var box := AABB(corners[0], Vector3.ZERO)
		for v in corners:
			box = box.expand(v)
		var part := PackedVector3Array(corners).to_byte_array()
		views.append({"buffer": 0, "byteOffset": bytes.size(), "byteLength": part.size()})
		accessors.append({"bufferView": views.size() - 1, "componentType": 5126, "count": corners.size(), "type": "VEC3",
			"min": [box.position.x, box.position.y, box.position.z], "max": [box.end.x, box.end.y, box.end.z]})
		bytes += part
	_write("plants.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_gpu_instancing"], "scene": 0, "scenes": [{"nodes": [0, 1]}],
		"nodes": [{"mesh": 0}, {"mesh": 1, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": merged.size() + 1}}}}],
		"meshes": [{"primitives": range(merged.size()).map(func(i): return {"attributes": {"POSITION": i}, "material": merged[i][1]})},
			{"primitives": [{"attributes": {"POSITION": merged.size()}, "material": 0}]}],
		"materials": [{"name": "Bark_Plane"}, {"name": "Foliage_Plane"}, {"name": "Wood"}],
		"accessors": accessors, "bufferViews": views,
		"buffers": [{"byteLength": bytes.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(bytes)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "plants.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()


# --- Pictures -------------------------------------------------------------------------------

## A white pole of 10 m, seen from the south, 16 m of the world in the picture.
func _test_pole() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_COLOR
	world.environment.background_color = Color.BLACK
	world.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	world.environment.ambient_light_color = Color.WHITE
	scene.add_child(world)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 16.0
	camera.position = Vector3(0, 6, 20)
	scene.add_child(camera)
	var tiles := Node3D.new()
	scene.add_child(tiles)
	_pole(tiles)
	var atmosphere := Atmosphere.new() # (only its wind; it is not in the scene)
	var wind := PlantWind.new()
	wind.atmosphere = atmosphere
	wind.tileset = tiles
	wind.breeze = 0.0
	wind.easing = 0.0
	wind.shared_time = 100.0
	scene.add_child(wind)
	var still := await _pole_at(5)
	_check(absf(still[0]) < 0.06 and absf(still[1]) < 0.06, "no wind: it stands still (%.2f m at the foot, %.2f m at the top)" % still)
	atmosphere.wind_speed = 20.0
	atmosphere.wind_direction = 270.0 # from the west: to the right
	var east := []
	for i in 8:
		wind.shared_time = 100.0 + i * 1.3
		east.append(await _pole_at(3))
	var tops := east.map(func(e): return e[1])
	_check(tops.min() > 0.0 and tops.max() < 1.6, "a gale bends the top downwind (%.2f to %.2f m)" % [tops.min(), tops.max()])
	_check(tops.max() - tops.min() > 0.08, "and it swings")
	_check(east.all(func(e): return absf(e[0]) < 0.06), "its foot stays")
	wind.shared_time = 100.0
	var again := await _pole_at(3)
	_check(absf(again[1] - tops[0]) < 0.01, "the same instant is the same picture")
	atmosphere.wind_direction = 90.0
	var west := await _pole_at(3)
	_check(west[1] < 0.0, "from the east it bends the other way (%.2f m)" % west[1])
	wind.enabled = false
	var off := await _pole_at(5)
	_check(absf(off[1] - still[1]) < 0.01, "switched off: as without wind")
	scene.queue_free()
	atmosphere.free()
	await process_frame


func _pole(parent: Node3D) -> void:
	var box := BoxMesh.new()
	box.size = Vector3(0.4, 10, 0.4)
	box.subdivide_height = 20
	var arrays := box.get_mesh_arrays()
	var feet := PackedFloat32Array()
	for i in arrays[Mesh.ARRAY_VERTEX].size():
		arrays[Mesh.ARRAY_VERTEX][i] += Vector3(0, 5, 0)
		feet.append_array([0.0, 0.0, 0.0, 10.0])
	arrays[Mesh.ARRAY_CUSTOM1] = feet
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	var material := StandardMaterial3D.new()
	material.set_meta(&"plant", 1)
	mesh.surface_set_material(0, material)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	parent.add_child(node)


## Where the pole is at the foot and near the top (m to the right of its place).
func _pole_at(frames: int) -> Array:
	for i in frames:
		await process_frame
	var picture := root.get_texture().get_image()
	var scale := picture.get_height() / 16.0
	return [0.3, 9.5].map(func(height):
		var y := int(picture.get_height() * 0.5 - (height - 6.0) * scale)
		var sum := 0.0
		var weight := 0.0
		for x in picture.get_width():
			var l := picture.get_pixel(x, y).get_luminance()
			sum += l * (x + 0.5)
			weight += l
		return (sum / maxf(weight, 1e-6) - picture.get_width() * 0.5) / scale)


func _check(ok: bool, what: String) -> void:
	print("[wind] %s: %s" % ["ok" if ok else "FAILED", what])
	if not ok:
		_failures.append(what)
