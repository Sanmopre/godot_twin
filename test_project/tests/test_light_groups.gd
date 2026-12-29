extends SceneTree
## Test of the tileset's lights (glTF extras light_*), on a tile written by the test: a PAPI unit set to 3 degrees that shines
## to the south, a flashing lamp and a lamp for the day. Looks at them from the south, below and above the 3 degrees, and
## switches their groups.
##
## Usage (exit code 0 = pass, 1 = fail; the colours need a renderer, so not --headless):
##   xvfb-run -a godot --path test_project --script res://tests/test_light_groups.gd

const FOLDER := "user://light_groups"
const LATITUDE := 39.7392
const LONGITUDE := -104.9903
const GROUND := 1800.0
const DISTANCE := 400.0

var _failures: Array[String] = []
var _tileset: Cesium3DTileset
var _camera: GeoViewCamera
var _viewport: SubViewport


func _initialize() -> void:
	if not ClassDB.class_exists("Cesium3DTileset"):
		print("[light groups] FAIL: GDExtension not loaded")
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
	georeference.set_origin_lla(LATITUDE, LONGITUDE, GROUND)
	_tileset = Cesium3DTileset.new()
	_tileset.url = ProjectSettings.globalize_path(FOLDER + "/tileset.json")
	_tileset.light_emission_scale = 0.2 # below white, so that the colours show
	georeference.add_child(_tileset)
	var environment := WorldEnvironment.new()
	environment.environment = Environment.new()
	environment.environment.background_mode = Environment.BG_COLOR
	environment.environment.background_color = Color.BLACK
	scene.add_child(environment)
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(320, 180)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	scene.add_child(_viewport)
	_camera = GeoViewCamera.new()
	_viewport.add_child(_camera)
	_camera.drive_origin = true
	_look(3.0)
	var start := Time.get_ticks_msec()
	while _tileset.get_light_groups().size() < 3 and Time.get_ticks_msec() - start < 20000:
		await process_frame
	_check(_tileset.get_light_groups() == PackedStringArray(["airport/TST/09-27/papi", "obstruction/mast", "obstruction/turbine"]),
			"groups %s" % _tileset.get_light_groups())

	_tileset.update_lights(1.0, 1.0, 0.0) # night, the flashing lamp in its dark part
	var below := await _colour(2.5)
	_check(below.r > 0.2 and below.g < below.r * 0.4, "red below the unit's angle: %s" % below)
	var above := await _colour(3.5)
	_check(above.r > 0.2 and above.g > above.r * 0.7, "white above it: %s" % above)
	var behind := await _colour(3.5, 0.0)
	_check(behind.get_luminance() < 0.02, "dark from behind: %s" % behind)

	_tileset.set_light_group_level("airport/TST", 0.0)
	_check(_tileset.get_light_group_level("airport/TST/09-27/papi") == 0.0, "a group switches what lies under it")
	_check(_tileset.get_light_group_level("airport/TSTX") == 1.0, "and nothing with a similar name")
	_check((await _colour(3.5)).get_luminance() < 0.02, "dark when its group is off")
	_tileset.set_light_group_level("airport/TST/09-27/papi", 1.0)
	_check((await _colour(3.5)).r > 0.2, "the longer path wins")
	_tileset.set_light_group_level("airport", 0.0)
	_tileset.clear_light_group_levels()
	_check(_tileset.get_light_group_levels().is_empty() and (await _colour(3.5)).r > 0.2, "all on again")

	_tileset.set_light_group_level("airport", 0.0)
	_tileset.update_lights(1.0, 0.3, 0.0)
	_check((await _colour(3.5)).r > 0.2, "the flashing lamp is lit in its time")
	_tileset.update_lights(1.0, 1.0, 0.0)
	_check((await _colour(3.5)).get_luminance() < 0.02, "and dark between")
	_tileset.set_light_group_level("obstruction/mast", 0.0)
	_tileset.update_lights(0.0, 1.0, 0.0)
	var day := await _colour(3.5)
	_check(day.b > 0.2, "the lamp for the day is lit by day: %s" % day)
	print("[light groups] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


## The camera `DISTANCE` m from the lamps, `angle` degrees above them, south of them (heading 0) or north (180).
func _look(angle: float, heading := 0.0) -> void:
	var side := -1.0 if heading == 0.0 else 1.0
	_camera.set_lla(LATITUDE + side * DISTANCE / 111000.0, LONGITUDE, GROUND + 2.0 + DISTANCE * tan(deg_to_rad(angle)))
	_camera.set_view(heading, -angle)


## The brightest pixel seen from there. `side`: 0 looks from the north, at the back of the PAPI unit.
func _colour(angle: float, side := 1.0) -> Color:
	_look(angle, 0.0 if side > 0.0 else 180.0)
	for i in 8:
		await process_frame
	await RenderingServer.frame_post_draw
	var image := _viewport.get_texture().get_image()
	var best := Color.BLACK
	for y in image.get_height():
		for x in image.get_width():
			var c := image.get_pixel(x, y)
			if c.r + c.g + c.b > best.r + best.g + best.b:
				best = c
	return best


## One tile: three square lenses that face south, 2 m above the ground (glTF: Y up, -Z north).
func _write_tileset() -> void:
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
	var axis := Vector3(0.0, sin(deg_to_rad(3.0)), cos(deg_to_rad(3.0)))
	var up := Vector3.UP.slide(axis).normalized()
	var lamps := [[0.0, {"light_group": "airport/TST/09-27/papi", "light_beam": [10, 8], "light_below": [1, 0.05, 0.02]}, [1, 1, 0.95]],
		[1.0, {"light_group": "obstruction/mast", "light_flash": [1.5, 0.6, 0], "light_hours": "night"}, [1, 0.05, 0.02]],
		[2.0, {"light_group": "obstruction/turbine", "light_hours": "day"}, [0.2, 0.3, 1]]]
	var primitives := []
	var materials := []
	for lamp in lamps:
		var middle := Vector3(lamp[0], 2.0, 0.0)
		var points := PackedVector3Array()
		for corner in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
			points.append(middle + (Vector3.RIGHT * corner.x + up * corner.y) * 0.15)
		var box := AABB(points[0], Vector3.ZERO)
		for p in points:
			box = box.expand(p)
		var normals := PackedVector3Array([axis, axis, axis, axis])
		var triangles := PackedInt32Array([0, 1, 2, 0, 2, 3])
		primitives.append({"material": materials.size(), "attributes": {
			"POSITION": add.call(points.to_byte_array(), {"componentType": 5126, "count": 4, "type": "VEC3",
				"min": [box.position.x, box.position.y, box.position.z], "max": [box.end.x, box.end.y, box.end.z]}),
			"NORMAL": add.call(normals.to_byte_array(), {"componentType": 5126, "count": 4, "type": "VEC3"})},
			"indices": add.call(triangles.to_byte_array(), {"componentType": 5125, "count": 6, "type": "SCALAR"})})
		var extras: Dictionary = lamp[1]
		extras["light"] = true
		materials.append({"pbrMetallicRoughness": {"baseColorFactor": [0, 0, 0, 1]}, "emissiveFactor": lamp[2],
			"extensions": {"KHR_materials_emissive_strength": {"emissiveStrength": 4.0}}, "extras": extras})
	_write("lights.gltf", {"asset": {"version": "2.0"}, "extensionsUsed": ["KHR_materials_emissive_strength"], "scene": 0, "scenes": [{"nodes": [0]}],
		"nodes": [{"mesh": 0}], "meshes": [{"primitives": primitives}], "materials": materials, "accessors": accessors, "bufferViews": views,
		"buffers": [{"byteLength": data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(data)}]})
	# East, north and up at the place, and where it is (ECEF), for a tile with Z up
	var lat := deg_to_rad(LATITUDE)
	var lon := deg_to_rad(LONGITUDE)
	var at := GeoViewCamera.lla_to_ecef(LATITUDE, LONGITUDE, GROUND)
	_write("tileset.json", {"asset": {"version": "1.1"}, "geometricError": 500, "root": {"transform": [
		-sin(lon), cos(lon), 0, 0, -sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat), 0,
		cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat), 0, at[0], at[1], at[2], 1],
		"boundingVolume": {"box": [0, 0, 3, 30, 0, 0, 0, 30, 0, 0, 0, 6]}, "geometricError": 0, "refine": "REPLACE", "content": {"uri": "lights.gltf"}}})


func _write(file: String, content: Dictionary) -> void:
	var f := FileAccess.open(FOLDER + "/" + file, FileAccess.WRITE)
	f.store_string(JSON.stringify(content))
	f.close()


func _check(ok: bool, what: String) -> void:
	print("[light groups] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
