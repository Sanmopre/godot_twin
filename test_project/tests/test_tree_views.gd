extends SceneTree
## Headless test of the pictures from many directions that a material can carry (extras.tree_views): the ball and the two
## pictures reach the Godot material, the card keeps its second UVs, and a material with half of the data has none of it.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_tree_views.gd

const TileWriter := preload("res://tests/tile_writer.gd")
const FOLDER := "user://tree_views"


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[views] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	Engine.max_fps = 60
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(TileWriter.LATITUDE, TileWriter.LONGITUDE, TileWriter.GROUND)
	var tileset := Cesium3DTileset.new()
	tileset.url = _write_tileset()
	georeference.add_child(tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	scene.add_child(viewport)
	var camera := GeoViewCamera.new()
	viewport.add_child(camera)
	camera.drive_origin = true
	camera.set_lla(TileWriter.LATITUDE, TileWriter.LONGITUDE, TileWriter.GROUND + 100.0)
	camera.set_view(0.0, -89.0)
	var found := {}
	var start := Time.get_ticks_msec()
	while found.size() < 2 and Time.get_ticks_msec() - start < 20000:
		await process_frame
		for node: Node in tileset.find_children("*", "MeshInstance3D", true, false):
			var mesh: Mesh = node.mesh
			for s in mesh.get_surface_count() if mesh != null else 0:
				var material := mesh.surface_get_material(s)
				if material != null and material.has_meta("plant_name"):
					found[material.get_meta("plant_name")] = [material, mesh.surface_get_arrays(s)]
	var wrong := PackedStringArray()
	if found.size() < 2:
		wrong.append("only %s loaded" % [found.keys()])
	else:
		var whole: Material = found["foliage_far_oak"][0]
		if whole.get_meta("tree_views", Vector4()) != Vector4(0.5, 4.0, -1.0, 6.0) or whole.get_meta("tree_views_grid", 0) != 8:
			wrong.append("the ball is %s, the grid %s" % [whole.get_meta("tree_views", null), whole.get_meta("tree_views_grid", null)])
		for picture: String in ["colour", "normal"]:
			var texture: Texture2D = whole.get_meta("tree_views_" + picture, null)
			if texture == null or texture.get_width() != (16 if picture == "colour" else 32):
				wrong.append("no picture of the " + picture)
		var corners: Variant = found["foliage_far_oak"][1][Mesh.ARRAY_TEX_UV2]
		if corners == null or corners.size() == 0 or not corners[0].is_equal_approx(Vector2(-1, -1)):
			wrong.append("the corners are %s" % [corners])
		if found["foliage_far_half"][0].has_meta("tree_views"):
			wrong.append("half of the data counts as views")
	print("[views] %s %s" % ["PASS" if wrong.is_empty() else "FAIL:", "; ".join(wrong)])
	quit(0 if wrong.is_empty() else 1)


func _picture(side: int) -> Dictionary:
	var image := Image.create(side, side, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.2, 0.4, 0.1))
	return {"uri": "data:image/png;base64," + Marshalls.raw_to_base64(image.save_png_to_buffer())}


## One tile with two cards; the second one's material lacks the picture of the normals.
func _write_tileset() -> String:
	var points := PackedVector3Array([Vector3(-5, 0, 0), Vector3(5, 0, 0), Vector3(5, 10, 0), Vector3(-5, 10, 0)])
	var corners := PackedVector2Array([Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	var data := points.to_byte_array() + corners.to_byte_array() + PackedInt32Array([0, 1, 2, 0, 2, 3]).to_byte_array()
	var views := {"grid": 8, "centre": [0.5, 4.0, -1.0], "radius": 6.0, "colour": 0, "normal": 1}
	var half := views.duplicate()
	half.erase("normal")
	var materials := []
	var primitives := []
	for named: Array in [["foliage_far_oak", views], ["foliage_far_half", half]]:
		primitives.append({"attributes": {"POSITION": 0, "TEXCOORD_0": 1, "TEXCOORD_1": 1}, "indices": 2, "material": materials.size()})
		materials.append({"name": named[0], "alphaMode": "MASK", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}},
			"extras": {"surface_material": "vegetation", "tree_views": named[1]}})
	var folder := ProjectSettings.globalize_path(FOLDER)
	DirAccess.make_dir_recursive_absolute(folder)
	TileWriter._write(FOLDER + "/tree.gltf", {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
		"meshes": [{"primitives": primitives}], "materials": materials, "textures": [{"source": 0}, {"source": 1}], "images": [_picture(16), _picture(32)],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [-5, 0, 0], "max": [5, 10, 0]},
			{"bufferView": 1, "componentType": 5126, "count": 4, "type": "VEC2"}, {"bufferView": 2, "componentType": 5125, "count": 6, "type": "SCALAR"}],
		"bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 48}, {"buffer": 0, "byteOffset": 48, "byteLength": 32}, {"buffer": 0, "byteOffset": 80, "byteLength": 24}],
		"buffers": [{"byteLength": data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(data)}]})
	var sample: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tilesets/sample_city/two_levels.json"))
	TileWriter._write(FOLDER + "/tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": sample.root.transform,
		"boundingVolume": {"box": [0, 0, 5, 20, 0, 0, 0, 20, 0, 0, 0, 10]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "tree.gltf"}}})
	return folder + "/tileset.json"
