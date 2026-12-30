extends SceneTree
## Test of BouncedLight on a street made of boxes: 8 m wide between walls 16 m high, the sun on one wall.
## - The share of open sky that reaches the paving is what geometry says.
## - The wall in the shade gets light from the sunlit one, in its colour; an open square gets nearly the whole sky.
## - The glow of a lamp does not count as something solid.
## - Materials get the code for it, and their own shader back when it is switched off.
##
## Needs a RenderingDevice (a window or xvfb); headless, only the change of the shader code is tested.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --path test_project --resolution 64x64 --script res://tests/test_bounced_light.gd

const Shaders := preload("res://addons/cesium_godot/atmosphere/bounced_light_shaders.gd")
const WIDTH := 8.0
const HEIGHT := 16.0

var _failures: Array[String] = []
var _data := PackedByteArray()


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_code()
	if RenderingServer.get_rendering_device() != null:
		await _test_street()
	else:
		print("[bounce] no RenderingDevice: only the shader code was tested")
	print("[bounce] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


func _test_code() -> void:
	var plain := Shaders.SurfaceShader.Kind.new(StandardMaterial3D.new())
	var bumped := StandardMaterial3D.new()
	bumped.normal_enabled = true
	_check(Shaders.lines(plain, true).fragment.contains("SPECULAR = max") and not Shaders.lines(plain, false).fragment.contains("SPECULAR = max"),
			"glass reflects more")
	_check(not Shaders.lines(plain, false).fragment.contains("NORMAL_MAP") and Shaders.lines(Shaders.SurfaceShader.Kind.new(bumped), false).fragment.contains("NORMAL_MAP"),
			"the light follows the bumps of a material that has them")
	var light := BouncedLight.new()
	var unlit := StandardMaterial3D.new()
	unlit.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_check(light.material_lines(Shaders.SurfaceShader.Kind.new(unlit), "") == null, "unshaded is left alone")
	light.free()


func _test_street() -> void:
	var scene := Node3D.new()
	root.add_child(scene)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_COLOR
	world.environment.background_color = Color(0.4, 0.5, 0.7)
	world.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	world.environment.ambient_light_energy = 0.0
	scene.add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45, 90, 0) # from +X: lights the wall at -X
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 400.0
	scene.add_child(sun)
	_box(scene, Vector3(600, 2, 600), Vector3(0, -1, 0), Color(0.3, 0.3, 0.3))
	var red := _box(scene, Vector3(20, HEIGHT, 160), Vector3(-WIDTH / 2 - 10, HEIGHT / 2, 0), Color(0.8, 0.1, 0.1))
	_box(scene, Vector3(20, HEIGHT, 160), Vector3(WIDTH / 2 + 10, HEIGHT / 2, 0), Color(0.6, 0.6, 0.6))
	# The glow of a street lamp writes its depth: it must not hide the street from the captures
	var glow := MeshInstance3D.new()
	glow.mesh = QuadMesh.new()
	glow.material_override = ShaderMaterial.new()
	glow.material_override.shader = preload("res://addons/cesium_godot/atmosphere/night_light_sprite.gdshader")
	glow.custom_aabb = AABB(Vector3.ONE * -50.0, Vector3.ONE * 100.0)
	glow.position = Vector3(0, HEIGHT - 1.0, 10)
	scene.add_child(glow)
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(0, 2, 0)
	var light := BouncedLight.new()
	light.camera = camera
	light.blend_seconds = 0.0
	scene.add_child(light)
	var start := Time.get_ticks_msec()
	while light.updates < 1 and Time.get_ticks_msec() - start < 120000:
		await process_frame
	for i in 3:
		await process_frame
	_check(light.updates >= 1, "worked out in time")
	_read_probes(light)
	var y := 1.5
	var expected := (WIDTH / 2) / Vector2(WIDTH / 2, HEIGHT - y).length()
	var paving := _light_at(light, Vector3(0, y, 0), Vector3.UP)
	_check(absf(paving.a - expected) < 0.08, "sky over the street %.2f, by geometry %.2f" % [paving.a, expected])
	var square := _light_at(light, Vector3(0, y, 88), Vector3.UP)
	_check(square.a > 0.65, "sky over the open ground %.2f" % square.a)
	var shade := _light_at(light, Vector3(WIDTH / 2 - 1.0, HEIGHT - 4.0, 0), Vector3.LEFT)
	_check(shade.r > 0.03 and shade.r > shade.b * 2.0, "wall in the shade lit by the red one: %s" % shade)
	# Without the picture at the camera, which sees all of this street, the captures have to do it alone
	light.reflections = false
	light._mirrors.clear()
	var want := light.updates + 2
	light.refresh()
	start = Time.get_ticks_msec()
	while light.updates < want and Time.get_ticks_msec() - start < 120000:
		await process_frame
	for i in 3:
		await process_frame
	_read_probes(light)
	paving = _light_at(light, Vector3(0, y, 0), Vector3.UP)
	_check(absf(paving.a - expected) < 0.08, "the same under the glow of a lamp, from the captures alone %.2f" % paving.a)
	var material: StandardMaterial3D = red.mesh.surface_get_material(0)
	var materials := light._tile_materials
	_check(materials.is_patched(material), "materials are changed")
	light.enabled = false
	_check(not materials.is_patched(material), "materials are given back")
	scene.queue_free()
	await process_frame


func _read_probes(light: BouncedLight) -> void:
	RenderingServer.call_on_render_thread(func() -> void:
		_data = RenderingServer.get_rendering_device().texture_get_data(light._textures[&"probes"], 0))
	RenderingServer.force_sync()


## The light on a surface facing `normal`, as the materials read it (nearest probe). rgb: bounced, a: share of the sky.
func _light_at(light: BouncedLight, at: Vector3, normal: Vector3) -> Color:
	var corner: Vector3 = light._shown_corners[0]
	var probe := Vector3i(((at - corner) / (BouncedLight.VOXEL[0] * Shaders.PROBE_STEP)).floor())
	var mean := Vector4.ZERO
	for i in 4:
		var index := ((probe.z + i * Shaders.PROBES.z) * Shaders.PROBES.y + probe.y) * Shaders.PROBES.x + probe.x
		var c := Vector4(_data.decode_half(index * 8), _data.decode_half(index * 8 + 2), _data.decode_half(index * 8 + 4), _data.decode_half(index * 8 + 6))
		mean += c * (1.0 if i == 0 else 2.0 * normal[i - 1])
	return Color(mean.x, mean.y, mean.z, mean.w)


func _box(parent: Node3D, size: Vector3, at: Vector3, color: Color) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	mesh.material = material
	node.mesh = mesh
	node.position = at
	parent.add_child(node)
	return node


func _check(ok: bool, what: String) -> void:
	print("[bounce] %s: %s" % ["ok" if ok else "FAILED", what])
	if not ok:
		_failures.append(what)
