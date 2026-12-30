class_name GroundWeather
extends Node
## What rain and snow do to the ground, the roofs and everything else of the tiles: surfaces get wet and dark, puddles
## fill where the ground is low, snow covers what looks up, and all of it goes away again when the weather is over.
##
## - The rain and snow of an Atmosphere (its Weather settings) fill three stores: a film of water, puddles and snow. Sun
##   and wind dry them. `speed` makes that faster than in reality. A host can fix each of them instead (fixed_*).
## - Only what lies under the open sky gets any of it: a picture from above (256 m around the camera, 25 cm a pixel, taken
##   again when the camera has moved on or tiles have loaded) says what is under a roof, an awning, a bridge or a balcony,
##   and where the ground is lower than around it: along kerbs and in worn hollows. Farther away all that looks up counts.
## - Places with a weather of their own (Atmosphere.areas) have stores of their own; the nearest four are shown.
## - The materials of the tiles keep their StandardMaterial3D; the shader behind them gets the lines for it
##   (TileMaterials), and does next to nothing in dry weather.
## - The pattern of puddles and patches is fixed to the Earth: it stays while the origin moves, and is the same on every
##   computer that shows the place.
##
## The infrared twins of Iris read the same global uniforms. Needs Forward+; without a RenderingDevice (headless) only the
## stores are worked out.

const Shaders := preload("ground_weather_shaders.gd")
const MapEffect := preload("ground_weather_map.gd")

## Precipitation (mm of water an hour) at full intensity: heavy.
const HEAVY_MM_H := 8.0
## Water that wets a surface (mm), that fills the puddles (mm).
const FILM_MM := 0.25
const PUDDLE_MM := 3.0
## Fresh snow is ten times as deep as its water.
const SNOW_PER_WATER := 10.0
const DEEPEST_SNOW := 0.5
## Per surface material: how much snow stays on it, puddles, film of water, share of holes that the map sees in it.
const KINDS := {
	"": [1.0, 0.5, 1.0, 0.0],
	"asphalt": [1.0, 1.0, 1.0, 0.0], "concrete": [1.0, 1.0, 1.0, 0.0], "road_paint": [1.0, 1.0, 1.0, 0.0],
	"stone_paving": [1.0, 1.0, 1.0, 0.0], "soil": [1.0, 1.0, 1.0, 0.0], "gravel": [1.0, 0.7, 1.0, 0.0],
	"terrain": [1.0, 0.7, 1.0, 0.0], "sand": [1.0, 0.3, 1.0, 0.0], "grass": [1.0, 0.3, 0.8, 0.0], "rock": [1.0, 0.4, 1.0, 0.0],
	"vegetation": [0.8, 0.0, 0.6, 0.7], "roof_tile": [1.0, 0.0, 1.0, 0.0], "brick": [1.0, 0.0, 1.0, 0.0],
	"plaster": [1.0, 0.0, 1.0, 0.0], "stone": [1.0, 0.2, 1.0, 0.0], "wood": [1.0, 0.1, 1.0, 0.0],
	"skin": [0.1, 0.0, 0.4, 0.0], "clothing": [0.3, 0.0, 0.6, 0.0], "glass": [0.3, 0.0, 0.0, 0.0],
	"light": [0.2, 0.0, 0.0, 0.0], "water": [0.0, 0.0, 0.0, 0.0],
}

@export var atmosphere: Atmosphere
@export var georeference: Node3D
## The tileset whose surfaces the weather reaches.
@export var tileset: Node3D
## The camera around which shelter is worked out; empty: the current one of the viewport.
@export var camera: Camera3D
@export var enabled := true:
	set(value):
		enabled = value
		if _tile_materials != null:
			_tile_materials.update()
			_map_wanted = true

@export_group("Now")
## Film of water on surfaces (0 = dry, 1 = wet).
@export_range(0.0, 1.0) var wetness := 0.0
## How far the puddles are filled.
@export_range(0.0, 1.0) var puddles := 0.0
## Depth of the snow on level ground (m).
@export_range(0.0, 0.5, 0.001, "suffix:m") var snow_depth := 0.0

@export_group("Course")
## The rain and snow of the Atmosphere change the values above; off: they stay as they are set.
@export var automatic := true
## How many times faster than in reality the ground gets wet, dries, whitens and thaws. In reality heavy rain wets a
## street in 2 minutes and fills its puddles in 20, and heavy snow covers it in 10.
@export_range(0.0, 100.0, 0.1) var speed := 5.0
## Snow that melts in an hour when it is not snowing (cm; 0 = frost, it stays). Rain on snow melts more.
@export_range(0.0, 10.0, 0.1, "suffix:cm/h") var thaw := 1.0

@export_group("Fixed by a host")
## From 0 on: this value, whatever the weather does; -1: none.
@export_range(-1.0, 1.0) var fixed_wetness := -1.0
@export_range(-1.0, 1.0) var fixed_puddles := -1.0
@export_range(-1.0, 0.5, 0.001) var fixed_snow_depth := -1.0

## Places of their own that the shaders know at a time.
const MOST_PLACES := 4
## An area that is there when Iris starts has had its weather for a while (s after the start).
const START_SECONDS := 10.0

## For tests and the debug panel: how often the map was taken.
var map_updates := 0

## Seconds on a clock that several computers share, set every frame before this node's _process: the rings of the drops in
## the puddles are then the same on all of them. NAN: a clock of its own.
var shared_time := NAN

var _tile_materials: TileMaterials
var _rd: RenderingDevice
var _viewport: SubViewport
var _eye: Camera3D
var _effect: MapEffect
var _textures: Array[RID] = []
var _wrappers: Array[Texture2DRD] = []
var _shown := 0 # which of the two maps is in use
# Where a map is: the Earth-centred place of its middle and its axes there
var _places: Array[Dictionary] = [{}, {}]
var _drawing := false
var _map_wanted := false
var _tiles := -1
var _quiet := 0.0
var _since := 1e9
var _time := 0.0
var _started := false
var _age := 0.0
var _seen := {} # areas whose stores have begun
var _whiteness := 0.0 # when the bounced light was last told
var _wet_told := 0.0
static var _globals_added := false
static var _noise: ImageTexture3D
static var _nothing: ImageTexture


func _ready() -> void:
	add_to_group(&"ground_weather")
	process_priority = 128 # after GeoViews (50) and the Atmosphere (110), before BouncedLight (130)
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return
	register_globals()
	_make_camera()
	RenderingServer.call_on_render_thread(_create_gpu_resources)
	RenderingServer.force_sync()
	get_tree().node_added.connect(_on_node_added)
	for n in (tileset if tileset != null else get_tree().root).find_children("*", "GeometryInstance3D", true, false):
		_on_node_added(n)
	_tile_materials = TileMaterials.share(self, tileset, 0)


func _exit_tree() -> void:
	if _tile_materials == null:
		return
	if is_instance_valid(_tile_materials):
		_tile_materials.leave(self)
	_tile_materials = null
	RenderingServer.global_shader_parameter_set(&"ground_weather", Vector4.ZERO)
	RenderingServer.global_shader_parameter_set(&"ground_weather_map", _nothing.get_rid())
	RenderingServer.call_on_render_thread(_free_gpu_resources)


## The global uniforms, for every shader that shows the weather on a surface (also without this node: dry).
static func register_globals() -> void:
	if _globals_added:
		return
	_globals_added = true
	_nothing = ImageTexture.create_from_image(Image.create(1, 1, false, Image.FORMAT_RGF))
	_noise = _make_noise()
	var none := Projection(Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO)
	for key in Shaders.GLOBALS:
		var value: Variant = Vector4.ZERO
		match Shaders.GLOBALS[key]:
			RenderingServer.GLOBAL_VAR_TYPE_MAT4: value = none
			RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D: value = _nothing.get_rid()
			RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D: value = _noise.get_rid()
		RenderingServer.global_shader_parameter_add(key, Shaders.GLOBALS[key], value)


## The noise of the global uniforms, for others that need one (PlantWind).
static func noise_texture() -> Texture3D:
	return _noise


## Four different noises that repeat without a seam; the same on every computer.
static func _make_noise() -> ImageTexture3D:
	const N := 64
	var channels: Array[PackedByteArray] = []
	for c in 4:
		var noise := FastNoiseLite.new()
		noise.seed = 11 + c * 101
		noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		noise.frequency = 5.0 / N
		noise.fractal_octaves = 3
		var bytes := PackedByteArray()
		for slice in noise.get_seamless_image_3d(N, N, N):
			slice.convert(Image.FORMAT_L8)
			bytes.append_array(slice.get_data())
		channels.append(bytes)
	var slices: Array[Image] = []
	for z in N:
		var data := PackedByteArray()
		data.resize(N * N * 4)
		for i in N * N:
			for c in 4:
				data[i * 4 + c] = channels[c][z * N * N + i]
		slices.append(Image.create_from_data(N, N, false, Image.FORMAT_RGBA8, data))
	var texture := ImageTexture3D.new()
	texture.create(Image.FORMAT_RGBA8, N, N, N, false, slices)
	return texture


## Whether anything lies on the ground, also in one of the areas.
func is_dry() -> bool:
	return maxf(wetness, maxf(puddles, snow_depth)) <= 0.001 \
			and _areas().all(func(a): return maxf(a.wetness, maxf(a.puddles, a.snow_depth)) <= 0.001)


## Film of water, puddles and snow (m) under the open sky at a place.
func ground_at(latitude: float, longitude: float) -> Vector3:
	var now := Vector3(wetness, puddles, snow_depth)
	for area in _nearest():
		now = now.lerp(Vector3(area.wetness, area.puddles, area.snow_depth), area.share_at(latitude, longitude))
	return now


func _areas() -> Array[WeatherArea]:
	var none: Array[WeatherArea] = []
	return atmosphere.areas if atmosphere != null else none


## The areas that the shaders show, the nearest to the camera. In the order in which they were given: the last one lies on top.
func _nearest() -> Array[WeatherArea]:
	var areas := _areas()
	if areas.size() <= MOST_PLACES or georeference == null:
		return areas.slice(0, MOST_PLACES)
	var far := areas.map(func(a: WeatherArea): return a.centre_in_engine(georeference).length() - maxf(a.half_size.x, a.half_size.y))
	var sorted := far.duplicate()
	sorted.sort()
	var out: Array[WeatherArea] = []
	for i in areas.size():
		if far[i] <= sorted[MOST_PLACES - 1] and out.size() < MOST_PLACES:
			out.append(areas[i])
	return out


# --- The course of the weather --------------------------------------------------------------

func _process(delta: float) -> void:
	_time = fmod(_time + delta, 600.0) if is_nan(shared_time) else fposmod(shared_time, 600.0)
	if automatic:
		var rain := 0.0
		var snow := 0.0
		if atmosphere != null and atmosphere.precipitation != Precipitation.Type.NONE:
			var water := atmosphere.precipitation_intensity * HEAVY_MM_H
			if atmosphere.precipitation == Precipitation.Type.SNOW:
				snow = water
			else:
				rain = water
		if not _started and rain + snow > 0.0:
			advance(3600.0, rain, snow) # it was raining before the start
		else:
			advance(delta * speed, rain, snow)
		_advance_areas(delta, rain, snow)
	_started = true
	_age += delta
	if fixed_wetness >= 0.0:
		wetness = fixed_wetness
	if fixed_puddles >= 0.0:
		puddles = fixed_puddles
	if fixed_snow_depth >= 0.0:
		snow_depth = fixed_snow_depth
	for area in _areas():
		if area.fixed_wetness >= 0.0:
			area.wetness = area.fixed_wetness
		if area.fixed_puddles >= 0.0:
			area.puddles = area.fixed_puddles
		if area.fixed_snow_depth >= 0.0:
			area.snow_depth = area.fixed_snow_depth
	if _tile_materials == null:
		return
	_update_map(delta)
	_publish()
	_tell_bounced_light()


## The areas' own stores. A new one begins with what lies there from the scene's weather.
func _advance_areas(delta: float, scene_rain: float, scene_snow: float) -> void:
	var seen := {}
	for area in _areas():
		var rain := scene_rain
		var snow := scene_snow
		if area.precipitation != WeatherArea.AS_THE_SCENE:
			var water := area.precipitation_intensity * HEAVY_MM_H if area.precipitation != Precipitation.Type.NONE else 0.0
			snow = water if area.precipitation == Precipitation.Type.SNOW else 0.0
			rain = water - snow
		var seconds := delta * speed
		if not _seen.has(area):
			area.wetness = wetness
			area.puddles = puddles
			area.snow_depth = snow_depth
			if _age < START_SECONDS and rain + snow > 0.0:
				seconds = 3600.0
		seen[area] = true
		_advance_store(area, seconds, rain, snow, area.wind_speed)
	_seen = seen


## The stores after `seconds` of rain and snow (mm of water an hour).
func advance(seconds: float, rain: float, snow: float) -> void:
	_advance_store(self, seconds, rain, snow, -1.0)


## The same for the stores of this node or of an area; wind below 0: the scene's.
func _advance_store(store: Object, seconds: float, rain: float, snow: float, wind: float) -> void:
	var hours := seconds / 3600.0
	if wind < 0.0:
		wind = atmosphere.wind_speed if atmosphere != null else 0.0
	var sun := 0.5
	if atmosphere != null and atmosphere.celestial_lights != null:
		sun = clampf(atmosphere.celestial_lights.sun_direction.y * 2.0, 0.0, 1.0) * atmosphere.cloud_sun_share
	var depth: float = store.snow_depth
	if snow > 0.0:
		store.snow_depth = minf(depth + snow * hours * SNOW_PER_WATER / 1000.0, DEEPEST_SNOW)
	else:
		var melted := minf(depth, (thaw * lerpf(0.6, 1.6, sun) + rain * 0.4) / 100.0 * hours)
		if melted > 0.0:
			store.snow_depth = depth - melted
			rain += melted * 1000.0 / SNOW_PER_WATER / maxf(hours, 1e-9)
	if rain > 0.0:
		store.wetness = minf(store.wetness + rain * hours / FILM_MM, 1.0)
		store.puddles = minf(store.puddles + rain * hours / PUDDLE_MM, 1.0)
	else:
		# In the sun with some wind a street is dry in a good quarter of an hour, its puddles in two hours
		var drying := lerpf(0.4, 1.6, sun) * (1.0 + wind / 6.0) * hours
		store.wetness = maxf(store.wetness - drying * 2.2, 0.0)
		store.puddles = maxf(store.puddles - drying * 0.35, 0.0)


func _publish() -> void:
	var map := _places[_shown]
	var here := _ecef()
	var turn := _turn()
	var there := not map.is_empty()
	RenderingServer.global_shader_parameter_set(&"ground_weather",
			Vector4(wetness, puddles, snow_depth, 1.0 if there else 0.0) if enabled else Vector4.ZERO)
	var places := Projection(Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO)
	var stores := places
	var nearest: Array[WeatherArea] = []
	if enabled and georeference != null:
		nearest = _nearest()
	for i in nearest.size():
		var a := nearest[i]
		places[i] = a.box_in_engine(georeference)
		stores[i] = Vector4(a.wetness, a.puddles, a.snow_depth, a.border() * (1.0 if a.is_round else -1.0))
	RenderingServer.global_shader_parameter_set(&"ground_weather_places", places)
	RenderingServer.global_shader_parameter_set(&"ground_weather_stores", stores)
	if not enabled or is_dry():
		return
	var to_earth := turn.inverse()
	RenderingServer.global_shader_parameter_set(&"ground_weather_earth", Projection(Transform3D(to_earth,
			Vector3(fposmod(here[0], Shaders.WRAP), fposmod(here[1], Shaders.WRAP), fposmod(here[2], Shaders.WRAP)))))
	if there:
		var scale := Basis.from_scale(Vector3(1.0 / Shaders.MAP_METRES, 1.0, 1.0 / Shaders.MAP_METRES))
		RenderingServer.global_shader_parameter_set(&"ground_weather_frame", Projection(
				Transform3D(scale, Vector3(0.5, 0.0, 0.5)) * _place_in_engine(map).affine_inverse()))
	var from := Vector3.ZERO
	var falls := _falls_here()
	if not falls.is_empty() and falls.type in [Precipitation.Type.RAIN, Precipitation.Type.HAIL]:
		# East-up-south axes at the camera, as the Atmosphere wants them
		var wind := deg_to_rad(falls.wind_direction)
		from = Vector3(sin(wind) * falls.wind_speed, 7.5, -cos(wind) * falls.wind_speed).normalized() * maxf(falls.intensity, 0.05)
	RenderingServer.global_shader_parameter_set(&"ground_weather_rain", Vector4(from.x, from.y, from.z, _time))


## A white or a dark ground lights the walls differently.
func _tell_bounced_light() -> void:
	var here := Vector3(wetness, puddles, snow_depth)
	if not _areas().is_empty():
		var lla := _lla()
		here = ground_at(lla[0], lla[1])
	var white := smoothstep(0.0, 0.03, here.z)
	if absf(white - _whiteness) < 0.2 and absf(here.x - _wet_told) < 0.35:
		return
	_whiteness = white
	_wet_told = here.x
	get_tree().call_group(&"bounced_light", &"refresh")


# --- Materials: what TileMaterials asks ----------------------------------------------------

func patches_materials() -> bool:
	return enabled


## Blended pictures (stains, graffiti) lie on another surface: snow hides them.
func material_key(m: BaseMaterial3D) -> String:
	var blended := m.transparency in [BaseMaterial3D.TRANSPARENCY_ALPHA, BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS]
	return "picture" if blended and m.albedo_texture != null \
			and not str(m.get_meta(&"surface_material", "")) in ["glass", "light", "water", "plastic_film"] else ""


func patch_material_code(code: String, key: String) -> String:
	return Shaders.with_weather(code, key == "picture")


func material_patched(m: BaseMaterial3D) -> void:
	var surface := str(m.get_meta(&"surface_material", ""))
	if m.backlight_enabled: # leaves, also where the tileset does not name them
		surface = "vegetation"
	var k: Array = KINDS.get(surface, KINDS[""])
	RenderingServer.material_set_param(m.get_rid(), &"ground_weather_kind", Vector4(k[0], k[1], k[2], k[3]))


# --- The map of what is under the open sky --------------------------------------------------

## The camera of the map sees the tiles only.
func _on_node_added(node: Node) -> void:
	if (node is MeshInstance3D or node is MultiMeshInstance3D) and (tileset == null or TileBuildings.is_part_of(tileset, node)):
		var visual := node as VisualInstance3D
		if visual.layers & 1:
			visual.layers |= Shaders.MAP_LAYER


func _make_camera() -> void:
	_viewport = SubViewport.new()
	_viewport.name = "FromAbove"
	_viewport.size = Vector2i(Shaders.MAP_SIZE, Shaders.MAP_SIZE)
	_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_viewport.positional_shadow_atlas_size = 0
	_viewport.gui_disable_input = true
	_viewport.debug_draw = Viewport.DEBUG_DRAW_UNSHADED # only its depth is used
	_viewport.set_meta(&"own_render_settings", true)
	_effect = MapEffect.new()
	_eye = Camera3D.new()
	_eye.compositor = Compositor.new()
	_eye.compositor.compositor_effects = [_effect]
	_eye.environment = Environment.new()
	_eye.projection = Camera3D.PROJECTION_ORTHOGONAL
	_eye.size = Shaders.MAP_METRES
	_eye.near = 1.0
	_eye.far = 2000.0
	_eye.cull_mask = Shaders.MAP_LAYER
	_viewport.add_child(_eye)
	add_child(_viewport)
	_eye.current = true


func _camera() -> Camera3D:
	if camera != null and is_instance_valid(camera) and camera.is_inside_tree():
		return camera
	return get_viewport().get_camera_3d()


func _update_map(delta: float) -> void:
	_since += delta
	if _drawing: # the picture ordered in the last frame is there
		_drawing = false
		_shown = 1 - _shown
		map_updates += 1
		RenderingServer.global_shader_parameter_set(&"ground_weather_map", _wrappers[_shown].get_rid())
	var raining := atmosphere != null and (atmosphere.precipitation != Precipitation.Type.NONE
			or _areas().any(func(a): return a.precipitation > Precipitation.Type.NONE))
	var eye := _camera()
	if not enabled or eye == null or not RenderingServer.render_loop_enabled or (is_dry() and not raining):
		return
	var tiles := int(tileset.get_frame_stats().get("tiles_rendered", 0)) if tileset != null and tileset.has_method(&"get_frame_stats") else 0
	_quiet = _quiet + delta if tiles == _tiles else 0.0
	if tiles != _tiles:
		_tiles = tiles
		_map_wanted = true
	var map := _places[_shown]
	var moved := INF if map.is_empty() else (_place_in_engine(map).affine_inverse() * eye.global_position * Vector3(1, 0.3, 1)).length()
	if moved > 40.0 or (_map_wanted and (_quiet > 0.5 or _since > 5.0)):
		_draw_map(eye.global_position)


## Takes the picture from above at the next occasion, though nothing seems to have changed.
func refresh() -> void:
	_map_wanted = true
	_since = 1e9


func _draw_map(at: Vector3) -> void:
	_map_wanted = false
	_since = 0.0
	_drawing = true
	var next := 1 - _shown
	var here := _ecef()
	var to_earth := _turn().inverse()
	var offset := to_earth * at
	_places[next] = {"ecef": PackedFloat64Array([here[0] + offset.x, here[1] + offset.y, here[2] + offset.z]), "axes": to_earth}
	const ABOVE := 1000.0
	_eye.global_transform = Transform3D(Basis(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP), at + Vector3.UP * ABOVE)
	RenderingServer.call_on_render_thread(_effect.set_target.bind(_textures[next], ABOVE))
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


## The middle and the axes of a map in the engine now.
func _place_in_engine(map: Dictionary) -> Transform3D:
	var here := _ecef()
	var turn := _turn()
	var e: PackedFloat64Array = map.ecef
	return Transform3D((turn * (map.axes as Basis)).orthonormalized(), turn * Vector3(e[0] - here[0], e[1] - here[1], e[2] - here[2]))


func _ecef() -> PackedFloat64Array:
	if georeference == null:
		return PackedFloat64Array([0.0, 0.0, 0.0])
	return PackedFloat64Array([georeference.get(&"ecefX"), georeference.get(&"ecefY"), georeference.get(&"ecefZ")])


func _lla() -> PackedFloat64Array:
	var e := _ecef()
	return GeoViewCamera.ecef_to_lla(e[0], e[1], e[2])


## What falls where the engine's origin is (the camera).
func _falls_here() -> Dictionary:
	if atmosphere == null:
		return {}
	if georeference == null:
		return atmosphere.precipitation_at(0.0, 0.0, 0.0)
	var lla := _lla()
	return atmosphere.precipitation_at(lla[0], lla[1], lla[2])


func _turn() -> Basis:
	return georeference.get_tx_ecef_to_engine().basis.orthonormalized() if georeference != null else Basis.IDENTITY


# --- Render thread ------------------------------------------------------------------------

func _create_gpu_resources() -> void:
	var f := RDTextureFormat.new()
	f.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
	f.width = Shaders.MAP_SIZE
	f.height = Shaders.MAP_SIZE
	f.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
			| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	for i in 2:
		_textures.append(_rd.texture_create(f, RDTextureView.new()))
		_rd.texture_clear(_textures[i], Color(Shaders.NOTHING, 0, 0, 0), 0, 1, 0, 1)
		var wrapper := Texture2DRD.new()
		wrapper.texture_rd_rid = _textures[i]
		_wrappers.append(wrapper)


func _free_gpu_resources() -> void:
	for wrapper in _wrappers:
		wrapper.texture_rd_rid = RID()
	for texture in _textures:
		_rd.free_rid(texture)
	_textures.clear()
