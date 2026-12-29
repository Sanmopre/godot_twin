extends SceneTree
## Headless test of Cesium3DTileset.lod_fade_seconds, on a tileset with two levels of detail:
##   * while the level changes, both tiles are in the tree: the new one drawn with fading materials, the old one whole,
##     then the other way round;
##   * afterwards only the new one is left, with its own materials;
##   * a change that is taken back half way ends with the first tile, whole;
##   * with 0 seconds the tiles switch at once.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_lod_fade.gd

const TILESET := "res://tilesets/sample_city/two_levels.json"
const FAR := 9000.0 # height of the camera where the parent is enough
const NEAR := 2800.0 # and where its child is shown
const ERROR := 4.0

var _tileset: Cesium3DTileset
var _camera: GeoViewCamera
var _failures: Array[String] = []


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[fade] FAIL: GDExtension not loaded")
		quit(1)
		return
	_run.call_deferred()


func _run() -> void:
	Engine.max_fps = 60
	var scene := Node3D.new()
	root.add_child(scene)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	georeference.set_origin_lla(39.7392, -104.9903, 1800.0)
	_tileset = Cesium3DTileset.new()
	_tileset.url = TILESET
	_tileset.maximum_screen_space_error = ERROR
	_tileset.lod_fade_seconds = 0.5
	georeference.add_child(_tileset)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(320, 180)
	scene.add_child(viewport)
	_camera = GeoViewCamera.new()
	viewport.add_child(_camera)
	_camera.drive_origin = true
	_height(FAR)
	_camera.set_view(0.0, -89.0)

	await _until(func() -> bool: return _tiles().size() == 1 and _fading() == 0)
	_check(_tiles().size() == 1, "the first tile is shown")
	var parent: Node = _tiles()[0]
	_check(_overrides(parent) == 0, "the first tile appears at once, whole")

	# to the finer level
	_height(NEAR)
	await _until(func() -> bool: return _tiles().size() == 2)
	_check(_tiles().size() == 2, "both tiles are drawn during the change")
	if _tiles().size() != 2:
		quit(1)
		return
	var child: Node = _tiles().filter(func(t: Node) -> bool: return t != parent)[0]
	_check(_overrides(child) > 0 and _overrides(parent) == 0, "the new tile fades in over the whole old one")
	await _until(func() -> bool: return _overrides(parent) > 0)
	_check(_overrides(parent) > 0 and _overrides(child) == 0, "then the old one fades out under the whole new one")
	await _until(func() -> bool: return _tiles().size() == 1)
	_check(_tiles() == [child] and _overrides(child) == 0 and _overrides(parent) == 0 and _fading() == 0, "only the new tile is left, whole")

	# back, and changed again before the end
	_height(FAR)
	await _until(func() -> bool: return _tiles().size() == 2)
	_height(NEAR)
	for i in 3:
		await process_frame
	await _until(func() -> bool: return _fading() == 0)
	_check(_tiles() == [child] and _overrides(child) == 0, "a change that is taken back ends with the first tile")

	_tileset.lod_fade_seconds = 0.0
	_height(FAR)
	await _until(func() -> bool: return _tiles() != [child])
	_check(_tiles() == [parent] and _overrides(parent) == 0, "without fading the tiles switch at once")

	print("[fade] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _height(metres: float) -> void:
	_camera.set_lla(39.7392, -104.9903, metres)


func _until(done: Callable) -> void:
	var start := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - start < 20000:
		await process_frame


func _tiles() -> Array:
	return _tileset.get_children().filter(func(c: Node) -> bool: return c is Cesium3DTile and c.visible)


func _fading() -> int:
	return int(_tileset.get_frame_stats().get("tiles_fading", 0))


## Surfaces of the tile drawn with a fading material.
func _overrides(tile: Node) -> int:
	var n := 0
	for i in (tile as MeshInstance3D).get_surface_override_material_count():
		var m := (tile as MeshInstance3D).get_surface_override_material(i) as StandardMaterial3D
		if m != null and m.distance_fade_mode == BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER:
			n += 1
	return n


func _check(ok: bool, what: String) -> void:
	print("[fade] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
