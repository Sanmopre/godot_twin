extends SceneTree
## Test of the floodlights of NightLights: the points of light of two masts of an apron and of a runway lamp, as the tile
## loader makes them; each mast gets one light that shines the way its lenses face, the runway lamp none.
##
## Usage (exit code 0 = pass, 1 = fail): godot --headless --path test_project --script res://tests/test_flood_lights.gd

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var node := MeshInstance3D.new()
	var mesh := ArrayMesh.new()
	var out := Vector3(0.0, -1.0, 1.0).normalized()
	_points(mesh, "airport/TST/apron", [[Vector3(-0.6, 24, 0), out], [Vector3(0, 24, 0), out], [Vector3(0.6, 25, 0), out],
			[Vector3(60, 24, 0.2), out], [Vector3(60, 24, -0.2), Vector3(0.0, -1.0, -1.0).normalized()]])
	_points(mesh, "airport/TST/09-27/edge", [[Vector3(20, 0.3, 0), Vector3.BACK]])
	node.mesh = mesh
	root.add_child(node)
	var lights := NightLights.new()
	lights.lanterns.add_floods(node)
	var found := lights.lanterns.floods
	_check(found.size() == 2, "one light for each mast: %d" % found.size())
	if found.size() == 2:
		_check(found[0].position.distance_to(Vector3(0, 24.333, 0) + out * 1.2) < 0.01, "just before the middle of its lamps: %s" % found[0].position)
		_check((-found[0].basis.z).distance_to(out) < 0.01, "shines the way the lenses face: %s" % -found[0].basis.z)
		_check((-found[1].basis.z).distance_to(Vector3.DOWN) < 0.01, "lamps to both sides: straight down: %s" % -found[1].basis.z)
		lights.night = 1.0
		lights.lanterns.update(1.0e-9)
		_check(found[0].visible and is_equal_approx(found[0].light_energy, lights.flood_intensity * 1.0e-9), "lit at night")
		lights.lanterns.update(1.0e6)
		_check(is_equal_approx(found[0].light_energy, lights.flood_pool_max_display * 625.0), "and never glaring")
		lights.night = 0.0
		lights.lanterns.update(1.0)
		_check(not found[0].visible, "off by day")
	lights.lanterns.add_floods(node)
	_check(lights.lanterns.floods.size() == found.size(), "a node is looked at once")
	lights.free()
	print("[flood lights] %s" % ("PASS" if _failures.is_empty() else "FAIL: " + ", ".join(_failures)))
	quit(0 if _failures.is_empty() else 1)


## A surface of light points: four vertices for each lamp, the way it faces as the normal.
func _points(mesh: ArrayMesh, group: String, lamps: Array) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var points := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	for lamp in lamps:
		for k in [0, 1, 2, 0, 2, 3]:
			indices.append(points.size() + k)
		for i in 4:
			points.append(lamp[0])
			normals.append(lamp[1])
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := ShaderMaterial.new()
	material.set_shader_parameter("intensity", 1.0)
	material.set_meta("emissive_strength", 4.0)
	material.set_meta("light_group", group)
	mesh.surface_set_material(mesh.get_surface_count() - 1, material)


func _check(ok: bool, what: String) -> void:
	print("[flood lights] %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures.append(what)
