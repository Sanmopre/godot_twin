extends SceneTree
## Headless test of the GeoCamera mouse-wheel zoom:
##   * the wheel narrows / widens the field of view (zoom = tan(base/2) / tan(fov/2)), within
##     1 .. max_zoom, smoothly; Ctrl + wheel changes the speed and leaves the zoom alone;
##   * middle click resets the zoom; mouse look turns slower when zoomed in;
##   * the sun's shadow range follows the zoom, takes a value set by someone else as its new
##     base, and is restored when the camera stops being current;
##   * the time keys turn the clock of the scene;
##   * with the GDExtension loaded, the camera still drives a georeference and tileset while zoomed.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_geo_camera_zoom.gd

const TILESET := "res://tilesets/sample_city/tileset.json"
const LAT := 39.7392
const LON := -104.9903

var _failures: Array[String] = []


## The clock of a scene, as the time keys know it.
class Clock extends Node:
	var hours := 0.0
	var time_scale := 1.0

	func add_hours(h: float) -> void:
		hours += h


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, what: String) -> void:
	print("  ", "ok  " if ok else "FAIL", " ", what)
	if not ok:
		_failures.append(what)


func _wheel(up: bool, ctrl := false) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_WHEEL_UP if up else MOUSE_BUTTON_WHEEL_DOWN
	event.pressed = true
	event.factor = 1.0
	event.ctrl_pressed = ctrl
	root.push_input(event)


func _click(button: MouseButton) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = true
	root.push_input(event)
	var release := event.duplicate() as InputEventMouseButton
	release.pressed = false
	root.push_input(release)


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _zoom_of(cam: GeoCamera) -> float:
	return tan(deg_to_rad(cam.base_fov) * 0.5) / tan(deg_to_rad(cam.fov) * 0.5)


func run() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var sun := DirectionalLight3D.new()
	sun.directional_shadow_max_distance = 1000.0
	scene.add_child(sun)
	var georeference := CesiumGeoreference.new()
	scene.add_child(georeference)
	var tileset := Cesium3DTileset.new()
	tileset.url = TILESET
	georeference.add_child(tileset)
	var cam := GeoCamera.new()
	cam.fov = 60.0
	cam.georeference = georeference
	cam.fallback_sun_light = sun
	cam.latitude = LAT
	cam.longitude = LON
	cam.height = 1900.0
	cam.pitch = -30.0
	scene.add_child(cam)
	cam.current = true
	await _frames(2)

	print("[zoom] wheel")
	check(is_equal_approx(cam.base_fov, 60.0), "base_fov taken from the camera's fov")
	check(is_equal_approx(cam.zoom, 1.0) and is_equal_approx(cam.fov, 60.0), "starts at zoom 1")
	_wheel(true)
	_wheel(true)
	await _frames(1)
	check(cam.zoom > 1.0 and cam.zoom < 1.44, "zoom moves toward the target smoothly (%.3f)" % cam.zoom)
	await _frames(90)
	check(absf(cam.zoom - 1.44) < 0.01, "two notches = 1.2^2 (%.3f)" % cam.zoom)
	check(absf(_zoom_of(cam) - cam.zoom) < 0.01, "fov matches the zoom (%.2f deg)" % cam.fov)
	var speed := cam.speed_factor
	_wheel(true, true)
	await _frames(30)
	check(cam.speed_factor > speed and absf(cam.zoom - 1.44) < 0.01, "Ctrl + wheel = speed, zoom unchanged")
	for i in 60:
		_wheel(true)
	cam.set_zoom(cam._zoom_target, true)
	check(is_equal_approx(cam.zoom, cam.max_zoom), "capped at max_zoom (%.1f)" % cam.zoom)
	for i in 200:
		_wheel(false)
	cam.set_zoom(cam._zoom_target, true)
	check(is_equal_approx(cam.zoom, 1.0) and is_equal_approx(cam.fov, 60.0), "never wider than base_fov")

	print("[zoom] mouse look and reset")
	cam.set_zoom(10.0, true)
	Input.parse_input_event(_button_down(MOUSE_BUTTON_RIGHT))
	await _frames(1)
	check(Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT), "right button held")
	var heading := cam.heading
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(100.0, 0.0)
	root.push_input(motion)
	check(absf(cam.heading - heading - 100.0 * cam.mouse_sensitivity / 10.0) < 0.01, "look turns 10x slower at zoom 10")
	Input.parse_input_event(_button_up(MOUSE_BUTTON_RIGHT))
	_click(MOUSE_BUTTON_MIDDLE)
	await _frames(90)
	check(absf(cam.zoom - 1.0) < 0.01, "middle click resets the zoom")

	print("[zoom] shadow range")
	cam.set_zoom(4.0, true)
	await _frames(2)
	check(is_equal_approx(sun.directional_shadow_max_distance, minf(4000.0, cam.far)), "shadow range x4 (%.0f)" % sun.directional_shadow_max_distance)
	sun.directional_shadow_max_distance = 500.0 # e.g. a settings panel
	await _frames(2)
	check(is_equal_approx(sun.directional_shadow_max_distance, 2000.0), "an outside change becomes the base (%.0f)" % sun.directional_shadow_max_distance)
	cam.current = false
	await _frames(2)
	check(is_equal_approx(sun.directional_shadow_max_distance, 500.0), "base restored when not current")
	cam.current = true
	cam.set_zoom(1.0, true)
	await _frames(2)
	check(is_equal_approx(sun.directional_shadow_max_distance, 500.0), "base at zoom 1")

	print("[zoom] tileset while zoomed")
	cam.set_zoom(8.0, true)
	await _frames(60)
	check(tileset.get_frame_stats().get("tiles_rendered", 0) > 0, "tiles render at zoom 8")

	print("[zoom] time keys")
	_key(KEY_PAGEUP) # no clock: nothing happens
	var clock := Clock.new()
	clock.add_to_group(&"celestial_clock")
	scene.add_child(clock)
	for key: Key in [KEY_PAGEUP, KEY_PAGEUP, KEY_PAGEDOWN]:
		_key(key)
	check(clock.hours == 1.0, "PgUp and PgDn turn the clock by an hour (%+.0f)" % clock.hours)
	_key(KEY_HOME)
	check(clock.time_scale == 1800.0, "Home starts the time-lapse")
	_key(KEY_HOME)
	check(clock.time_scale == 1.0, "Home again ends it")

	cam.queue_free()
	await _frames(2)
	if _failures.is_empty():
		print("[zoom] PASS")
		quit(0)
	else:
		print("[zoom] FAIL: ", _failures)
		quit(1)


func _key(key: Key) -> void:
	var e := InputEventKey.new()
	e.keycode = key
	e.pressed = true
	root.push_input(e)


func _button_down(button: MouseButton) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = true
	return e


func _button_up(button: MouseButton) -> InputEventMouseButton:
	var e := _button_down(button)
	e.pressed = false
	return e
