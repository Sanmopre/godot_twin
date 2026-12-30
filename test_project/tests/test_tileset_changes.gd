extends SceneTree
## Headless test of a tileset while the program runs: another address, none, one after another while tiles load, freed
## while tiles load, taken out of the scene and put back; tile_shown and tile_hidden always add up to get_shown_tiles().
## And of its rays: the same hits as going through every triangle, near and after the origin has moved, with the land-cover
## class at the place.
##
##   godot --headless --path test_project --script res://tests/test_tileset_changes.gd

const Writer := preload("tile_writer.gd")
const ACROSS := 6

var _failures: Array[String] = []
var _scene: Node3D
var _georeference: CesiumGeoreference
var _tileset: Cesium3DTileset
var _camera: GeoViewCamera
var _shown := {} # by the signals


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[changes] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	var first := Writer.ground("user://changes_first", ACROSS)
	var second := Writer.ground("user://changes_second", 3, 40.0)
	_scene = Node3D.new()
	root.add_child(_scene)
	_georeference = CesiumGeoreference.new()
	_scene.add_child(_georeference)
	_georeference.set_origin_lla(Writer.LATITUDE, Writer.LONGITUDE, Writer.GROUND)
	_tileset = _new_tileset(first)
	_georeference.add_child(_tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(640, 640)
	_scene.add_child(viewport)
	_camera = GeoViewCamera.new()
	viewport.add_child(_camera)
	_camera.tilesets = [_tileset]
	_camera.set_lla(Writer.LATITUDE, Writer.LONGITUDE, Writer.GROUND + 900.0)
	_camera.set_view(0.0, -90.0)

	_check(not _tileset.is_initial_loading_finished(), "loading is not finished before it began")
	await _tiles(ACROSS * ACROSS)
	_check_signals("first tileset")
	_check(_tileset.is_initial_loading_finished(), "loading is finished")
	_check(absf(_height() - _expected(0.0)) < 0.02, "a ray finds its ground: %.2f" % _height())
	var memory := _tileset.get_memory_stats()
	_check(memory.tiles == ACROSS * ACROSS and memory.gltf_image_bytes > 0 and absi(memory.counted_bytes - memory.gltf_buffer_bytes - memory.gltf_image_bytes) < 1000,
			"a picture that tiles share counts once for the limit of memory: %s" % memory)
	await _test_rays()

	var revision := _tileset.get_tiles_revision()
	_tileset.url = second
	_check(_tileset.get_shown_tiles().is_empty() and _shown.is_empty(), "another address: the old tiles go at once")
	_check(_ray(0, 0).is_empty(), "and no ray hits them")
	_check(_tileset.get_tiles_revision() != revision, "and the revision tells")
	await _tiles(9)
	_check_signals("second tileset")
	_check(absf(_height() - _expected(40.0)) < 0.02, "a ray finds the new ground: %.2f" % _height())

	_tileset.url = ""
	await _frames(20)
	_check(_shown.is_empty() and _tileset.get_shown_tiles().is_empty() and _ray(0, 0).is_empty(), "no address: nothing is shown")
	_tileset.url = second
	await _tiles(9)
	_check(_shown.size() == 9, "the same address again: loaded again")
	_tileset.url = second
	_check(_shown.size() == 9, "the address it has: nothing happens")

	for i in 12: # while its tiles load
		_tileset.url = [first, second, ""][i % 3]
		await _frames(i % 4)
	_tileset.url = first
	await _tiles(ACROSS * ACROSS)
	_check_signals("after 13 changes on the way")
	_check(absf(_height() - _expected(0.0)) < 0.02, "only the last one is shown: %.2f" % _height())

	_georeference.remove_child(_tileset)
	_georeference.set_origin_lla(Writer.LATITUDE, Writer.LONGITUDE, Writer.GROUND + 100.0)
	_georeference.add_child(_tileset)
	await _tiles(ACROSS * ACROSS)
	await _frames(3)
	_check(absf(_height() - _expected(0.0)) < 0.02, "out of the scene and back, the origin has moved meanwhile: %.2f" % _height())

	for i in 8: # freed while its tiles load
		var other := _new_tileset(first if i % 2 == 0 else second)
		_georeference.add_child(other)
		_camera.tilesets.append(other)
		await _frames(i)
		_camera.tilesets.erase(other)
		if i % 3 == 0:
			other.free()
		else:
			other.queue_free()
		await process_frame
	_georeference.set_origin_lla(Writer.LATITUDE + 0.01, Writer.LONGITUDE, Writer.GROUND)
	await _frames(3)
	_check(absf(_height() - _expected(0.0)) < 0.02, "freed ones do no harm: %.2f" % _height())
	_scene.free()
	await _frames(5)
	print("[changes] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _new_tileset(url: String) -> Cesium3DTileset:
	var tileset := Cesium3DTileset.new()
	tileset.url = url
	tileset.build_ray_data = true
	tileset.tile_shown.connect(func(tile: Cesium3DTile) -> void:
		if _shown.has(tile):
			_failures.append("a tile was shown twice")
		_shown[tile] = true)
	tileset.tile_hidden.connect(func(tile: Cesium3DTile) -> void:
		if not _shown.erase(tile):
			_failures.append("a tile was hidden that was not shown"))
	return tileset


# --- Rays -----------------------------------------------------------------------------------

func _test_rays() -> void:
	for offset: float in [0.0, 0.05]: # the origin next to the tiles, and 5.5 km away
		_georeference.set_origin_lla(Writer.LATITUDE + offset, Writer.LONGITUDE, Writer.GROUND)
		await _frames(2)
		var triangles: Array[PackedVector3Array] = []
		for tile: Cesium3DTile in _tileset.get_shown_tiles():
			triangles.append(tile.global_transform * tile.get_ray_faces())
		var random := RandomNumberGenerator.new()
		random.seed = 7
		var wrong := 0
		var hits := 0
		for i in 60:
			var from := _engine(random.randf_range(-400, 400), random.randf_range(-400, 400), random.randf_range(20, 300))
			var to := _engine(random.randf_range(-400, 400), random.randf_range(-400, 400), random.randf_range(-60, 20))
			var hit := _tileset.raycast(from, to)
			var nearest := INF
			for faces in triangles:
				for t in range(0, faces.size(), 3):
					var at: Variant = Geometry3D.segment_intersects_triangle(from, to, faces[t], faces[t + 1], faces[t + 2])
					if at != null:
						nearest = minf(nearest, from.distance_to(at))
			hits += int(not hit.is_empty())
			if hit.is_empty() != is_inf(nearest) or (not hit.is_empty() and absf(from.distance_to(hit.position) - nearest) > 0.02 + 0.02 * offset / 0.05):
				wrong += 1
				print("  ray %d: %s, every triangle: %s" % [i, from.distance_to(hit.position) if not hit.is_empty() else INF, nearest])
		_check(wrong == 0 and hits > 20, "%d of 60 rays hit, all where going through every triangle does, origin %.1f km away" % [hits, offset * 111.0])
	_georeference.set_origin_lla(Writer.LATITUDE, Writer.LONGITUDE, Writer.GROUND)
	await _frames(2)
	var classes := 0
	for i in 40:
		var east := i * 13.7 - 270.0
		var hit := _ray(east, 35.0)
		var share := fposmod(east, Writer.SIDE) / Writer.SIDE
		classes += int(hit.get("landcover_class", -1) == (Writer.SAND if share < 1.0 / 3.0 else Writer.GRASS))
	_check(classes == 40, "%d of 40 rays say the land cover drawn there" % classes)
	var everything := _tileset.get_shown_tiles()
	_check(_tileset.raycast(_engine(0, 0, 100), _engine(0, 0, -100), everything).is_empty(), "excluded tiles are not hit")
	var start := Time.get_ticks_usec()
	for i in 5000:
		_tileset.raycast(_engine(i % 500 - 250, i % 300 - 150, 300), _engine(i % 500 - 250, i % 300 - 150, -100))
	print("[changes]      %.1f us a ray through %d tiles (with the place worked out here)" % [(Time.get_ticks_usec() - start) / 5000.0, everything.size()])


## Engine space at metres east, north and up of the middle of the tileset.
func _engine(east: float, north: float, up: float) -> Vector3:
	var at := CesiumGeoreference.lla_to_ecef(Writer.LATITUDE, Writer.LONGITUDE, Writer.GROUND)
	var lat := deg_to_rad(Writer.LATITUDE)
	var lon := deg_to_rad(Writer.LONGITUDE)
	var d := [-sin(lon) * east - sin(lat) * cos(lon) * north + cos(lat) * cos(lon) * up,
		cos(lon) * east - sin(lat) * sin(lon) * north + cos(lat) * sin(lon) * up, cos(lat) * north + sin(lat) * up]
	return _georeference.get_tx_ecef_to_engine().basis * Vector3(at[0] + d[0] - _georeference.get_ecef_x(),
			at[1] + d[1] - _georeference.get_ecef_y(), at[2] + d[2] - _georeference.get_ecef_z())


func _ray(east: float, north: float) -> Dictionary:
	return _tileset.raycast(_engine(east, north, 200.0), _engine(east, north, -100.0))


## The height of the ground (m above GROUND) 10 m east and 20 m north of the middle.
func _height() -> float:
	var hit := _ray(10.0, 20.0)
	return 200.0 - _engine(10.0, 20.0, 200.0).distance_to(hit.position) if not hit.is_empty() else NAN


func _expected(lift: float) -> float:
	return Writer.height_at(10.0, 20.0) + lift


# --------------------------------------------------------------------------------------------

func _tiles(count: int) -> void:
	var start := Time.get_ticks_msec()
	while (_tileset.get_shown_tiles().size() != count or not _tileset.is_initial_loading_finished()) and Time.get_ticks_msec() - start < 15000:
		await process_frame
	await process_frame


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _check_signals(what: String) -> void:
	var tiles := _tileset.get_shown_tiles()
	_check(tiles.size() == _shown.size() and tiles.all(func(t: Node) -> bool: return _shown.has(t) and t.is_inside_tree()),
			"%s: the signals add up to the %d tiles shown" % [what, tiles.size()])


func _check(ok: bool, what: String) -> void:
	print("[changes] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
