class_name VolumetricClouds
extends Node
## Volumetric cloud layer around the globe, lit by the Atmosphere (sun, moon, sky) and
## hazed like the terrain. Add it next to the Atmosphere node; it puts a
## VolumetricCloudsEffect (and its composite half) on the same WorldEnvironment compositor, after
## the aerial perspective.
##
## The cloud shape and march follow SunshineClouds2 (MIT, see LICENSE_SunshineClouds2.txt);
## the layer is a spherical shell and the noise lives in Earth-fixed space (ECEF), so the
## clouds stay in place while the floating origin moves and drift with the wind in
## simulated time (CelestialClock).
##
## Layers: the Layer settings below are the main layer (cloud_type: cumulus by default); extra_layers add up to
## two more volumetric layers (CloudLayer: cumulus, stratocumulus, stratus) and a cirrus sheet. Layers should not
## overlap in height. Places with a weather of their own (Atmosphere.areas) bring up to three layers each, and veils: the
## curtain of rain or snow below them, haze and fog. Those of the nearest areas are drawn. Each layer samples the noise at its own offset, so layers do not repeat each other.

@export var atmosphere: Atmosphere
@export var georeference: CesiumGeoreference
@export var clock: CelestialClock

@export_group("Layer")
## Type of the main layer (CloudLayer.Type: cumulus, stratocumulus, stratus; cirrus draws it as a sheet at the floor).
@export var cloud_type := CloudLayer.Type.CUMULUS
## Height above the ellipsoid of the cloud base and top (m).
@export var cloud_floor := 1500.0
@export var cloud_ceiling := 6000.0
## Cloud coverage (SunshineClouds2's scale: ~0.7 scattered, ~0.85 broken, 1 overcast).
@export_range(0.0, 1.0) var coverage := 0.82
## Multiplier of the cloud density.
@export_range(0.0, 4.0) var density := 1.0
## Extinction coefficient of the densest cloud (1/m): ~0.02-0.1 for cumulus.
@export var extinction := 0.04
## Exponent on the density (higher = softer edges, crisper cores).
@export_range(0.25, 3.0) var sharpness := 1.0
## Wind at the clouds (m/s) towards east (x) and north (y), in simulated time.
@export var wind := Vector2(8.0, 2.0)

@export_group("More layers")
## Layers above or below the main one: up to MAX_LAYERS volumetric layers in all and one cirrus sheet.
@export var extra_layers: Array[CloudLayer] = []
## Opacity of the densest part of a cirrus sheet.
@export_range(0.0, 1.0) var cirrus_opacity := 0.55
## Size of the cirrus streaks (m).
@export var cirrus_scale := 40000.0

@export_group("Shape")
## Sizes of the noise tiles (m), after SunshineClouds2's defaults scaled to a 4.5 km layer.
@export var extra_large_scale := 320000.0
@export var large_scale := 60000.0
@export var medium_scale := 12000.0
@export var small_scale := 3500.0
@export_range(0.0, 3.0) var detail_power := 1.075

@export_group("Lighting")
## Forward-scattering of the phase function (silver lining).
@export_range(0.0, 0.95) var anisotropy := 0.6
## Dark edges facing the light ("powder" effect): 0 off, 1 full.
@export_range(0.0, 1.0) var powder := 0.5
## Strength of the sky's ambient light on the clouds.
@export_range(0.0, 4.0) var ambient_strength := 1.0
## Length of the shadow rays towards the sun and moon (m) and their sample count.
@export var shadow_ray_length := 4000.0
@export_range(2, 32) var shadow_steps := 6

@export_group("Shadows")
## Cloud shadows on the ground, entities and fog (darkens the sunlit part of each surface; 0 = off, 1 = full).
@export_range(0.0, 1.0) var shadow_strength := 0.9
## Side of the square around the camera the shadows cover (m), and the shadow map's resolution (texels).
@export var shadow_extent := 40000.0
@export_range(128, 2048) var shadow_map_size := 512

@export_group("Quality")
## Cloud buffer resolution: 1 full, 2 half, 4 quarter.
@export_range(1, 4) var resolution_divider := 2
@export var min_step := 120.0
@export var max_step := 400.0
@export var max_steps := 160
## Clouds further than this (m) are not drawn.
@export var max_distance := 150000.0
## Step growth with distance: step *= 1 + distance / step_growth_distance.
@export var step_growth_distance := 20000.0
## Temporal accumulation (0 = off, 0.9 = smooth but slower to react).
@export_range(0.0, 0.95) var accumulation := 0.8

## Volumetric layers of the scene drawn at most (the main layer included), and of an area.
const MAX_LAYERS := 3
## Layers and veils drawn at most, with those of the areas, and areas that push the scene's clouds aside (as in PARAMS).
const MAX_DRAWN := 10
const MAX_HOLES := 4
## Type of a veil in the shaders (after CloudLayer.Type).
const VEIL := 4
## Extinction of the densest cloud of each type (1/m), for extra layers (the main layer uses `extinction`).
const TYPE_EXTINCTION := [0.04, 0.03, 0.02, 0.0]
## Noise scales of each type relative to the Shape settings: large, medium, small, coverage map.
const TYPE_SCALES := [Vector4(1.0, 1.0, 1.0, 1.0), Vector4(0.45, 0.6, 0.8, 0.6), Vector4(1.5, 1.0, 1.0, 0.8),
		Vector4(1.0, 1.0, 1.0, 1.0)]

## Floats of the parameters after the four camera matrices (CloudParams in cloud_shaders.gd).
const LAYER_OFFSET := 44
const LAYER_FLOATS := 32
const HOLES_OFFSET := LAYER_OFFSET + MAX_DRAWN * LAYER_FLOATS
const TAIL_FLOATS := HOLES_OFFSET + MAX_HOLES * 8

const CloudShaders := preload("cloud_shaders.gd")

var _effect: VolumetricCloudsEffect
var _composite_effect: VolumetricCloudsEffect
var _noise := {}            # name -> Texture
var _noise_ready := false
var _anchor_ecef := PackedFloat64Array()
var _anchor_east := Vector3.ZERO  # ECEF unit vectors at the anchor
var _anchor_north := Vector3.ZERO
var _start_jd := 0.0
# Cloud shadow map (render thread resources)
var _rd: RenderingDevice
var _shadow_map := RID()
var _shadow_size := 0
var _shadow_params := RID()
var _shadow_shader := RID()
var _shadow_pipeline := RID()
var _shadow_repeat := RID()
var _shadow_clamp := RID()
var _shadow_failed := false
var _shadow_frame := 0
var _shadow_reading := false
var _sun_share_known := false
var _sun_here := -1.0 # the clouds' transmittance of the sunlight at the camera, as last read
var _shadow_centre_ecef := PackedFloat64Array()  # where the shadow map's square is (ECEF), moved in whole texels


func _ready() -> void:
	process_priority = 120 # after Atmosphere (110): uses its exposure and light directions
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	if clock == null:
		clock = get_tree().get_first_node_in_group(&"celestial_clock") as CelestialClock
	if georeference == null and atmosphere != null and atmosphere.celestial_lights != null:
		georeference = atmosphere.celestial_lights.georeference
	if atmosphere == null or georeference == null:
		push_warning("VolumetricClouds: needs an Atmosphere and a CesiumGeoreference, clouds disabled")
		return
	if RenderingServer.get_rendering_device() == null:
		return
	_build_noise()
	_install_effect.call_deferred()


func _exit_tree() -> void:
	if _rd != null:
		RenderingServer.call_on_render_thread(_free_shadow_resources)
	if atmosphere != null:
		atmosphere.cloud_sun_share = 1.0
		atmosphere.cloud_sun_nearness = 0.0
	if _effect != null:
		_effect.active = false
		if atmosphere != null and atmosphere.world_environment != null and atmosphere.world_environment.compositor != null:
			var compositor := atmosphere.world_environment.compositor
			var effects := compositor.compositor_effects
			effects.erase(_effect)
			effects.erase(_composite_effect)
			compositor.compositor_effects = effects


## Discards the temporal history (call after a camera jump).
func reset_history() -> void:
	if _effect != null:
		_effect.reset_history = true


## Where and when the clouds' pattern starts: ECEF of its anchor and the Julian date. Two scenes with the same start, clock
## and settings show the same clouds. Empty until the first frame with a sky.
func get_pattern_start() -> PackedFloat64Array:
	return _anchor_ecef + PackedFloat64Array([_start_jd]) if not _anchor_ecef.is_empty() else PackedFloat64Array()


func set_pattern_start(start: PackedFloat64Array) -> void:
	if start.size() != 4 or start == get_pattern_start():
		return
	_set_anchor(start.slice(0, 3))
	_start_jd = start[3]
	reset_history()


func _install_effect() -> void:
	var environment := atmosphere.world_environment
	if environment == null:
		return
	if environment.compositor == null:
		environment.compositor = Compositor.new()
	_effect = VolumetricCloudsEffect.new()
	var effects := environment.compositor.compositor_effects
	# Right after the aerial perspective: the scene behind is hazed, the clouds haze themselves
	var index := effects.find(atmosphere.get_aerial_perspective_effect())
	effects.insert(index + 1 if index >= 0 else effects.size(), _effect)
	_composite_effect = _effect.make_composite()
	effects.insert(effects.find(_effect) + 1, _composite_effect)
	environment.compositor.compositor_effects = effects


# --- Noise (regenerated with FastNoiseLite from SunshineClouds2's noise settings) -------

func _build_noise() -> void:
	_noise[&"large"] = _noise_3d(FastNoiseLite.TYPE_CELLULAR, 2, 0.0382, true, 0.487)
	_noise[&"medium"] = _noise_3d(FastNoiseLite.TYPE_CELLULAR, 1, 0.0306, false, 0.2)
	_noise[&"small"] = _noise_3d(FastNoiseLite.TYPE_CELLULAR, 2, 0.0727, false, 0.2)
	var xl_noise := FastNoiseLite.new()
	xl_noise.frequency = 0.0039
	var xl := NoiseTexture2D.new()
	xl.width = 1024
	xl.height = 1024
	xl.seamless = true
	xl.seamless_blend_skirt = 0.3
	xl.normalize = true
	xl.noise = xl_noise
	_noise[&"xl"] = xl
	# Height profile (0 = cloud base, 1 = top): r large-shape weight, g small-noise weight,
	# b coverage-map weight. SunshineClouds2's HeightGradient.tres.
	var gradient := Gradient.new()
	gradient.interpolation_mode = Gradient.GRADIENT_INTERPOLATE_CUBIC
	gradient.offsets = PackedFloat32Array([0.0, 0.0707071, 0.179293, 0.560472, 0.876033, 1.0])
	gradient.colors = PackedColorArray([Color(0, 0.278431, 1, 0), Color(1, 0.847059, 1, 0.478431),
			Color(0.93, 1, 1, 0.917647), Color(0.866667, 1, 0.894118, 1), Color(0.8, 0.898039, 0.560784, 1),
			Color(0, 0.92549, 0.345098, 1)])
	var height := GradientTexture1D.new()
	height.gradient = gradient
	height.use_hdr = true
	_noise[&"height"] = height


func _noise_3d(type: int, noise_seed: int, frequency: float, invert: bool, skirt: float) -> NoiseTexture3D:
	var noise := FastNoiseLite.new()
	noise.noise_type = type
	noise.seed = noise_seed
	noise.frequency = frequency
	var texture := NoiseTexture3D.new()
	texture.width = 128
	texture.height = 128
	texture.depth = 128
	texture.seamless = true
	texture.seamless_blend_skirt = skirt
	texture.invert = invert
	texture.normalize = true
	texture.noise = noise
	return texture


## RenderingDevice RID of a texture, or an invalid RID while it is still being generated.
static func _rd_texture(texture: Texture) -> RID:
	if texture == null or not texture.get_rid().is_valid():
		return RID()
	if texture is NoiseTexture3D and (texture as NoiseTexture3D).get_data().is_empty():
		return RID()
	if texture is NoiseTexture2D and (texture as NoiseTexture2D).get_image() == null:
		return RID()
	return RenderingServer.texture_get_rd_texture(texture.get_rid())


# --- Per frame --------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _effect == null or not atmosphere.is_active():
		return
	var gpu := atmosphere.get_gpu_resources()
	if gpu.is_empty():
		return
	if not _noise_ready:
		var rids := {}
		for key in _noise:
			var rid := _rd_texture(_noise[key])
			if not rid.is_valid():
				return
			rids[key] = rid
		_effect.noise_large = rids[&"large"]
		_effect.noise_medium = rids[&"medium"]
		_effect.noise_small = rids[&"small"]
		_effect.noise_xl = rids[&"xl"]
		_effect.height_gradient = rids[&"height"]
		_noise_ready = true
	_effect.atmosphere_params = gpu[&"params"]
	_effect.lut_sampler = gpu[&"sampler"]
	_effect.transmittance_lut = gpu[&"transmittance"]
	_effect.multiscattering_lut = gpu[&"multiscattering"]
	_effect.sky_view_lut = gpu[&"sky_view"]
	_effect.sky_view_moon_lut = gpu[&"sky_view_moon"]

	# Georeference origin in ECEF (double precision) and the engine -> ECEF rotation
	var origin := PackedFloat64Array([georeference.get_ecef_x(), georeference.get_ecef_y(), georeference.get_ecef_z()])
	var ecef_to_engine: Basis = georeference.get_ecef_to_engine_basis()
	var engine_to_ecef := ecef_to_engine.transposed()
	if _anchor_ecef.is_empty():
		_set_anchor(origin)
		_start_jd = clock.get_julian_date() if clock != null else 0.0
	var seconds := (clock.get_julian_date() - _start_jd) * 86400.0 if clock != null else Time.get_ticks_msec() * 0.001
	var wind_ecef := _anchor_east * wind.x + _anchor_north * wind.y
	# Noise space position of the engine origin: ECEF minus the wind's travel, wrapped per tile
	var shifted := PackedFloat64Array([
		origin[0] - wind_ecef.x * seconds, origin[1] - wind_ecef.y * seconds, origin[2] - wind_ecef.z * seconds])
	var from_anchor := Vector3(shifted[0] - _anchor_ecef[0], shifted[1] - _anchor_ecef[1], shifted[2] - _anchor_ecef[2])

	var east_north := Vector2(from_anchor.dot(_anchor_east), from_anchor.dot(_anchor_north))
	var layers := active_layers()
	var cirrus: Dictionary = {}
	var volumes: Array[Dictionary] = []
	for l in layers:
		if l.type == CloudLayer.Type.CIRRUS:
			if cirrus.is_empty():
				cirrus = l
		elif volumes.size() < MAX_LAYERS:
			volumes.append(l)
	var holes := _add_areas(volumes)

	var tail := PackedFloat32Array()
	tail.resize(TAIL_FLOATS)
	_put(tail, 0, ecef_to_engine * _anchor_east, 0.0)
	_put(tail, 4, ecef_to_engine * _anchor_north, 0.0)
	var radius := atmosphere.bottom_radius_km * 1000.0
	_put(tail, 8, Vector3(radius, georeference.altitude, float(volumes.size())), 1.0 / maxf(step_growth_distance, 1.0))
	_put(tail, 12, Vector3(min_step, max_step, float(max_steps)), max_distance)
	_put(tail, 16, Vector3(shadow_ray_length, float(shadow_steps), anisotropy), powder)
	var lights := atmosphere.celestial_lights
	_put(tail, 20, lights.sun_direction, 0.0) # w: frame index, set by the effect
	_put(tail, 24, lights.moon_direction, atmosphere.moon_illuminance_ratio)
	var glow := atmosphere.ground_glow_luminance / atmosphere.sun_illuminance_lux
	_put(tail, 28, Vector3(atmosphere.get_luminance_scale(), 0.0, glow), ambient_strength)
	# 32..35: sizes, set by the effect
	if not cirrus.is_empty():
		var s := cirrus_scale
		_put(tail, 36, Vector3(cirrus.base, cirrus.coverage, cirrus_opacity * minf(cirrus.density, 1.0)), s)
		_put(tail, 40, Vector3(fposmod(east_north.x + 31337.0, s * 10.0), fposmod(east_north.y + 7331.0, s * 10.0), 0.0), 0.0)
	tail[42] = float(holes.size())
	for i in holes.size():
		_put_area(tail, HOLES_OFFSET + i * 8, holes[i])
	for i in volumes.size():
		var l: Dictionary = volumes[i]
		if l.has("area"):
			_put_area(tail, LAYER_OFFSET + i * LAYER_FLOATS + 24, l.area)
		if l.type == VEIL:
			var veil_at := LAYER_OFFSET + i * LAYER_FLOATS
			_put(tail, veil_at, Vector3(l.base, maxf(l.top, l.base + 10.0), 1.0), 1.0)
			_put(tail, veil_at + 4, Vector3(float(VEIL), l.extinction, l.sky), l.uneven)
			_put(tail, veil_at + 20, Vector3(fposmod(east_north.x, SHOWER_SIZE * 100.0), fposmod(east_north.y, SHOWER_SIZE * 100.0), SHOWER_SIZE), 0.0)
			continue
		var scales: Vector4 = TYPE_SCALES[l.type]
		# Each layer samples the noise somewhere else
		var n: float = l.get("pattern", i)
		var shift := PackedFloat64Array([shifted[0] + n * 7919.0, shifted[1] + n * 15485.0, shifted[2] + n * 3571.0])
		var at := LAYER_OFFSET + i * LAYER_FLOATS
		_put(tail, at, Vector3(l.base, maxf(l.top, l.base + 10.0), l.coverage), l.density)
		_put(tail, at + 4, Vector3(float(l.type), l.extinction, l.sharpness), detail_power)
		var sl := large_scale * scales.x
		var sm := medium_scale * scales.y
		var ss := small_scale * scales.z
		var sx := extra_large_scale * scales.w
		_put(tail, at + 8, _wrapped(shift, sl), sl)
		_put(tail, at + 12, _wrapped(shift, sm), sm)
		_put(tail, at + 16, _wrapped(shift, ss), ss)
		# 2D coverage map in the anchor's tangent plane (distortion negligible over a few 100 km)
		_put(tail, at + 20, Vector3(fposmod(east_north.x + n * 52361.0, sx), fposmod(east_north.y + n * 18913.0, sx), sx), 0.0)
	_effect.parameter_tail = tail
	_update_shadows(tail, engine_to_ecef, volumes)
	_update_sun_share(delta)
	_effect.engine_to_ecef = engine_to_ecef
	_effect.origin_ecef = origin
	_effect.resolution_divider = resolution_divider
	_effect.accumulation = accumulation
	_effect.active = true


# --- Areas with a weather of their own -----------------------------------------------------

## Size (m) of the pattern of showers in a curtain of rain.
const SHOWER_SIZE := 45000.0


## Adds the layers and veils of the areas in view, nearest first, as far as there is room. Returns the areas that push the
## scene's clouds aside.
func _add_areas(volumes: Array[Dictionary]) -> Array[WeatherArea]:
	var near: Array[Array] = []
	for area in atmosphere.areas:
		var far := area.centre_in_engine(georeference).length() - maxf(area.half_size.x, area.half_size.y)
		if far < max_distance:
			near.append([far, area])
	near.sort_custom(func(a, b): return a[0] < b[0])
	var holes: Array[WeatherArea] = []
	for pair in near:
		var area: WeatherArea = pair[1]
		var own := area_layers(area)
		if volumes.size() + own.size() > MAX_DRAWN or (area.own_clouds and holes.size() == MAX_HOLES):
			continue
		volumes.append_array(own)
		if area.own_clouds:
			holes.append(area)
	return holes


## The layers and veils of an area, as in active_layers().
func area_layers(area: WeatherArea) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if area.own_clouds:
		for l in area.clouds:
			if l != null and l.coverage > 0.0 and l.density > 0.0 and l.type != CloudLayer.Type.CIRRUS and out.size() < MAX_LAYERS:
				# Its pattern goes with the place, whichever areas there are
				var pattern := float(absi(hash([snappedf(area.latitude, 0.001), snappedf(area.longitude, 0.001), out.size()])) % 1000)
				out.append({"type": l.type, "base": l.base, "top": l.top, "coverage": l.coverage, "density": l.density,
						"extinction": TYPE_EXTINCTION[l.type], "sharpness": sharpness, "pattern": pattern, "area": area})
	var falls := rain_extinction(area.precipitation, area.precipitation_intensity)
	var hazy := 3.912 / area.visibility if area.visibility > 0.0 else 0.0
	if maxf(falls, hazy) > 0.0:
		# Below the clouds less of the sky's light arrives
		out.append({"type": VEIL, "base": -500.0, "top": area.rain_top, "extinction": maxf(falls, hazy),
				"sky": 0.4 if falls > 0.0 else 1.0, "uneven": 0.7 if falls > hazy * 0.5 else 0.0, "area": area})
	if area.fog_visibility > 0.0 and area.fog_top > area.fog_base:
		out.append({"type": VEIL, "base": area.fog_base, "top": area.fog_top, "extinction": 3.912 / area.fog_visibility,
				"sky": 1.0, "uneven": 0.0, "area": area})
	return out


## Extinction (1/m) of falling rain, hail or snow, from how much falls: rain after Carbonneau (1.076 R^0.67 dB/km), wet
## snow after Gebhart (3.79 S^0.72 dB/km).
static func rain_extinction(type: int, intensity: float) -> float:
	var mm_h := intensity * GroundWeather.HEAVY_MM_H
	match type:
		Precipitation.Type.RAIN, Precipitation.Type.HAIL: return 1.076 * pow(mm_h, 0.67) / 4343.0
		Precipitation.Type.SNOW: return 3.79 * pow(mm_h, 0.72) / 4343.0
	return 0.0


func _put_area(out: PackedFloat32Array, at: int, area: WeatherArea) -> void:
	var box := area.box_in_engine(georeference)
	_put(out, at, Vector3(box.x, box.y, box.z), box.w)
	_put(out, at + 4, Vector3(area.border(), 1.0 if area.is_round else 0.0, 0.0), 0.0)


# --- Cloud shadows ------------------------------------------------------------------------

## Renders the shadow map for this frame (render thread) and hands it to the aerial perspective, which darkens the
## sunlit part of every surface under a cloud.
func _update_shadows(tail: PackedFloat32Array, engine_to_ecef: Basis, volumes: Array[Dictionary]) -> void:
	var ap := atmosphere.get_aerial_perspective_effect()
	var sun := atmosphere.celestial_lights.sun_direction
	if ap == null:
		return
	# What can shade the square around the camera
	var shading := volumes.filter(func(l): return l.type != VEIL and (not l.has("area")
			or l.area.centre_in_engine(georeference).length() < maxf(l.area.half_size.x, l.area.half_size.y) + shadow_extent * 1.5))
	if shadow_strength <= 0.0 or shading.is_empty() or sun.y < 0.02 or _shadow_failed:
		ap.cloud_shadow_strength = 0.0
		atmosphere.cloud_sun_transmittance = 1.0
		_sun_here = 1.0
		return
	var lowest := INF
	for l in shading:
		lowest = minf(lowest, l.base)
	# The square on the plane of the lowest base, around the point the sun shines through onto the ground below the
	# camera (ground taken at the ellipsoid)
	var floor_y: float = lowest - georeference.altitude
	var cam := get_viewport().get_camera_3d()
	var cam_pos := cam.global_position if cam != null else Vector3.ZERO
	var ground_y: float = -georeference.altitude
	var centre := Vector3(cam_pos.x, floor_y, cam_pos.z) + Vector3(sun.x, 0.0, sun.z) * ((floor_y - ground_y) / sun.y)
	var size := shadow_map_size
	# The square moves over the ground in whole texels from where it was (kept in ECEF: the engine origin follows the
	# camera): sliding with the camera, the texels would resample the clouds somewhere else every frame and the shadow
	# edges would crawl
	var o := PackedFloat64Array([georeference.get_ecef_x(), georeference.get_ecef_y(), georeference.get_ecef_z()])
	if _shadow_centre_ecef.size() == 3:
		var prev := engine_to_ecef.inverse() * Vector3(_shadow_centre_ecef[0] - o[0], _shadow_centre_ecef[1] - o[1],
				_shadow_centre_ecef[2] - o[2])
		var d := centre - prev
		var texel := shadow_extent / size
		centre = prev + Vector3(roundf(d.x / texel) * texel, d.y, roundf(d.z / texel) * texel)
	var c_ecef := engine_to_ecef * centre
	_shadow_centre_ecef = PackedFloat64Array([o[0] + c_ecef.x, o[1] + c_ecef.y, o[2] + c_ecef.z])
	var frame := Transform3D(Basis.IDENTITY, centre)
	var data := PackedFloat32Array()
	VolumetricCloudsEffect._append_projection(data, Projection.IDENTITY)
	VolumetricCloudsEffect._append_projection(data, Projection(frame))
	VolumetricCloudsEffect._append_projection(data, Projection.IDENTITY)
	VolumetricCloudsEffect._append_projection(data, Projection(Transform3D(engine_to_ecef, Vector3.ZERO)))
	var shadow_tail := tail.duplicate()
	shadow_tail[32] = float(size)
	shadow_tail[33] = shadow_extent
	data.append_array(shadow_tail)
	var noise := [_effect.noise_large, _effect.noise_medium, _effect.noise_small, _effect.noise_xl, _effect.height_gradient]
	_shadow_frame += 1
	var read := _shadow_frame % 20 == 0 and not _shadow_reading
	if read:
		_shadow_reading = true
		# The camera's texel: where the sun's ray through the camera crosses the plane (below the plane only)
		var uv := Vector2(0.5, 0.5)
		if cam_pos.y < floor_y:
			var q := cam_pos + sun * ((floor_y - cam_pos.y) / sun.y)
			uv = Vector2((q.x - centre.x) / shadow_extent + 0.5, (q.z - centre.z) / shadow_extent + 0.5)
		RenderingServer.call_on_render_thread(_render_shadow.bind(data.to_byte_array(), noise, size, uv if cam_pos.y < floor_y else Vector2(-1, -1)))
	else:
		RenderingServer.call_on_render_thread(_render_shadow.bind(data.to_byte_array(), noise, size, Vector2(-2, -2)))
	ap.cloud_shadow_map = _shadow_map
	ap.cloud_shadow_sampler = _shadow_clamp
	ap.cloud_shadow_frame = PackedFloat32Array([centre.x, centre.y, centre.z, shadow_extent,
			1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0])
	ap.cloud_shadow_strength = shadow_strength if _shadow_map.is_valid() else 0.0


## Near the ground the sun light itself takes the shadow of the clouds over the camera (see Atmosphere.cloud_sun_share).
func _update_sun_share(delta: float) -> void:
	var near := 1.0
	var cam := get_viewport().get_camera_3d()
	if cam != null and &"terrain_height" in cam and &"height" in cam and not is_nan(cam.get(&"terrain_height")):
		near = 1.0 - smoothstep(150.0, 600.0, float(cam.get(&"height")) - float(cam.get(&"terrain_height")))
	var share := 1.0 - (1.0 - _sun_here) * shadow_strength * near if _sun_here >= 0.0 else 1.0
	# The first reading at once, then softly
	atmosphere.cloud_sun_share = share if not _sun_share_known else lerpf(atmosphere.cloud_sun_share, share, 1.0 - exp(-delta * 2.0))
	atmosphere.cloud_sun_nearness = near
	_sun_share_known = _sun_here >= 0.0


func _render_shadow(params: PackedByteArray, noise: Array, size: int, read_uv: Vector2) -> void:
	if _rd == null:
		_rd = RenderingServer.get_rendering_device()
	if _rd == null or _shadow_failed:
		return
	if not _shadow_pipeline.is_valid():
		var source := RDShaderSource.new()
		source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		source.source_compute = CloudShaders.SHADOW
		var spirv := _rd.shader_compile_spirv_from_source(source)
		if spirv.compile_error_compute != "":
			push_error("VolumetricClouds: shadow shader failed to compile:\n" + spirv.compile_error_compute)
			_shadow_failed = true
			return
		_shadow_shader = _rd.shader_create_from_spirv(spirv, "clouds_shadow")
		_shadow_pipeline = _rd.compute_pipeline_create(_shadow_shader)
		_shadow_params = _rd.storage_buffer_create(VolumetricCloudsEffect.PARAMS_FLOATS * 4)
		var s := RDSamplerState.new()
		s.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		s.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		s.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		s.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
		_shadow_clamp = _rd.sampler_create(s)
		s.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		s.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		s.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		_shadow_repeat = _rd.sampler_create(s)
	if not _shadow_map.is_valid() or _shadow_size != size:
		if _shadow_map.is_valid():
			_rd.free_rid(_shadow_map)
		var f := RDTextureFormat.new()
		f.width = size
		f.height = size
		f.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
		f.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
				| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		_shadow_map = _rd.texture_create(f, RDTextureView.new())
		_shadow_size = size
	_rd.buffer_update(_shadow_params, 0, params.size(), params)
	var uniforms: Array[RDUniform] = [
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_IMAGE, 1, [_shadow_map]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 5, [_shadow_params]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 6, [_shadow_repeat, noise[0]]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 7, [_shadow_repeat, noise[1]]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 8, [_shadow_repeat, noise[2]]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 9, [_shadow_repeat, noise[3]]),
		VolumetricCloudsEffect._u(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 10, [_shadow_clamp, noise[4]]),
	]
	var uniform_set := UniformSetCacheRD.get_cache(_shadow_shader, 0, uniforms)
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _shadow_pipeline)
	_rd.compute_list_bind_uniform_set(list, uniform_set, 0)
	_rd.compute_list_dispatch(list, ceili(size / 8.0), ceili(size / 8.0), 1)
	_rd.compute_list_end()
	if read_uv.x > -1.5:
		_rd.texture_get_data_async(_shadow_map, 0, _on_shadow_data.bind(size, read_uv))


## The clouds' transmittance of the sunlight at the camera, for the exposure.
func _on_shadow_data(data: PackedByteArray, size: int, uv: Vector2) -> void:
	_shadow_reading = false
	if uv.x < 0.0 or uv.y < 0.0 or uv.x >= 1.0 or uv.y >= 1.0 or data.size() < size * size * 2:
		atmosphere.cloud_sun_transmittance = 1.0
		_sun_here = 1.0
		return
	# At the camera, between four texels like the shader
	var at := uv * size - Vector2(0.5, 0.5)
	var from := Vector2i(at.floor())
	var here := 0.0
	for i in 4:
		var t := (from + Vector2i(i & 1, i >> 1)).clampi(0, size - 1)
		var w := Vector2.ONE - (at - Vector2(from + Vector2i(i & 1, i >> 1))).abs()
		here += data.decode_half((t.y * size + t.x) * 2) * w.x * w.y
	_sun_here = clampf(here, 0.0, 1.0)
	# Average over ~5 km around the camera's texel: the light of the scene, so the exposure does not pump with
	# every cloud shadow the camera crosses
	var cx := int(uv.x * size)
	var cy := int(uv.y * size)
	var r := maxi(int(2500.0 / shadow_extent * size), 1)
	var stride := maxi(r / 8, 1)
	var total := 0.0
	var n := 0
	for y in range(maxi(cy - r, 0), mini(cy + r + 1, size), stride):
		for x in range(maxi(cx - r, 0), mini(cx + r + 1, size), stride):
			total += data.decode_half((y * size + x) * 2)
			n += 1
	atmosphere.cloud_sun_transmittance = clampf(total / maxf(n, 1), 0.0, 1.0)


func _free_shadow_resources() -> void:
	for rid in [_shadow_map, _shadow_params, _shadow_pipeline, _shadow_shader, _shadow_repeat, _shadow_clamp]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_shadow_map = RID()


## The layers drawn, main layer first: dictionaries with type, base, top, coverage, density, extinction (1/m),
## sharpness.
func active_layers() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if coverage > 0.0 and density > 0.0:
		out.append({"type": cloud_type, "base": cloud_floor, "top": cloud_ceiling, "coverage": coverage,
				"density": density, "extinction": extinction, "sharpness": sharpness})
	for l in extra_layers:
		if l == null or l.coverage <= 0.0 or l.density <= 0.0:
			continue
		out.append({"type": l.type, "base": l.base, "top": l.top, "coverage": l.coverage, "density": l.density,
				"extinction": TYPE_EXTINCTION[l.type], "sharpness": sharpness})
	return out


func _set_anchor(origin: PackedFloat64Array) -> void:
	_anchor_ecef = origin
	var lla := GeoViewCamera.ecef_to_lla(origin[0], origin[1], origin[2])
	var lat := deg_to_rad(lla[0])
	var lon := deg_to_rad(lla[1])
	_anchor_east = Vector3(-sin(lon), cos(lon), 0.0)
	_anchor_north = Vector3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat))


static func _wrapped(p: PackedFloat64Array, tile: float) -> Vector3:
	return Vector3(fposmod(p[0], tile), fposmod(p[1], tile), fposmod(p[2], tile))


static func _put(out: PackedFloat32Array, at: int, v: Vector3, w: float) -> void:
	out[at] = v.x
	out[at + 1] = v.y
	out[at + 2] = v.z
	out[at + 3] = w
