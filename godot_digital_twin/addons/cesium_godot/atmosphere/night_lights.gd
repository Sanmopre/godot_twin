class_name NightLights
extends Node
## Night lighting of a tileset, from what its tiles already carry:
##
## - Street lamps: instanced models (EXT_mesh_gpu_instancing) at least min_lamp_height tall whose materials are
##   lamp_surfaces (meta surface_material) and not already emissive (the tileset's own lights, e.g. airport lights,
##   have meta emissive_strength) get a glowing lamp (the smallest surface at the top of the model), a glow sprite
##   that keeps a few pixels wide and fades with distance, and the nearest lamp_lights of them a real light
##   (SpotLight3D) that lights the street below.
## - Lanterns: other lamps, also those merged into the mesh of a tile (detailed districts). Their glass is a material of
##   lamp_surfaces that is transparent or has an emission; each piece of glass wide enough to be a lantern (not the
##   bulbs of a string of lights) gets an OmniLight3D of its own, which lights the walls and the street around it.
##   A flat panel is the lamp of a tall road light: it gets a SpotLight3D that lights the road below.
## - Lit windows: textured materials of window_surfaces (plaster, stone, brick facades) get an additive pass
##   (next_pass) that lights the glass of their texture (dark, bluish texels, a pane of them: bricks and stones are too small),
##   a random share of windows lit by the local time of day.
## - Rooms: detailed buildings carry their windows as materials with their own picture of the lit room (emission) and
##   the share of all windows from which on it is lit (meta lit_share): each kind of room is on or off as a whole.
## - The city's glow: the lamps around the camera light the fog and the clouds from below
##   (Atmosphere.ground_glow_luminance) and count in the exposure (Atmosphere.artificial_illuminance_lux).
## - The tileset's own lights (airports, warning lights of tall structures): NightLights tells the tileset the time of
##   day, the time of the flashes and the haze (Cesium3DTileset.update_lights).
##
## - Floodlights: the tileset's own lights whose group ends in one of flood_groups (the lamps on the masts of an airport's
##   aprons, "airport/SVQ/apron") light the ground: a SpotLight3D for the lamps of each mast, the way their lenses face.
##
## The host switches lights by group (set_light_group: a path such as "airport/SVQ/09-27/papi" or the start of one; the
## street lamps and windows without a group of their own are "city/street_lamps" and "city/windows") and the city's lights by
## area (set_light_area: a circle on the ground).
##
## Everything is in physical units times the Atmosphere's exposure (cd/m2 for surfaces, cd for lamps), so lamps and
## windows are invisible by day and keep their brightness relative to the moonlit scene at night. Lamps switch on
## as the sun goes below lights_on_elevation.

##
## The parts are in night/. They ask the tiles through night/tile_reader.gd.

const StreetLamps := preload("night/street_lamps.gd")
const Lanterns := preload("night/lanterns.gd")
const FacadeWindows := preload("night/facade_windows.gd")
const GlowingMaterials := preload("night/glowing_materials.gd")
const LightAreas := preload("night/light_areas.gd")

@export var atmosphere: Atmosphere
## The tileset whose tiles are lit (a Cesium3DTileset); empty: every tile under the scene.
@export var tileset: Node3D
@export var clock: CelestialClock
## Lamps and windows on or off.
@export var enabled := true
## Lamps switch on when the sun is below this elevation (degrees), fully a few degrees lower.
@export_range(-12.0, 10.0) var lights_on_elevation := 2.0

@export_group("Street lamps")
## Surface materials (meta surface_material) of a lamp's light: the instanced models made of them are lamps, also on a post
## of another material when the light is right above it.
@export var lamp_surfaces := PackedStringArray(["light"])
## Shortest model that is a street lamp (m): lower lamp models (bollards, crosses) are left dark.
@export var min_lamp_height := 2.5
## The light is this far below the top of the lamp model (m).
@export var lamp_drop := 0.45
## Luminous intensity of a lamp downwards (cd).
@export var lamp_intensity := 2500.0
## Luminance of the lit lamp (cd/m2).
@export var lamp_luminance := 30000.0
@export var lamp_color := Color(1.0, 0.78, 0.52)
## Real lights at the lamps nearest the camera (each lights the street around it).
@export_range(0, 256) var lamp_lights := 48
## Reach of each lamp's light (m) and its cone (degrees from the vertical).
@export var lamp_light_range := 40.0
@export_range(10.0, 89.0) var lamp_light_angle := 70.0
## Brightest a white street under a lamp is drawn (display units, 1 = white; 4 m below the light): the night's
## exposure is raised to keep the scene readable, and would turn the pools of light into glare.
@export var lamp_pool_max_display := 0.8
## Brightest the lamp's head and its glow are drawn (display units, 1 = white): their physical luminance is
## thousands of times the moonlit scene's, which would only glare.
@export var lamp_max_display := 4.0
## Glow sprite: size (m), and the distances where it starts and ends fading out (m).
@export var sprite_size := 0.9
@export var sprite_fade := Vector2(3000.0, 9000.0)

@export_group("Lanterns")
## Narrowest glass that is a lantern (m).
@export var min_lantern_width := 0.15
## Narrowest flat panel that is the lamp of a road light (m); its light is lamp_intensity, like that of a street lamp.
@export var min_panel_width := 0.42
## Brightest a white road 9 m below a road light is drawn (display units, 1 = white): over 1, because asphalt is dark.
@export var panel_pool_max_display := 1.2
## Luminous intensity of a lantern (cd), and how far its light reaches (m).
@export var lantern_intensity := 400.0
@export var lantern_range := 14.0
## Brightest a white surface 3 m from a lantern is drawn (display units, 1 = white).
@export var lantern_pool_max_display := 0.5
## Lanterns farther than this from the camera light nothing (m); they fade out over the last third.
@export var lantern_distance := 120.0

@export_group("Floodlights")
## Last part of the light groups that light the ground around them.
@export var flood_groups := PackedStringArray(["apron"])
@export var flood_color := Color(1.0, 0.94, 0.84)
## Luminous intensity of the lamps of a mast together (cd).
@export var flood_intensity := 90000.0
## Reach of a mast's light (m) and its cone (degrees from the middle of the beam).
@export var flood_range := 140.0
@export_range(10.0, 89.0) var flood_angle := 76.0
## Brightest a white surface 25 m from the lamps is drawn (display units, 1 = white): over 1, because concrete is grey and
## most of it is farther away.
@export var flood_pool_max_display := 2.4
## Lamps of one mast are at most this far apart (m).
@export var flood_spread := 6.0
## Masts farther than this from the camera light nothing (m), and those nearer than the second number cast shadows.
@export var flood_distance := 1500.0
@export var flood_shadow_distance := 180.0

@export_group("Windows")
## Surface materials (meta surface_material) of facades that may have windows (textured ones only).
@export var window_surfaces := PackedStringArray(["plaster", "stone", "brick"])
## Windows per texture repeat (across, up), for the random choice of the lit ones.
@export var window_grid := Vector2(2.0, 2.0)
## Luminance of a lit window (cd/m2) and its colour.
@export var window_luminance := 3.0
## Brightest a lit window is drawn (display units, 1 = white): the night's exposure is raised to keep the scene
## readable, which would blow lit windows out into glare.
@export var window_max_display := 0.7
## The same for the rooms behind the windows of detailed buildings, whose pictures are darker than one flat colour.
@export var room_luminance := 6.0
@export var room_max_display := 1.1
@export var window_color := Color(1.0, 0.68, 0.32)
## Share of windows lit at each local hour (0 = midnight), interpolated.
@export var window_lit_by_hour := PackedFloat32Array([0.30, 0.22, 0.15, 0.10, 0.08, 0.10, 0.25, 0.35, 0.25, 0.15,
		0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.15, 0.25, 0.45, 0.60, 0.65, 0.62, 0.52, 0.40])

@export_group("City glow")
## Reflectance of the lit ground (for the glow on the fog and clouds).
@export_range(0.0, 1.0) var ground_albedo := 0.15
## Luminous flux of a lamp (lm), for the average illuminance of the lit ground.
@export var lamp_flux := 8000.0
## Share of the lamps' average illuminance counted in the exposure: small, so the night stays readable (the
## street under the nearest lamps is lit by real lights, the rest of the scene only by the moon and the sky).
@export_range(0.0, 1.0) var exposure_weight := 0.1

## Groups of the city lights whose tiles name none.
const STREET_LAMPS := "city/street_lamps"
const WINDOWS := "city/windows"
const MAX_AREAS := LightAreas.MOST

## Time of the flashing lights (s); NAN: UTC of this computer, so that images side by side flash together.
var flash_time := NAN

## Lamps known (in loaded tiles), real lights placed, lit windows' share now: for tests and the debug panel.
var lamp_count: int:
	get: return lamps.count
var lights_placed: int:
	get: return lamps.placed
var lit_fraction := 0.0
var night := 0.0

var lamps := StreetLamps.new(self)
var lanterns := Lanterns.new(self)
var windows := FacadeWindows.new(self)
var glow := GlowingMaterials.new(self)
var areas := LightAreas.new()

var _next_update := 0.0
var _next_prune := 0.0
var _levels := {} # of the groups asked for in this frame


func _ready() -> void:
	add_to_group(&"night_lights")
	process_priority = 115 # after Atmosphere (110): its exposure
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	if clock == null:
		clock = get_tree().get_first_node_in_group(&"celestial_clock") as CelestialClock
	TileNodes.follow(self, tileset, _on_shown)


func _exit_tree() -> void:
	windows.attach(false)


func _on_shown(node: GeometryInstance3D) -> void:
	_add.call_deferred(node)


func _add(node: GeometryInstance3D) -> void:
	if not is_instance_valid(node) or not node.is_inside_tree():
		return
	if node is MultiMeshInstance3D:
		lamps.add(node)
		lanterns.add(node)
		glow.add_rooms(node)
	else:
		glow.add_rooms(node)
		lanterns.add(node)
		lanterns.add_floods(node)
		windows.add(node)


## Whether a material is that of a lamp's light.
func is_lamp(m: Material) -> bool:
	return str(m.get_meta(&"surface_material", "")) in lamp_surfaces


## Share of windows lit at the local (mean solar) time.
func window_share() -> float:
	if window_lit_by_hour.is_empty():
		return 0.0
	var hours := 12.0
	if clock != null and atmosphere != null and atmosphere.celestial_lights != null:
		var jd := clock.get_julian_date()
		var lon: float = atmosphere.celestial_lights.georeference.longitude if atmosphere.celestial_lights.georeference != null else 0.0
		hours = fposmod((jd - floor(jd) - 0.5) * 24.0 + lon / 15.0, 24.0)
	var n := window_lit_by_hour.size()
	var x := hours / 24.0 * n
	var i := int(floor(x)) % n
	return lerpf(window_lit_by_hour[i], window_lit_by_hour[(i + 1) % n], x - floor(x))


# --- Switching ----------------------------------------------------------------------------

## Brightness (0 off .. 1) of a group of lights and all under it: a path such as "airport/SVQ/09-27/papi", "obstruction",
## "district/madrid_latina", "city/street_lamps" or "city/windows". A longer path wins over a shorter one.
func set_light_group(group: String, level: float) -> void:
	if tileset != null and tileset.has_method(&"set_light_group_level"):
		tileset.set_light_group_level(group, level)
	_levels.clear()


## All groups at full brightness again.
func clear_light_groups() -> void:
	if tileset != null and tileset.has_method(&"clear_light_group_levels"):
		tileset.clear_light_group_levels()
	_levels.clear()


## The brightness of a group now.
func light_level(group: String) -> float:
	if not _levels.has(group):
		_levels[group] = tileset.get_light_group_level(group) if tileset != null and tileset.has_method(&"get_light_group_level") else 1.0
	return _levels[group]


## The groups of the loaded tiles, sorted.
func light_groups() -> PackedStringArray:
	var found := {}
	if tileset != null and tileset.has_method(&"get_light_groups"):
		for group in tileset.get_light_groups():
			found[group] = true
	for group in lamps.groups() + lanterns.groups() + glow.groups():
		found[group] = true
	if not windows.is_empty():
		found[WINDOWS] = true
	var out := PackedStringArray(found.keys())
	out.sort()
	return out


## Brightness (0 off .. 1) of the street lamps, lanterns, windows and rooms in a circle on the ground (radius in m): a
## district without power, for example. An area set later wins where two overlap. False when there are MAX_AREAS already.
func set_light_area(area: String, latitude: float, longitude: float, radius: float, level: float) -> bool:
	_next_update = 0.0
	return areas.put(area, latitude, longitude, radius, level)


## False when there is no such area.
func clear_light_area(area: String) -> bool:
	_next_update = 0.0
	return areas.remove(area)


func clear_light_areas() -> void:
	_next_update = 0.0
	areas.clear()


## The areas set: name -> {latitude, longitude, radius, level}.
func light_areas() -> Dictionary:
	return areas.all()


## The brightness the areas leave at a place of the world.
func area_level(world: Vector3) -> float:
	return areas.level_at(world)


# --- Per frame ----------------------------------------------------------------------------

func _process(_delta: float) -> void:
	if atmosphere == null or atmosphere.celestial_lights == null:
		return
	var sun_el: float = atmosphere.celestial_lights.sun_azimuth_elevation.y
	var dark := smoothstep(lights_on_elevation, lights_on_elevation - 4.0, sun_el)
	night = dark if enabled else 0.0
	lit_fraction = window_share()
	var exposure := atmosphere.exposure
	# Haze and fog between the camera and the lights (they are drawn after the aerial perspective)
	var extinction := atmosphere.haze_extinction_km() / 1000.0
	if atmosphere.fog_light_transmittance(atmosphere.camera_radius_km) < 1.0:
		extinction += atmosphere.fog_extinction_km() / 1000.0
	_levels.clear()
	areas.place(atmosphere.celestial_lights.georeference)
	if tileset != null and tileset.has_method(&"update_lights"):
		# Every hour the count starts again, so that it stays exact in the shaders
		tileset.update_lights(dark, flash_time if not is_nan(flash_time) else fmod(Time.get_unix_time_from_system(), 3600.0), extinction)

	glow.update(exposure)
	var now := Time.get_ticks_msec() * 0.001
	if now >= _next_update:
		_next_update = now + 0.25
		var camera := get_viewport().get_camera_3d()
		var at := camera.global_position if camera != null else Vector3.ZERO
		lamps.choose(at)
		_update_city_glow(at)
		glow.darken_areas()
	if now >= _next_prune:
		_next_prune = now + 5.0
		glow.prune()
		windows.prune()
	lamps.update(exposure, extinction)
	lanterns.update(exposure)
	windows.update(exposure, extinction)


## Average illuminance of the lit ground around the camera, from the lamps within a radius that grows with the
## camera's height above them: the fog's and clouds' glow from below, and the exposure.
func _update_city_glow(camera: Vector3) -> void:
	if night <= 0.0 or lamps.count == 0:
		atmosphere.ground_glow_luminance = 0.0
		atmosphere.artificial_illuminance_lux = 0.0
		return
	var nearest := lamps.near(camera, 20000.0, 1)
	var height := 50.0
	if not nearest.is_empty():
		height = maxf(camera.y - (nearest[0][1] as Vector3).y, 50.0)
	var radius := clampf(height * 2.0, 300.0, 15000.0)
	var lux := lamps.near(camera, radius, 100000).size() * lamp_flux * 0.6 / (PI * radius * radius)
	atmosphere.artificial_illuminance_lux = lux * exposure_weight * night
	atmosphere.ground_glow_luminance = lux * ground_albedo / PI * night
