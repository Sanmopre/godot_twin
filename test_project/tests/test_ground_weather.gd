extends SceneTree
## Test of GroundWeather: the course of wet, puddles and snow, the code for the materials, and what a street of boxes looks
## like in rain and snow: white and dark in the open, unchanged under an awning; the kerb's gutter is a hollow.
##
## Needs a RenderingDevice (a window or xvfb) for the pictures; headless, only the first two parts are tested.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --path test_project --resolution 320x320 --script res://tests/test_ground_weather.gd

const Shaders := preload("res://addons/cesium_godot/atmosphere/ground_weather_shaders.gd")

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_course()
	_test_code()
	_test_areas()
	if RenderingServer.get_rendering_device() != null:
		await _test_street()
	else:
		print("[weather] no RenderingDevice: no pictures")
	print("[weather] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _test_course() -> void:
	var g := GroundWeather.new()
	g.advance(120.0, 8.0, 0.0)
	_check(g.wetness > 0.95 and g.puddles < 0.15, "two minutes of heavy rain wet a street, the puddles take longer")
	g.advance(1800.0, 8.0, 0.0)
	_check(g.puddles == 1.0 and g.snow_depth == 0.0, "after half an hour they are full")
	g.advance(1800.0, 0.0, 0.0)
	_check(g.wetness < 0.01 and g.puddles > 0.3, "half an hour later it is dry between the puddles (%.2f, %.2f)" % [g.wetness, g.puddles])
	g.advance(4 * 3600.0, 0.0, 0.0)
	_check(g.is_dry(), "and then everywhere")
	g.advance(3600.0, 0.0, 8.0)
	_check(is_equal_approx(g.snow_depth, 0.08) and g.wetness == 0.0, "an hour of heavy snow: 8 cm")
	g.thaw = 0.0
	g.advance(3600.0, 0.0, 0.0)
	_check(is_equal_approx(g.snow_depth, 0.08), "in the frost it stays")
	g.thaw = 1.0
	g.advance(3600.0, 0.0, 0.0)
	_check(g.snow_depth < 0.08 and g.wetness > 0.9, "the thaw makes the ground wet")
	# The same in one step or in many
	var a := GroundWeather.new()
	var b := GroundWeather.new()
	a.advance(60.0, 4.0, 0.0)
	for i in 600:
		b.advance(0.1, 4.0, 0.0)
	_check(absf(a.wetness - b.wetness) < 1e-3 and absf(a.puddles - b.puddles) < 1e-3, "at any frame rate")
	a.shared_time = 1234.5
	b.shared_time = 1234.5
	a._process(0.1)
	b._process(0.7)
	_check(is_equal_approx(a._time, 34.5) and a._time == b._time, "computers with one clock draw the same rings")
	for node in [g, a, b]:
		node.free()


## A place with a weather of its own (WeatherArea).
func _test_areas() -> void:
	var storm := WeatherArea.new()
	storm.latitude = 40.0
	storm.longitude = 20.0
	storm.edge = 2000.0
	_check(storm.share_at(40.0, 20.0) == 1.0 and storm.share_at(40.2, 20.0) == 0.0, "an area ends at its border")
	_check(absf(storm.share_at(40.0 + 9000.0 / WeatherArea.METRES_PER_DEGREE, 20.0) - 0.5) < 0.05, "softly")
	storm.half_size = Vector2(20000.0, 5000.0)
	_check(storm.share_at(40.0, 20.1) > 0.9 and storm.share_at(40.09, 20.0) == 0.0, "it can be longer than it is wide")
	storm.precipitation = Precipitation.Type.SNOW
	storm.precipitation_intensity = 1.0
	storm.own_clouds = true
	storm.clouds = [CloudLayer.make(CloudLayer.Type.CUMULUS, CloudLayer.Amount.OVERCAST, 1000.0, 9000.0)]
	var same := WeatherArea.unpack(storm.pack())
	_check(same.pack() == storm.pack() and same.clouds.size() == 1 and same.clouds[0].top == 9000.0, "it goes to other computers and back")

	var air := Atmosphere.new()
	air.areas = [storm]
	_check(air.precipitation_at(40.0, 20.0, 500.0).type == Precipitation.Type.SNOW, "it snows there")
	_check(air.precipitation_at(41.0, 20.0, 500.0).type == Precipitation.Type.NONE, "and not beside it")
	var g := GroundWeather.new()
	g.atmosphere = air
	_check(g.is_dry() and g.ground_at(40.0, 20.0) == Vector3.ZERO, "dry to begin with")
	storm.fixed_snow_depth = 0.2
	storm.fixed_wetness = 0.0
	g._process(0.1)
	_check(is_equal_approx(g.ground_at(40.0, 20.0).z, 0.2) and g.ground_at(41.0, 20.0).z == 0.0 and not g.is_dry(), "snow on the ground of the place only")
	g.free()
	air.free()


func _test_code() -> void:
	var code := "shader_type spatial;\nvoid fragment() {\n\tif (true) { ALBEDO = vec3(1.0); }\n}\nvoid light() {\n}\n"
	var out := Shaders.with_weather(code, false)
	_check(out.contains("gw_white") and out.rfind("gw_white") < out.find("void light()"), "code goes into fragment()")
	_check(not out.contains("ALPHA") and not out.contains("NORMAL_MAP_DEPTH") and not out.contains("BACKLIGHT"),
			"nothing is written that the material did not write (it would change how it is drawn)")
	_check(Shaders.with_weather(code, true).contains("ALPHA *="), "snow hides a blended picture")
	_check(Shaders.with_weather(out, false) == "", "code is added once")
	_check(Shaders.with_weather("shader_type spatial;\nrender_mode unshaded;\nvoid fragment() {\n}\n", false) == "", "unshaded is left alone")
	for word in ["SIEVE", "FILM_ALPHA", "FLATTEN_", "_SNOW"]:
		_check(not out.contains(word), "no %s left in it" % word)


func _test_street() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_COLOR
	world.environment.background_color = Color(0.5, 0.5, 0.5)
	world.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	world.environment.ambient_light_color = Color.WHITE
	scene.add_child(world)
	# A road along z, a pavement 12 cm higher from x = 4 on, an awning over it, a car-sized box that drives there (no tile)
	var tiles := Node3D.new()
	scene.add_child(tiles)
	_box(tiles, Vector3(100, 1, 100), Vector3(-46, -0.5, 0), "asphalt")
	_box(tiles, Vector3(10, 1.12, 100), Vector3(9, -0.5, 0), "stone_paving")
	_box(tiles, Vector3(4, 0.1, 6), Vector3(9, 3, 0), "plastic")
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 16.0
	camera.rotation_degrees = Vector3(-90, 0, 0)
	camera.position = Vector3(6, 2, 0) # under the awning's height: the ground below it is seen
	scene.add_child(camera)
	var weather := GroundWeather.new()
	weather.camera = camera
	weather.tileset = tiles
	weather.automatic = false
	scene.add_child(weather)
	var car := _box(scene, Vector3(2, 1.5, 4), Vector3(0, 0.75, 5), "")
	for i in 5:
		await process_frame
	car.hide() # it is gone in the picture, and must not have left a dry place
	var dry := await _picture()
	weather.snow_depth = 0.1
	var snow := await _picture()
	weather.snow_depth = 0.0
	weather.wetness = 1.0
	var wet := await _picture()
	_check(weather.map_updates > 0, "the map from above was taken")
	var road := Vector2(0, -5)
	var sheltered := Vector2(9, 0)
	_check(_at(dry, road) < 0.6 and _at(snow, road) > _at(dry, road) + 0.2, "the road gets white (%.2f, before %.2f)" % [_at(snow, road), _at(dry, road)])
	_check(absf(_at(snow, sheltered) - _at(dry, sheltered)) < 0.02, "but not the pavement under the awning")
	_check(_at(snow, Vector2(0, 5)) > _at(dry, Vector2(0, 5)) + 0.2, "a vehicle does not shelter the ground")
	_check(_at(wet, road) < _at(dry, road) - 0.05, "rain makes it dark (%.2f)" % _at(wet, road))
	_check(absf(_at(wet, sheltered) - _at(dry, sheltered)) < 0.02, "but not under the awning")
	var data := RenderingServer.get_rendering_device().texture_get_data(weather._textures[weather._shown], 0)
	_check(absf(_map(data, camera, Vector3(0, 0, -5), 0) - (0.0 - camera.position.y)) < 0.01, "heights of the map")
	_check(_map(data, camera, Vector3(3.6, 0, -8), 4) > 0.01, "the gutter at the kerb is a hollow (%.3f m)" % _map(data, camera, Vector3(3.6, 0, -8), 4))
	_check(absf(_map(data, camera, Vector3(-3, 0, -8), 4)) < 0.001, "the middle of the road is not")
	_check(_map(data, camera, Vector3(4.4, 0, -8), 4) < 0.0, "nor the edge of the pavement")
	weather.enabled = false
	var off := await _picture()
	_check(absf(_at(off, road) - _at(dry, road)) < 0.01, "switched off: as in dry weather")
	scene.queue_free()
	await process_frame


func _picture() -> Image:
	for i in 5:
		await process_frame
	return root.get_texture().get_image()


## Brightness of the picture around a place (x, z), 40 cm wide: a mean over the noise.
func _at(picture: Image, place: Vector2) -> float:
	var scale := picture.get_height() / 16.0
	var middle := Vector2(picture.get_size()) * 0.5 + (place - Vector2(6, 0)) * scale
	var sum := 0.0
	for y in range(-4, 5):
		for x in range(-4, 5):
			sum += picture.get_pixelv(Vector2i(middle) + Vector2i(x, y)).get_luminance()
	return sum / 81.0


func _map(data: PackedByteArray, camera: Camera3D, at: Vector3, byte: int) -> float:
	var x := int(((at.x - camera.position.x) / Shaders.MAP_METRES + 0.5) * Shaders.MAP_SIZE)
	var z := int(((at.z - camera.position.z) / Shaders.MAP_METRES + 0.5) * Shaders.MAP_SIZE)
	return data.decode_float((z * Shaders.MAP_SIZE + x) * 8 + byte)


func _box(parent: Node3D, size: Vector3, at: Vector3, surface: String) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.5, 0.5, 0.5)
	material.roughness = 0.9
	if surface != "":
		material.set_meta(&"surface_material", surface)
	mesh.material = material
	node.mesh = mesh
	node.position = at
	parent.add_child(node)
	return node


func _check(ok: bool, what: String) -> void:
	print("[weather] %s: %s" % ["ok" if ok else "FAILED", what])
	if not ok:
		_failures.append(what)
