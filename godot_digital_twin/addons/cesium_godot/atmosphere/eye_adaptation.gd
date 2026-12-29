class_name EyeAdaptation
extends Node
## Lets a camera adapt to where it looks, like an eye or a photographer: the Atmosphere exposes for ground in the full
## sun, which leaves a narrow street in the shade almost black. By day the image is brightened up to max_gain when
## most of it is dark; images that already are bright stay as they are, and so does the night, which the Atmosphere
## exposes itself. Clouds over a street count no more than blue sky: it is the street that has to be seen.
##
## EyeMeter measures the image; the camera's automatic exposure, which works on the finished image, does the rest. What is rendered (and what the sensors
## read) does not change. A camera with attributes of its own is left alone.

@export var atmosphere: Atmosphere
@export var camera: Camera3D:
	set(value):
		if camera != value and camera != null and is_instance_valid(camera) and camera.attributes == _attributes:
			camera.attributes = null
		camera = value
@export var enabled := true
## Most that a dark image is brightened (2 = one stop).
@export_range(1.0, 8.0) var max_gain := 3.5
## Mean luminance of the image (display units before tonemapping) from which nothing is brightened.
@export_range(0.05, 1.0) var bright_enough := 0.20
## How fast it follows (1/s).
@export_range(0.1, 20.0) var speed := 1.5
## By night, below this elevation of the sun (degrees), there is no gain; it fades in over the next 8 degrees.
@export var night_elevation := -4.0
## In images with ground, the sky counts at most this bright (display units); about what blue sky has.
@export_range(0.01, 1.0) var sky_cap := 0.1

## A level measured somewhere else (get_level() of another computer that shows the same scene): the image is exposed for
## it, whatever it shows itself. Negative: this image is measured.
var fixed_level := -1.0

var _attributes := CameraAttributesPractical.new()
var _last_usec := 0
var _meter: EyeMeter
var _compositor: Compositor
var _level := -1.0 # the mean luminance the image is exposed for now


func _ready() -> void:
	add_to_group(&"eye_adaptation")
	process_priority = 115 # after Atmosphere (110)
	if atmosphere == null:
		atmosphere = get_tree().get_first_node_in_group(&"atmosphere") as Atmosphere
	_attributes.auto_exposure_enabled = true
	_attributes.auto_exposure_scale = bright_enough


func _exit_tree() -> void:
	if camera != null and is_instance_valid(camera) and camera.attributes == _attributes:
		camera.attributes = null
	_remove_meter()


## The meter runs last on the scene's compositor, after effects that were added later too.
func _place_meter() -> void:
	var compositor: Compositor = null
	if atmosphere != null and atmosphere.world_environment != null:
		compositor = atmosphere.world_environment.compositor
	if compositor != _compositor:
		_remove_meter()
	if compositor == null or RenderingServer.get_rendering_device() == null:
		return
	if _meter == null:
		_meter = EyeMeter.new()
	var effects := compositor.compositor_effects
	if effects.is_empty() or effects[-1] != _meter:
		effects.erase(_meter)
		effects.append(_meter)
		compositor.compositor_effects = effects
	_compositor = compositor
	_meter.camera_transform = camera.global_transform
	_meter.sky_cap = sky_cap


func _remove_meter() -> void:
	if _compositor != null and _meter != null:
		var effects := _compositor.compositor_effects
		effects.erase(_meter)
		_compositor.compositor_effects = effects
	_compositor = null
	_meter = null
	_level = -1.0


## The mean luminance that counts, from what EyeMeter measured (EyeMeter.result). An image that is mostly sky keeps the
## clouds at their brightness, or they would turn white.
static func metered_level(measured: Vector4) -> float:
	var ground := measured.w
	var sky := lerpf(measured.y, measured.z, smoothstep(0.15, 0.4, ground))
	return measured.x * ground + sky * (1.0 - ground)


## The mean luminance the image is exposed for now; negative before the first measure.
func get_level() -> float:
	return _level


## Gain allowed now, from the sun's elevation (degrees).
func allowed_gain(sun_elevation: float) -> float:
	return lerpf(1.0, max_gain, smoothstep(night_elevation, night_elevation + 8.0, sun_elevation))


## Speed for a frame that took this long (s). The engine moves the brightness by speed * time, not limited to the whole
## way: after a frame of more than 1 / speed it overshoots, and the image flashes (every other frame when all are slow).
## The time is the real one: the delta of _process is capped by the engine, the renderer's is not.
func frame_speed(seconds: float) -> float:
	return minf(speed, 1.0 / maxf(seconds, 0.001))


func _process(_delta: float) -> void:
	var now := Time.get_ticks_usec()
	var seconds := (now - _last_usec) / 1e6 if _last_usec > 0 else 1e6
	_last_usec = now
	if camera == null or not is_instance_valid(camera):
		return
	if not enabled:
		if camera.attributes == _attributes:
			camera.attributes = null
		_remove_meter()
		return
	if camera.attributes == null:
		camera.attributes = _attributes
	var elevation := 90.0
	if atmosphere != null and atmosphere.celestial_lights != null:
		elevation = atmosphere.celestial_lights.sun_azimuth_elevation.y
	# The engine scales the image by scale / mean luminance, with the mean held between two limits given as
	# sensitivities (ISO; luminance = ISO * 0.125 / 100)
	_attributes.auto_exposure_scale = bright_enough
	_attributes.auto_exposure_speed = frame_speed(seconds)
	_attributes.auto_exposure_max_sensitivity = bright_enough * 800.0
	_attributes.auto_exposure_min_sensitivity = bright_enough * 800.0 / allowed_gain(elevation)
	if fixed_level >= 0.0:
		_remove_meter()
		_level = fixed_level
		_attributes.auto_exposure_max_sensitivity = _level * 800.0
		_attributes.auto_exposure_min_sensitivity = _level * 800.0
		return
	_place_meter()
	if _meter == null or _meter.result.x < 0.0:
		return # until the first measure: the engine's own mean
	var level := clampf(metered_level(_meter.result), bright_enough / allowed_gain(elevation), bright_enough)
	_level = level if _level < 0.0 else lerpf(_level, level, 1.0 - exp(-speed * minf(seconds, 60.0)))
	# Both limits at the level: the engine takes it, whatever its own mean says
	_attributes.auto_exposure_max_sensitivity = _level * 800.0
	_attributes.auto_exposure_min_sensitivity = _level * 800.0
