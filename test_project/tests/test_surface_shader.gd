extends SceneTree
## surface_shader.gd draws like Godot's own shader of a StandardMaterial3D: one picture of many materials with Godot's, one
## with ours, compared pixel by pixel; and TileMaterials gives a material lines, takes them back and follows its changes.
##
##   xvfb-run -a godot --path test_project --resolution 480x480 --script res://tests/test_surface_shader.gd
##
## With "msaa" after that, or alone after "0/1", with four samples per pixel: only then holes have soft edges.
## Without a graphics card every material takes seconds to compile: "-- 0/4" to "-- 3/4" do a quarter each, side by side.

const SurfaceShader := preload("res://addons/cesium_godot/atmosphere/surface_shader.gd")
const COLUMNS := 4
const CELL := 2.4

var _failures: Array[String] = []


## Adds one line to the materials of its tileset.
class Painter:
	extends Node
	var on := true

	func patches_materials() -> bool:
		return on

	func material_key(m: BaseMaterial3D) -> String:
		return str(m.get_meta(&"paint", ""))

	func material_lines(_kind: SurfaceShader.Kind, key: String) -> SurfaceShader.Lines:
		return SurfaceShader.Lines.new("", "", "	ALBEDO = vec3(0.0);\n	EMISSION = vec3(0.0, 1.0, 0.0);\n") if key != "" else null

	func material_patched(_m: BaseMaterial3D) -> void:
		pass


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if RenderingServer.get_rendering_device() == null:
		print("[surface] no RenderingDevice: nothing tested")
		quit(1)
		return
	root.size = Vector2i(480, 480)
	root.msaa_3d = Viewport.MSAA_4X if OS.get_cmdline_user_args().has("msaa") else Viewport.MSAA_DISABLED # (soft edges of holes)
	var part := OS.get_cmdline_user_args()[0].split("/") if not OS.get_cmdline_user_args().is_empty() else PackedStringArray(["0", "1"])
	await _test_same(int(part[0]), int(part[1]))
	if int(part[0]) == 0:
		await _test_lines()
	print("[surface] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


## name -> what to set on a material that has a picture, roughness and metal of its own.
func _variants() -> Dictionary:
	var S := BaseMaterial3D
	return {
		"plain": {}, "nearest": {"texture_filter": S.TEXTURE_FILTER_NEAREST},
		"anisotropic": {"texture_filter": S.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC, "uv1_scale": Vector3(9, 9, 9)},
		"no repeat": {"texture_repeat": false, "uv1_offset": Vector3(0.4, 0.3, 0)},
		"scissor": {"transparency": S.TRANSPARENCY_ALPHA_SCISSOR, "alpha_scissor_threshold": 0.4},
		"scissor, both sides": {"transparency": S.TRANSPARENCY_ALPHA_SCISSOR, "cull_mode": S.CULL_DISABLED},
		"hash": {"transparency": S.TRANSPARENCY_ALPHA_HASH}, "alpha": {"transparency": S.TRANSPARENCY_ALPHA},
		"alpha, depth first": {"transparency": S.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS, "cull_mode": S.CULL_DISABLED},
		"added": {"transparency": S.TRANSPARENCY_ALPHA, "blend_mode": S.BLEND_MODE_ADD},
		"multiplied": {"transparency": S.TRANSPARENCY_ALPHA, "blend_mode": S.BLEND_MODE_MUL},
		"inside out": {"cull_mode": S.CULL_FRONT}, "normal map": {"normal_enabled": true, "normal_scale": 0.7},
		"occlusion": {"ao_enabled": true, "ao_light_affect": 0.6}, "occlusion, second UV": {"ao_enabled": true, "ao_light_affect": 1.0, "ao_on_uv2": true},
		"glow, added": {"emission_enabled": true, "emission": Color(0.2, 0.1, 0.0), "emission_energy_multiplier": 0.5},
		"glow, multiplied": {"emission_enabled": true, "emission": Color(1, 0.8, 0.5), "emission_operator": S.EMISSION_OP_MULTIPLY},
		"glow, second UV": {"emission_enabled": true, "emission_on_uv2": true},
		"vertex colours": {"vertex_color_use_as_albedo": true},
		"vertex colours, sRGB": {"vertex_color_use_as_albedo": true, "vertex_color_is_srgb": true},
		"backlight": {"backlight_enabled": true, "backlight": Color(0.4, 0.6, 0.2)},
		"little shine": {"metallic_specular": 0.1, "metallic": 0.0}, "no shine": {"specular_mode": S.SPECULAR_DISABLED},
		"roughness in green": {"roughness_texture_channel": S.TEXTURE_CHANNEL_GREEN},
		"roughness of all": {"roughness_texture_channel": S.TEXTURE_CHANNEL_GRAYSCALE},
		"dithered away": {"distance_fade_mode": S.DISTANCE_FADE_PIXEL_DITHER, "distance_fade_min_distance": 9.0, "distance_fade_max_distance": 11.5},
		"object dithered away": {"distance_fade_mode": S.DISTANCE_FADE_OBJECT_DITHER, "distance_fade_min_distance": 5.0, "distance_fade_max_distance": 18.0},
		"faded away": {"distance_fade_mode": S.DISTANCE_FADE_PIXEL_ALPHA, "distance_fade_min_distance": 5.0, "distance_fade_max_distance": 15.0},
		"unshaded": {"shading_mode": S.SHADING_MODE_UNSHADED}, "lit by vertex": {"shading_mode": S.SHADING_MODE_PER_VERTEX},
		"lambert": {"diffuse_mode": S.DIFFUSE_LAMBERT}, "wrapped": {"diffuse_mode": S.DIFFUSE_LAMBERT_WRAP},
		"toon": {"diffuse_mode": S.DIFFUSE_TOON, "specular_mode": S.SPECULAR_TOON},
		"no ambient": {"disable_ambient_light": true}, "no shadows on it": {"disable_receive_shadows": true},
		"over all": {"no_depth_test": true}, "grown": {"grow": true, "grow_amount": 0.1},
		"rim": {"rim_enabled": true, "rim": 0.8, "rim_tint": 0.3}, "clearcoat": {"clearcoat_enabled": true, "clearcoat": 1.0, "clearcoat_roughness": 0.1},
		"holes with soft edges": {"transparency": S.TRANSPARENCY_ALPHA_SCISSOR, "alpha_antialiasing_mode": S.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE},
		"hash with soft edges": {"transparency": S.TRANSPARENCY_ALPHA_HASH, "alpha_antialiasing_mode": S.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE_AND_TO_ONE, "alpha_antialiasing_edge": 0.5},
		"wax": {"subsurf_scatter_enabled": true, "subsurf_scatter_strength": 0.8, "metallic": 0.0},
		"skin": {"subsurf_scatter_enabled": true, "subsurf_scatter_strength": 0.5, "subsurf_scatter_skin_mode": true, "metallic": 0.0},
		"light through it": {"subsurf_scatter_enabled": true, "subsurf_scatter_strength": 0.5, "subsurf_scatter_transmittance_enabled": true,
			"subsurf_scatter_transmittance_color": Color(1, 0.3, 0.2), "subsurf_scatter_transmittance_boost": 0.5, "metallic": 0.0},
		"picture is sRGB": {"albedo_texture_force_srgb": true},
		"in one picture": {"orm": true}, "in one picture, normal map": {"orm": true, "normal_enabled": true, "ao_enabled": true},
	}


func _test_same(part: int, parts: int) -> void:
	var variants := _variants()
	var names := variants.keys()
	for i in names.size():
		if i % parts != part:
			variants.erase(names[i])
	for from in range(0, variants.size(), COLUMNS * COLUMNS):
		var some := {}
		for what: String in variants.keys().slice(from, from + COLUMNS * COLUMNS):
			some[what] = variants[what]
		await _compare(some)
	for with: Dictionary in [{"billboard_mode": BaseMaterial3D.BILLBOARD_ENABLED}, {"uv1_triplanar": true}, {"refraction_enabled": true},
			{"proximity_fade_enabled": true}, {"heightmap_enabled": true}, {"detail_enabled": true}]:
		_check(SurfaceShader.missing(_material(with)) != "", "%s: said not to be written out" % with.keys()[0])


func _compare(variants: Dictionary) -> void:
	var scene := _scene()
	var mesh := _ball()
	var materials := {}
	for i in variants.size():
		var what: String = variants.keys()[i]
		var ball := MeshInstance3D.new()
		ball.mesh = mesh
		ball.position = _place(i)
		var m := _material(variants[what])
		_check(SurfaceShader.missing(m) == "", what + ": written out")
		ball.material_override = m
		materials[what] = m
		scene.add_child(ball)
	var theirs := await _picture()
	for what: String in materials:
		TileMaterials._set_shader(materials[what], TileMaterials._make(SurfaceShader.Kind.new(materials[what]), []))
	var ours := await _picture()
	var camera := root.get_camera_3d()
	for i in variants.size():
		var a := camera.unproject_position(_place(i) + Vector3(-1, 1, 0) * CELL * 0.5)
		var b := camera.unproject_position(_place(i) + Vector3(1, -1, 0) * CELL * 0.5)
		var rect := Rect2i(a, b - a)
		var cell := theirs.get_region(rect)
		var worst := 0.0
		var other := ours.get_region(rect)
		var spread := 0.0
		for y in cell.get_height():
			for x in cell.get_width():
				var p := cell.get_pixel(x, y)
				var q := other.get_pixel(x, y)
				var d := maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b)))
				worst = maxf(worst, d)
				spread = maxf(spread, absf(p.g - cell.get_pixel(0, 0).g))
		if worst > 2.0 / 255.0:
			theirs.save_png("user://surface_godot.png")
			ours.save_png("user://surface_ours.png")
		_check(worst <= 2.0 / 255.0, "%s: the same picture (worst pixel %.3f)" % [variants.keys()[i], worst])
		_check(spread > 0.1, "%s: and something is in it" % variants.keys()[i])
	scene.free()


func _test_lines() -> void:
	var scene := _scene()
	var tiles := Node3D.new()
	scene.add_child(tiles)
	var ball := MeshInstance3D.new()
	ball.mesh = _ball()
	var m := _material({})
	m.set_meta(&"paint", "green")
	ball.material_override = m
	ball.position = _place(5)
	ball.scale = Vector3.ONE * 3.0
	tiles.add_child(ball)
	var before := await _picture()
	var painter := Painter.new()
	root.add_child(painter)
	var materials := TileMaterials.share(painter, tiles, 0)
	for i in 3:
		await process_frame
	_check(_is_green(await _picture()) and materials.is_patched(m), "the lines are in the material")
	m.emission_enabled = true # Godot makes the material another shader
	for i in 6:
		await process_frame
	_check(_is_green(await _picture()), "and again after it got another shader")
	m.emission_enabled = false
	for i in 6:
		await process_frame
	painter.on = false
	materials.update()
	_check(not materials.is_patched(m), "switched off: given back")
	_check(_same(await _picture(), before), "it looks as before")
	painter.on = true
	materials.update()
	_check(_is_green(await _picture()), "switched on again")
	var billboard := _material({"billboard_mode": BaseMaterial3D.BILLBOARD_ENABLED})
	materials.add_material(billboard)
	_check(not materials.is_patched(billboard), "a material that is not written out keeps Godot's shader")
	var shaders := materials.shader_count
	for i in 20:
		var more := _material({"roughness": i / 20.0})
		more.set_meta(&"paint", "green")
		materials.add_material(more)
	_check(materials.shader_count == shaders, "materials of one kind share a shader (%d)" % shaders)
	for i in 6:
		await process_frame
	_check(materials.count == 2, "materials that are gone are forgotten (%d known)" % materials.count)
	materials.leave(painter)
	await process_frame
	await process_frame
	_check(not is_instance_valid(materials), "without users it goes")
	_check(_same(await _picture(), before), "and the material looks as before")
	painter.free()
	scene.free()


# ---------------------------------------------------------------------------------------------

func _scene() -> Node3D:
	var scene := Node3D.new()
	root.add_child(scene)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_COLOR
	world.environment.background_color = Color(0.1, 0.15, 0.3)
	world.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	world.environment.ambient_light_color = Color(0.5, 0.6, 0.8)
	world.environment.ambient_light_energy = 0.4
	scene.add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-40, 35, 0)
	sun.shadow_enabled = true
	scene.add_child(sun)
	var lamp := OmniLight3D.new()
	lamp.position = Vector3(-3, -4, 3)
	lamp.omni_range = 14.0
	lamp.light_energy = 2.0
	scene.add_child(lamp)
	var wall := MeshInstance3D.new()
	wall.mesh = QuadMesh.new()
	wall.mesh.size = Vector2(30, 30)
	wall.position.z = -2.0
	scene.add_child(wall)
	var camera := Camera3D.new()
	camera.position = Vector3(0, 0, 11)
	camera.fov = 48.0
	scene.add_child(camera)
	camera.current = true
	return scene


func _place(i: int) -> Vector3:
	@warning_ignore("integer_division")
	return Vector3((i % COLUMNS - (COLUMNS - 1) * 0.5) * CELL, ((COLUMNS - 1) * 0.5 - i / COLUMNS) * CELL, 0.0)


## A ball with vertex colours and a second UV.
func _ball() -> ArrayMesh:
	var sphere := SphereMesh.new()
	var arrays := sphere.get_mesh_arrays()
	var colours := PackedColorArray()
	var uv2 := PackedVector2Array()
	for uv: Vector2 in arrays[Mesh.ARRAY_TEX_UV]:
		colours.append(Color(uv.x, 1.0 - uv.y, 0.7, 0.8))
		uv2.append(uv * 5.0)
	arrays[Mesh.ARRAY_COLOR] = colours
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _material(with: Dictionary) -> BaseMaterial3D:
	var m: BaseMaterial3D = ORMMaterial3D.new() if with.has("orm") else StandardMaterial3D.new()
	m.albedo_color = Color(0.9, 0.8, 0.7, 0.9)
	m.albedo_texture = _noise(1, true)
	m.uv1_scale = Vector3(2, 1, 1)
	m.normal_texture = _noise(2, false, true)
	m.ao_texture = _noise(3)
	m.emission_texture = _noise(4)
	if m is ORMMaterial3D:
		m.orm_texture = _noise(5)
	else:
		m.roughness = 0.8
		m.metallic = 0.6
		m.roughness_texture = _noise(5)
		m.metallic_texture = _noise(6)
	for key: String in with:
		if key != "orm":
			m.set(key, with[key])
	return m


var _noises := {}


func _noise(at: int, holes := false, bumps := false) -> Texture2D:
	if not _noises.has(at):
		var random := RandomNumberGenerator.new()
		random.seed = at
		var image := Image.create(16, 16, false, Image.FORMAT_RGBA8)
		for y in 16:
			for x in 16:
				var c := Color(random.randf(), random.randf(), random.randf(), random.randf() if holes else 1.0)
				if bumps:
					c = Color(0.3 + 0.4 * c.r, 0.3 + 0.4 * c.g, 1.0)
				image.set_pixel(x, y, c)
		image.resize(64, 64, Image.INTERPOLATE_CUBIC)
		image.generate_mipmaps()
		_noises[at] = ImageTexture.create_from_image(image)
	return _noises[at]


func _picture() -> Image:
	for i in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


func _is_green(image: Image) -> bool:
	var at := root.get_camera_3d().unproject_position(_place(5))
	var c := image.get_pixelv(Vector2i(at))
	return c.g > 0.9 and c.r < 0.6


func _same(a: Image, b: Image) -> bool:
	var x := a.get_data()
	var y := b.get_data()
	for i in x.size():
		if absi(x[i] - y[i]) > 2:
			return false
	return true


func _check(ok: bool, what: String) -> void:
	print("[surface] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
