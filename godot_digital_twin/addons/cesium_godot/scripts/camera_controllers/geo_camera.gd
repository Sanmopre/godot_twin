class_name GeoCamera
extends Camera3D
## Floating-origin camera for georeferenced tilesets.
##
## The camera always stays at the engine origin (0, 0, 0). Its position is kept as
## latitude / longitude / height in 64-bit floats, and moving it moves the
## CesiumGeoreference origin instead, so tiles near the camera always have small,
## precise coordinates. With the georeference in the Local Horizontal frame (the
## default), +Y is "up" at the camera: this is what Godot's skies expect.
##
## Tiles: GeoViews updates the tilesets every frame with this camera and every GeoViewCamera
## (multi-view: other viewports, attached display channels...), see geo_view_camera.gd.
##
## Built-in free-fly controls (can be turned off with `fly_controls`):
##   hold the right mouse button and move the mouse to look around;
##   WASD moves, Q/E goes down/up, Shift is faster; the speed follows the height above the
##   terrain (slower near the ground), and the camera stays `terrain_clearance` above the
##   tilesets' surface (`terrain_floor`; water and non-tileset objects are not checked);
##   the mouse wheel zooms (narrows the field of view), middle click resets the zoom,
##   Ctrl + wheel changes the speed.
## Zoom: tiles are selected from the camera's projection, so a zoomed-in region loads the
## detail it would have seen from close by. Mouse look slows down with the zoom, and the
## sun's shadow range (`zoom_shadows`) grows with it so distant zoomed-in areas keep shadows.
## Time keys (`time_keys`, with a clock in the scene: a node of the group "celestial_clock" with add_hours(hours) and time_scale):
##   PgUp / PgDn = +-1 hour, Home = toggle time-lapse (x1800).
##
## Driving it from code: set_lla(), set_view(), move_local(), set_zoom(), or set the exported
## latitude / longitude / height / heading / pitch and call apply_now().

signal moved

@export var georeference: CesiumGeoreference
## Tilesets to update. Empty = every Cesium3DTileset child of the georeference.
@export var tilesets: Array[Cesium3DTileset] = []

@export_group("Position")
@export var latitude := 43.2630
@export var longitude := -2.9350
## Metres above the WGS84 ellipsoid.
@export var height := 1500.0
## Degrees clockwise from north.
@export var heading := 0.0
## Degrees, negative looks down.
@export_range(-89.0, 89.0) var pitch := -35.0

@export_group("Controls")
## Built-in mouse + keyboard free-fly controls.
@export var fly_controls := true
## PgUp / PgDn / Home change the time of the scene's clock.
@export var time_keys := true
@export var mouse_sensitivity := 0.2
@export var speed_factor := 1.0
## Fly speed (m/s, before Shift and speed_factor) near the ground; it grows with the height above
## the terrain (0.8 x that height per second).
@export var min_fly_speed := 3.0

@export_group("Terrain")
## While fly_controls is on, the camera never goes below the tilesets' terrain surface plus
## `terrain_clearance`. Water and anything that is not tileset geometry are not checked.
## Needs tilesets with build_ray_data (or create_physics_meshes).
@export var terrain_floor := true
## Metres kept above the terrain surface.
@export var terrain_clearance := 2.0

@export_group("Zoom")
## The mouse wheel zooms (Ctrl + wheel then changes the speed). Off = the wheel changes the speed.
@export var wheel_zoom := true
## Vertical field of view (degrees) at zoom 1. Negative = the camera's `fov` when it enters the tree.
@export var base_fov := -1.0
## Largest magnification (zoom 50 on a 75 degree view = 1.8 degrees).
@export_range(1.0, 500.0) var max_zoom := 50.0
## Magnification per wheel notch.
@export_range(1.01, 3.0) var zoom_step := 1.2
## How fast the view reaches the wheel's zoom (1/s); 0 = at once.
@export var zoom_smoothing := 12.0
## Mouse look turns slower when zoomed in (same screen motion per mouse motion).
@export var zoom_scales_look := true
## The sun's directional_shadow_max_distance is multiplied by the zoom while this camera
## is current (capped at `far`), so a far-away zoomed-in area keeps its shadows.
@export var zoom_shadows := true

@export_group("Clip planes")
## Set near/far from the altitude: far reaches the horizon plus terrain up to
## `max_terrain_height` beyond it; near grows with altitude. Off = use near/far as set.
@export var auto_clip_planes := true
@export var max_terrain_height := 9000.0

@export_group("Lighting")
## Optional. Without a node of the group "celestial_lights" in the scene, this light is aimed from a
## fixed south-west direction, 50 degrees up (the engine frame turns as the camera
## moves, so a static light would drift).
@export var fallback_sun_light: DirectionalLight3D

signal zoom_changed(zoom: float)

## Current magnification (1 = base_fov). Read only: use set_zoom().
var zoom := 1.0
## Ellipsoid height of the terrain under the camera, NAN when no loaded tile is under it.
## Read only: updated every frame while fly_controls is on, or by terrain_height_now().
var terrain_height := NAN
var _terrain_seen := [] # where and with which tiles terrain_height was found (_update_terrain_height)
var _zoom_target := 1.0
var _shadow_light: DirectionalLight3D
var _shadow_base := -1.0
var _shadow_set := -1.0

const WGS84_A := 6378137.0
const WGS84_E2 := 0.00669437999014


func _init() -> void:
	# Defaults suited to the globe; values saved in the scene override them
	near = 1.0
	far = 3.0e6


func _ready() -> void:
	if base_fov <= 0.0:
		base_fov = fov
	_apply_zoom()
	add_to_group(GeoViews.GROUP)
	GeoViews.ensure(get_tree())
	if tilesets.is_empty() and georeference != null:
		for child in georeference.find_children("*", "Cesium3DTileset", true, false):
			tilesets.append(child)
	apply_now()


## Re-applies the position and view at once (after changing the exported values from code).
func apply_now() -> void:
	_apply_position()
	_apply_orientation()
	_orient_fallback_sun()
	GeoViews.update(get_tree())


## Moves the camera to latitude / longitude (degrees) and height (metres).
func set_lla(lat: float, lon: float, h: float) -> void:
	latitude = clampf(lat, -89.9, 89.9)
	longitude = wrapf(lon, -180.0, 180.0)
	height = h
	_apply_position()
	moved.emit()


## Sets heading (degrees clockwise from north) and pitch (degrees, negative = down).
func set_view(new_heading: float, new_pitch: float) -> void:
	heading = fposmod(new_heading, 360.0)
	pitch = clampf(new_pitch, -89.0, 89.0)
	_apply_orientation()


## Moves by `step` metres: x = right, y = up, z = forward (horizontal, along the heading).
func move_local(step: Vector3) -> void:
	var h := deg_to_rad(heading)
	var north := step.z * cos(h) - step.x * sin(h)
	var east := step.z * sin(h) + step.x * cos(h)
	var lat := deg_to_rad(latitude)
	var sin_lat := sin(lat)
	var w := sqrt(1.0 - WGS84_E2 * sin_lat * sin_lat)
	var radius_n := WGS84_A / w # prime vertical
	var radius_m := WGS84_A * (1.0 - WGS84_E2) / (w * w * w) # meridian
	set_lla(latitude + rad_to_deg(north / (radius_m + height)),
			longitude + rad_to_deg(east / ((radius_n + height) * cos(lat))),
			height + step.y)


## Sets the magnification (1 = base_fov, up to max_zoom). `instant` = no smoothing.
func set_zoom(value: float, instant := false) -> void:
	_zoom_target = clampf(value, 1.0, maxf(max_zoom, 1.0))
	if instant:
		zoom = _zoom_target
		_apply_zoom()


## Back to zoom 1.
func reset_zoom(instant := false) -> void:
	set_zoom(1.0, instant)


## Metres above the terrain under the camera (above the ellipsoid when no tile is under it).
func height_above_terrain() -> float:
	return height - terrain_height if not is_nan(terrain_height) else absf(height)


## Queries the terrain under the camera now: a ray along the local vertical, from above the highest
## terrain down to below sea level, against the tilesets. Sets and returns `terrain_height` (NAN = none).
func terrain_height_now() -> float:
	terrain_height = NAN
	if georeference == null or not georeference.is_inside_tree():
		return terrain_height
	var top := maxf(max_terrain_height, 0.0) + 100.0
	var bottom := -1000.0
	if height > top + 10000.0:
		return terrain_height # far above any terrain: not worth a ray
	var up: Vector3 = get_enu_basis()[2]
	# The camera is at the engine origin: points on its vertical are up * (h - height)
	var from := up * (maxf(top, height + 10.0) - height)
	var to := up * (bottom - height)
	var best_t := INF
	for tileset in tilesets:
		if tileset == null or not tileset.is_inside_tree():
			continue
		var hit := {}
		if tileset.build_ray_data:
			hit = tileset.raycast(from, to)
		elif tileset.create_physics_meshes:
			hit = _raycast_colliders(tileset, from, to)
		if not hit.is_empty():
			var t: float = (hit.position - from).length()
			if t < best_t:
				best_t = t
	if best_t < INF:
		terrain_height = maxf(top, height + 10.0) - best_t
	return terrain_height


## The same when the camera is over another place or other tiles are shown (finer ones can raise the surface under it).
func _update_terrain_height() -> void:
	var seen := [latitude, longitude, max_terrain_height, height > max_terrain_height + 10000.0]
	for tileset in tilesets:
		if tileset != null:
			# (colliders say nothing when they change)
			seen.append(tileset.get_tiles_revision() if tileset.build_ray_data else Engine.get_process_frames())
	if seen != _terrain_seen:
		_terrain_seen = seen
		terrain_height_now()


func _raycast_colliders(tileset: Cesium3DTileset, from: Vector3, to: Vector3) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.hit_back_faces = true # tile colliders have an inverted winding
	var exclude: Array[RID] = []
	for attempt in 8:
		query.exclude = exclude
		var hit := get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty():
			return {}
		if hit.collider is Node and tileset.is_ancestor_of(hit.collider):
			return hit
		exclude.append(hit.rid)
	return {}


## East, North, Up at the camera, in engine space.
func get_enu_basis() -> Array[Vector3]:
	var lat := deg_to_rad(latitude)
	var lon := deg_to_rad(longitude)
	var east := Vector3(-sin(lon), cos(lon), 0.0)
	var north := Vector3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat))
	var up := Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
	return [_ecef_dir_to_engine(east), _ecef_dir_to_engine(north), _ecef_dir_to_engine(up)]


func _unhandled_input(event: InputEvent) -> void:
	if fly_controls:
		if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
			var look := mouse_sensitivity / (zoom if zoom_scales_look else 1.0)
			heading = fposmod(heading + event.relative.x * look, 360.0)
			pitch = clampf(pitch - event.relative.y * look, -89.0, 89.0)
		elif event is InputEventMouseButton and event.pressed:
			var wheel := 0
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				wheel = 1
			elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				wheel = -1
			elif event.button_index == MOUSE_BUTTON_MIDDLE and wheel_zoom:
				reset_zoom()
			if wheel != 0:
				# Touchpads send fractional notches in `factor`; mouse wheels send 1 (or 0)
				var notches: float = event.factor if event.factor > 0.0 else 1.0
				if wheel_zoom and not event.ctrl_pressed:
					set_zoom(_zoom_target * pow(zoom_step, wheel * notches))
				else:
					speed_factor = clampf(speed_factor * pow(1.25, wheel * notches), 0.01, 100.0)
	if time_keys and event is InputEventKey and event.pressed and not event.echo:
		var clock := get_tree().get_first_node_in_group(&"celestial_clock")
		if clock != null:
			match event.keycode:
				KEY_PAGEUP: clock.call(&"add_hours", 1.0)
				KEY_PAGEDOWN: clock.call(&"add_hours", -1.0)
				KEY_HOME: clock.set(&"time_scale", 1800.0 if float(clock.get(&"time_scale")) < 2.0 else 1.0)


func _process(delta: float) -> void:
	if fly_controls:
		var move := Vector3.ZERO # x = right, y = up, z = forward
		if Input.is_key_pressed(KEY_W): move.z += 1
		if Input.is_key_pressed(KEY_S): move.z -= 1
		if Input.is_key_pressed(KEY_D): move.x += 1
		if Input.is_key_pressed(KEY_A): move.x -= 1
		if Input.is_key_pressed(KEY_E): move.y += 1
		if Input.is_key_pressed(KEY_Q): move.y -= 1
		if move != Vector3.ZERO:
			# Speed scales with the height above the terrain, so both street level and
			# continent views work
			var speed := clampf(height_above_terrain() * 0.8, min_fly_speed, 400000.0) * speed_factor
			if Input.is_key_pressed(KEY_SHIFT):
				speed *= 5.0
			move_local(move.normalized() * speed * delta)
		_update_terrain_height()
		if terrain_floor and not is_nan(terrain_height) and height < terrain_height + terrain_clearance:
			set_lla(latitude, longitude, terrain_height + terrain_clearance)
	if zoom != _zoom_target:
		if zoom_smoothing <= 0.0 or absf(log(_zoom_target / zoom)) < 0.001:
			zoom = _zoom_target
		else:
			# Smoothed in log space: every notch takes the same time at any magnification
			zoom = exp(lerpf(log(zoom), log(_zoom_target), 1.0 - exp(-zoom_smoothing * delta)))
		_apply_zoom()
	_update_zoom_shadows()
	# The engine frame turns with the origin: re-derive the orientation every frame
	# (GeoViews then updates the tilesets with every camera, later in the frame)
	_apply_orientation()
	_orient_fallback_sun()


func _apply_position() -> void:
	if georeference == null:
		return
	# One call: re-places the tiles once and re-orients the local East-Up-South frame
	georeference.set_origin_lla(latitude, longitude, height)
	if auto_clip_planes:
		_update_clip_planes()


func _exit_tree() -> void:
	_restore_shadow_distance()


func _apply_zoom() -> void:
	var base := clampf(base_fov, 0.01, 179.0)
	fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(base) * 0.5) / zoom))
	zoom_changed.emit(zoom)


func _sun_light() -> DirectionalLight3D:
	var lights := get_tree().get_first_node_in_group(&"celestial_lights")
	if lights != null and lights.get(&"sun_light") is DirectionalLight3D:
		return lights.sun_light
	return fallback_sun_light


## Shadow range follows the zoom. The value found on the light is the base; when something else
## changes it (a settings panel...), the new value becomes the base.
func _update_zoom_shadows() -> void:
	var light := _sun_light()
	if light != _shadow_light:
		_restore_shadow_distance()
		_shadow_light = light
	if light == null or not is_instance_valid(light):
		return
	var cur := light.directional_shadow_max_distance
	if _shadow_base < 0.0 or not is_equal_approx(cur, _shadow_set):
		_shadow_base = cur
	var want := _shadow_base
	if zoom_shadows and current and zoom > 1.0 and not get_viewport().disable_3d:
		want = minf(_shadow_base * zoom, maxf(far, _shadow_base))
	if not is_equal_approx(want, cur):
		light.directional_shadow_max_distance = want
	_shadow_set = want


func _restore_shadow_distance() -> void:
	if _shadow_light != null and is_instance_valid(_shadow_light) and _shadow_base >= 0.0 			and is_equal_approx(_shadow_light.directional_shadow_max_distance, _shadow_set):
		_shadow_light.directional_shadow_max_distance = _shadow_base
	_shadow_light = null
	_shadow_base = -1.0
	_shadow_set = -1.0


func _update_clip_planes() -> void:
	const R := 6371000.0
	var h := maxf(height, 1.0)
	# Distance to the horizon, plus how far away a peak of max_terrain_height still shows above it
	var horizon := sqrt(h * (2.0 * R + h)) + sqrt(2.0 * R * maxf(max_terrain_height, 0.0))
	far = maxf(horizon * 1.05, 20000.0)
	near = clampf(h * 0.0007, 0.5, 200.0)


func _ecef_dir_to_engine(v: Vector3) -> Vector3:
	if georeference == null:
		return v
	return georeference.get_tx_ecef_to_engine().basis * v


func _apply_orientation() -> void:
	var enu := get_enu_basis()
	var h := deg_to_rad(heading)
	var p := deg_to_rad(pitch)
	var horizontal: Vector3 = enu[0] * sin(h) + enu[1] * cos(h)
	var forward: Vector3 = (horizontal * cos(p) + enu[2] * sin(p)).normalized()
	var right: Vector3 = forward.cross(enu[2]).normalized()
	var up: Vector3 = right.cross(forward).normalized()
	global_transform = Transform3D(Basis(right, up, -forward), Vector3.ZERO)


func _orient_fallback_sun() -> void:
	if fallback_sun_light == null or get_tree().get_first_node_in_group(&"celestial_lights") != null:
		return
	var enu := get_enu_basis()
	var az := deg_to_rad(225.0)
	var el := deg_to_rad(50.0)
	var to_sun: Vector3 = (enu[0] * sin(az) + enu[1] * cos(az)) * cos(el) + enu[2] * sin(el)
	var light_dir := -to_sun.normalized()
	var side := light_dir.cross(enu[2]).normalized()
	fallback_sun_light.global_transform = Transform3D(Basis(side, side.cross(light_dir), -light_dir).orthonormalized(), Vector3.ZERO)
