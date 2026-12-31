extends SceneTree
## Headless test of the features of tiles (EXT_mesh_features, EXT_instance_features, EXT_structural_metadata) and of
## TileBuildings: a tile written by the test holds two buildings (blocks), each with a repeated piece on its roof. Rays name
## the building and what it is made of; a building in another state goes from the tile, with its pieces, and the tileset of the
## state stands in its place; back to intact.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_tile_buildings.gd

const FOLDER := "user://tile_buildings"
const LAT := 39.7392
const LON := -104.9903
const M := 1.0 / 111320.0 # about a metre, in degrees of latitude

var _failures := 0
var _georeference: CesiumGeoreference
var _tileset: Cesium3DTileset


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[buildings] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("[buildings] %s: %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		_failures += 1


func _until(condition: Callable, seconds := 20.0) -> bool:
	var start := Time.get_ticks_msec()
	while not condition.call():
		if Time.get_ticks_msec() - start > seconds * 1000.0:
			return false
		await process_frame
	return true


func _run() -> void:
	Engine.max_fps = 60
	_write_tileset()
	var scene := Node3D.new()
	root.add_child(scene)
	_georeference = CesiumGeoreference.new()
	scene.add_child(_georeference)
	_georeference.set_origin_lla(LAT, LON, 1800.0)
	_tileset = Cesium3DTileset.new()
	_tileset.url = ProjectSettings.globalize_path(FOLDER + "/tileset.json")
	_tileset.build_ray_data = true
	_georeference.add_child(_tileset)
	var buildings := TileBuildings.new()
	buildings.tileset = _tileset
	scene.add_child(buildings)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	scene.add_child(viewport)
	var camera := GeoViewCamera.new()
	viewport.add_child(camera)
	camera.drive_origin = true
	camera.set_lla(LAT, LON, 1900.0)
	camera.set_view(0.0, -89.0)

	_check(await _until(func(): return _tile(_tileset) != null and buildings.is_loaded), "the tile and the list of buildings load")
	if _failures > 0:
		return _finish()

	print("== who is who")
	_check(buildings.count() == 2, "two buildings in the list")
	var a := _down(-20.0)
	var b := _down(20.0)
	_check(TileBuildings.ref_of_hit(a) == "a" and TileBuildings.ref_of_hit(b) == "b", "rays name the building: %s, %s" % [a.get("feature"), b.get("feature")])
	_check(a.get("feature", {}).get("height") == 6.0 and str(a.get("feature", {}).get("name")) == "Casa Ñ", "with its height and name")
	_check(a.get("surface_material") == "brick", "and what it is made of (%s)" % a.get("surface_material"))
	_check(buildings.building_at(LAT, _lon(20.0)) == "b" and buildings.building_at(LAT, LON) == "", "the building at a place")
	var near := buildings.buildings_near(LAT, _lon(-10.0), 12.0)
	_check(near.size() == 1 and near[0].ref == "a" and absf(near[0].distance - 5.0) < 0.2, "the buildings near a place: %s" % [near])
	_check(_instances() == 2 and _triangles() == 24, "both are drawn, with their pieces")

	var walls: Array[Node] = _tile(_tileset).find_children("*", "MeshInstance3D", true, false)
	if _tile(_tileset) is MeshInstance3D:
		walls.append(_tile(_tileset))
	var layouts := walls.filter(func(w): return w.mesh != null and w.mesh.get_surface_count() > 0).map(
			func(w): return w.mesh.surface_get_material(0).get_meta(&"facade", PackedFloat32Array()))
	_check(layouts.has(PackedFloat32Array([2, 3, 0.25, 0.75, 0.5, 6, 9, 1])), "and how the windows lie in the picture of its wall")

	print("== another state")
	_check(buildings.set_state("a", "gone") != "" and buildings.set_state("x", "collapsed") != "", "unknown states and buildings are refused")
	_check(buildings.set_state("b", "collapsed") != "", "a building without other states too")
	var shown := []
	var light := LightStandIn.new()
	light.add_to_group(GeoViews.TILE_VIEWS)
	root.add_child(light)
	buildings.state_shown.connect(func(ref: String, state: String): shown.append([ref, state]))
	_check(buildings.set_state("a", "collapsed") == "", "building a collapses")
	_check(TileBuildings.ref_of_hit(_down(-20.0)) == "a" and absf(_height(_down(-20.0)) - 6.0) < 0.2, "it stands until the other state has loaded")
	_check(await _until(func(): return not shown.is_empty()), "the other state is shown")
	_check(_triangles() == 12 and _instances() == 1, "it left the tile, with its piece (%d triangles, %d pieces)" % [_triangles(), _instances()])
	_check(_down(-20.0).is_empty(), "rays go through where it stood")
	_check(TileBuildings.ref_of_hit(_down(20.0)) == "b", "the other one still stands")
	var companions := get_nodes_in_group(TileBuildings.COMPANIONS)
	_check(companions.size() == 1 and companions[0].visible, "one tileset of a state is there")
	var its_mesh: Array[Node] = companions[0].find_children("*", "MeshInstance3D", true, false) if companions.size() == 1 else []
	_check(not its_mesh.is_empty() and TileBuildings.is_part_of(_tileset, its_mesh[0]), "its meshes count as the tileset's (for the light)")
	_check(light.refreshes == 1, "the light around it is worked out again")
	var rubble := _down(-20.0, companions[0]) if companions.size() == 1 else {}
	_check(TileBuildings.ref_of_hit(rubble) == "a" and absf(_height(rubble) - 2.0) < 0.2, "a heap 2 m high in its place (%.2f m)" % _height(rubble))
	_check(buildings.get_state("a") == "collapsed" and buildings.get_changed() == {"a": "collapsed"}, "its state is known")

	print("== intact again")
	shown.clear()
	buildings.reset()
	_check(await _until(func(): return not shown.is_empty()), "it is shown")
	_check(_triangles() == 24 and _instances() == 2 and absf(_height(_down(-20.0)) - 6.0) < 0.2, "as it was")
	await process_frame
	await process_frame
	_check(get_nodes_in_group(TileBuildings.COMPANIONS).is_empty(), "the tileset of the state is gone")

	print("== everything hidden")
	_tileset.hidden_features = PackedStringArray(["a", "b"])
	_check(await _until(func(): return not _tileset.is_hiding_features()) and _triangles() == 0 and _instances() == 0, "an empty tile")
	_tileset.hidden_features = PackedStringArray()
	_check(await _until(func(): return not _tileset.is_hiding_features()) and _triangles() == 24, "and full again")
	_finish()


func _finish() -> void:
	print("[buildings] %s" % ("PASS" if _failures == 0 else "FAIL: %d" % _failures))
	quit(0 if _failures == 0 else 1)


func _tile(tileset: Cesium3DTileset) -> Cesium3DTile:
	for c in tileset.get_children():
		if c is Cesium3DTile:
			return c
	return null


func _triangles() -> int:
	var t := _tile(_tileset)
	return t.mesh.get_faces().size() / 3 if t != null and t.mesh != null else 0


func _instances() -> int:
	var n := 0
	var t := _tile(_tileset)
	if t != null:
		for batch: MultiMeshInstance3D in t.get_instanced_batches():
			n += batch.multimesh.instance_count
	return n


func _lon(east: float) -> float:
	return LON + east * M / cos(deg_to_rad(LAT))


func _engine(east: float, height: float) -> Vector3:
	var e := GeoViewCamera.lla_to_ecef(LAT, _lon(east), height)
	return _georeference.get_tx_ecef_to_engine().basis * Vector3(e[0] - _georeference.get_ecef_x(), e[1] - _georeference.get_ecef_y(), e[2] - _georeference.get_ecef_z())


## A ray straight down, `east` metres from the middle.
func _down(east: float, tileset := _tileset) -> Dictionary:
	return tileset.raycast(_engine(east, 1850.0), _engine(east, 1790.0))


## Height of a hit above the ground of the tile (1800 m).
func _height(hit: Dictionary) -> float:
	return -INF if hit.is_empty() else 1850.0 - _engine(-20.0, 1850.0).distance_to(hit.position) - 1800.0


# --- The tileset ------------------------------------------------------------------------------------------------------

func _write_tileset() -> void:
	DirAccess.make_dir_recursive_absolute(FOLDER + "/district/states")
	_write("tile.gltf", _gltf([[-20.0, 6.0, 0], [20.0, 4.0, 1]], true))
	_write("district/states/a_collapsed.gltf", _gltf([[-20.0, 2.0, 0]], false))
	var region := func(content: String) -> Dictionary: return {"asset": {"version": "1.1"}, "geometricError": 500, "root": {
		"transform": _place(), "boundingVolume": {"box": [0, 0, 3, 40, 0, 0, 0, 40, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE",
		"content": {"uri": content}}}
	var tileset: Dictionary = region.call("tile.gltf")
	tileset.asset["extras"] = {"digital_twin": {"buildings": ["district/buildings.json"]}}
	_write("tileset.json", tileset)
	_write("district/states/a_collapsed.json", region.call("a_collapsed.gltf"))
	var list := []
	for e in [["a", -20.0, 6.0], ["b", 20.0, 4.0]]:
		var w := _lon(e[1] - 5.0)
		var o := _lon(e[1] + 5.0)
		list.append({"ref": e[0], "district": "test", "box": [deg_to_rad(w), deg_to_rad(LAT - 5 * M), deg_to_rad(o), deg_to_rad(LAT + 5 * M)], "ground": 1800.0,
			"top": 1800.0 + e[2], "outlines": [[[w, LAT - 5 * M], [o, LAT - 5 * M], [o, LAT + 5 * M], [w, LAT + 5 * M]]]})
	list[0]["states"] = {"collapsed": "states/a_collapsed.json"}
	_write("district/buildings.json", {"buildings": list})


## East, north, up at the middle of the tile, as a tile's transform (column-major).
func _place() -> Array:
	var la := deg_to_rad(LAT)
	var lo := deg_to_rad(LON)
	var e := GeoViewCamera.lla_to_ecef(LAT, LON, 1800.0)
	return [-sin(lo), cos(lo), 0, 0, -sin(la) * cos(lo), -sin(la) * sin(lo), cos(la), 0, cos(la) * cos(lo), cos(la) * sin(lo), sin(la), 0, e[0], e[1], e[2], 1]


## A glTF with one mesh of blocks 10 m wide ([east, height, feature]), and a piece on each roof if `pieces`.
func _gltf(blocks: Array, pieces: bool) -> Dictionary:
	var positions := PackedVector3Array()
	var ids := PackedFloat32Array()
	var indices := PackedInt32Array()
	for b in blocks:
		var first := positions.size()
		for i in 8: # y up: x east, z south
			positions.append(Vector3(b[0] + (5.0 if i & 1 else -5.0), b[1] if i & 2 else 0.0, 5.0 if i & 4 else -5.0))
			ids.append(b[2])
		for q in [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]:
			for k in [0, 1, 2, 0, 2, 3]:
				indices.append(first + q[k])
	var places := PackedVector3Array()
	var place_ids := PackedFloat32Array()
	for b in blocks:
		places.append(Vector3(b[0], b[1], 0.0))
		place_ids.append(b[2])
	var data := PackedByteArray()
	var views := []
	var add := func(bytes: PackedByteArray) -> int:
		while data.size() % 8 != 0:
			data.append(0)
		views.append({"buffer": 0, "byteOffset": data.size(), "byteLength": bytes.size()})
		data.append_array(bytes)
		return views.size() - 1
	var accessors := [
		{"bufferView": add.call(positions.to_byte_array()), "componentType": 5126, "count": positions.size(), "type": "VEC3", "min": [-25, 0, -5], "max": [25, 6, 5]},
		{"bufferView": add.call(ids.to_byte_array()), "componentType": 5126, "count": ids.size(), "type": "SCALAR"},
		{"bufferView": add.call(indices.to_byte_array()), "componentType": 5125, "count": indices.size(), "type": "SCALAR"},
		{"bufferView": add.call(places.to_byte_array()), "componentType": 5126, "count": places.size(), "type": "VEC3"},
		{"bufferView": add.call(place_ids.to_byte_array()), "componentType": 5126, "count": place_ids.size(), "type": "SCALAR"}]
	var text := func(values: Array) -> Dictionary:
		var bytes := PackedByteArray()
		var offsets := PackedInt32Array([0])
		for v: String in values:
			bytes.append_array(v.to_utf8_buffer())
			offsets.append(bytes.size())
		return {"values": add.call(bytes), "stringOffsets": add.call(offsets.to_byte_array())}
	var columns := {"ref": text.call(["a", "b"]), "name": text.call(["Casa Ñ", "B"]), "height": {"values": add.call(PackedFloat32Array([6.0, 4.0]).to_byte_array())}}
	var feature := [{"featureCount": 2, "attribute": 0, "propertyTable": 0}]
	var gltf := {"asset": {"version": "2.0"}, "extensionsUsed": ["EXT_mesh_features", "EXT_structural_metadata", "EXT_mesh_gpu_instancing", "EXT_instance_features"],
		"scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
		"meshes": [{"primitives": [{"attributes": {"POSITION": 0, "_FEATURE_ID_0": 1}, "indices": 2, "material": 0, "extensions": {"EXT_mesh_features": {"featureIds": feature}}}]}],
		"materials": [{"extras": {"surface_material": "brick", "facade": [2, 3, 0.25, 0.75, 0.5, 6, 9, 1]}}], "accessors": accessors, "bufferViews": views,
		"extensions": {"EXT_structural_metadata": {"schema": {"id": "s", "classes": {"building": {"properties": {"ref": {"type": "STRING"}, "name": {"type": "STRING"},
			"height": {"type": "SCALAR", "componentType": "FLOAT32"}}}}}, "propertyTables": [{"class": "building", "count": 2, "properties": columns}]}}}
	if pieces:
		gltf.scenes[0].nodes.append(1)
		gltf.nodes.append({"mesh": 1, "extensions": {"EXT_mesh_gpu_instancing": {"attributes": {"TRANSLATION": 3, "_FEATURE_ID_0": 4}}, "EXT_instance_features": {"featureIds": feature}}})
		gltf.meshes.append({"primitives": [{"attributes": {"POSITION": 0}, "indices": 2}]})
	gltf["buffers"] = [{"byteLength": data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(data)}]
	return gltf


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content, "", true, true))
	f.close()


## In the place of BouncedLight, which needs a RenderingDevice.
class LightStandIn extends Node:
	var refreshes := 0

	func refresh() -> void:
		refreshes += 1

	func tile_views() -> Dictionary:
		return {}
