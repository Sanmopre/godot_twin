extends SceneTree
## Regenerates the demo scenes of the test project from code, so they always
## match the current API of the extension.
##
##   godot --headless --path test_project --script res://tools/build_test_scenes.gd

# Must match tools/make_sample_tileset.py
const SAMPLE_LAT := 39.7392
const SAMPLE_LON := -104.9903
const SAMPLE_GROUND_HEIGHT := 1600.0


const GEO_FLY_CAM_SCRIPT := "res://scripts/geo_fly_camera.gd"

# Large local tileset (CDB export) viewed with the geo fly camera.
# Override with: -- --cdb-url=D:/data/tileset.json
const DEFAULT_CDB_URL := "C:/Cesium/output/output/tileset.json"


func _initialize() -> void:
	var cdb_url := DEFAULT_CDB_URL
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--cdb-url="):
			cdb_url = arg.trim_prefix("--cdb-url=")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://scenes"))
	var ok := _build_local_tileset_scene("res://scenes/local_tileset.tscn")
	ok = _build_geo_scene("res://scenes/cdb_tileset.tscn", cdb_url) and ok
	quit(0 if ok else 1)


## Scene for a big georeferenced local tileset: sky, sun, georeference,
## tileset and a GeoFlyCamera (camera at the origin, the georeference moves).
func _build_geo_scene(path: String, url: String) -> bool:
	var root := Node3D.new()
	root.name = "LocalGeoTileset"

	var env := WorldEnvironment.new()
	env.name = "WorldEnvironment"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	# The engine frame is local East-Up-South, so Godot's Y-up skies are level.
	sky.sky_material = PhysicalSkyMaterial.new()
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_energy = 0.6
	environment.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.environment = environment
	_add(root, env, root)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.shadow_enabled = false
	_add(root, sun, root)

	var georef = ClassDB.instantiate("CesiumGeoreference")
	georef.name = "CesiumGeoreference"
	georef.origin_type = 0 # Cartographic origin; the camera script moves it
	georef.frame_type = 0 # Local horizontal: engine X = East, Y = Up, Z = South at the origin
	_add(root, georef, root)

	var tileset = ClassDB.instantiate("Cesium3DTileset")
	tileset.name = "LocalTileset"
	tileset.url = url
	tileset.maximum_screen_space_error = 16.0
	tileset.create_physics_meshes = false
	# CDB terrain is KHR_materials_unlit without normals: light it by the sun
	tileset.ignore_khr_materials_unlit = true
	tileset.generate_missing_normals_smooth = true
	_add(georef, tileset, root)

	var cam := Camera3D.new()
	cam.name = "GeoFlyCamera"
	cam.set_script(load(GEO_FLY_CAM_SCRIPT))
	_add(root, cam, root)
	cam.set("georeference", georef)
	var tilesets: Array[Cesium3DTileset] = [tileset]
	cam.set("tilesets", tilesets)
	cam.set("fallback_sun_light", sun) # aimed as the camera moves
	return _save(root, path)


func _save(root: Node, path: String) -> bool:
	var packed := PackedScene.new()
	var err := packed.pack(root)
	if err != OK:
		push_error("Failed to pack %s: %s" % [path, error_string(err)])
		return false
	err = ResourceSaver.save(packed, path)
	if err != OK:
		push_error("Failed to save %s: %s" % [path, error_string(err)])
		return false
	print("Saved ", path)
	root.free()
	return true


func _build_local_tileset_scene(path: String) -> bool:
	var root := Node3D.new()
	root.name = "LocalTilesetDemo"

	var env := WorldEnvironment.new()
	env.name = "WorldEnvironment"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment = environment
	_add(root, env, root)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-55.0, 35.0, 0.0)
	sun.shadow_enabled = true
	_add(root, sun, root)

	var georef = ClassDB.instantiate("CesiumGeoreference")
	georef.name = "CesiumGeoreference"
	georef.origin_type = 0 # Cartographic origin
	# The georeference origin is where the camera sits: 60 m above the sample plate
	georef.latitude = SAMPLE_LAT
	georef.longitude = SAMPLE_LON
	georef.altitude = SAMPLE_GROUND_HEIGHT + 60.0
	_add(root, georef, root)

	var tileset = ClassDB.instantiate("Cesium3DTileset")
	tileset.name = "SampleCityTileset"
	# Local tilesets: res://, user://, file:///C:/..., or an absolute path all work
	tileset.url = "res://tilesets/sample_city/tileset.json"
	tileset.create_physics_meshes = true
	_add(georef, tileset, root)

	var cam := GeoCamera.new()
	cam.name = "GeoCamera"
	cam.latitude = SAMPLE_LAT
	cam.longitude = SAMPLE_LON
	cam.height = SAMPLE_GROUND_HEIGHT + 60.0
	_add(root, cam, root)
	cam.georeference = georef

	var packed := PackedScene.new()
	var err := packed.pack(root)
	if err != OK:
		push_error("Failed to pack %s: %s" % [path, error_string(err)])
		return false
	err = ResourceSaver.save(packed, path)
	if err != OK:
		push_error("Failed to save %s: %s" % [path, error_string(err)])
		return false
	print("Saved ", path)
	root.free()
	return true


func _add(parent: Node, child: Node, owner_node: Node) -> void:
	parent.add_child(child)
	child.owner = owner_node
