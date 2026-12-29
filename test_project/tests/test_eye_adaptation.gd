extends SceneTree
## Headless test of addons/cesium_godot/atmosphere/eye_adaptation.gd: slow frames must not make the brightness jump
## past where it goes, and clouds over a street must not darken it. Repeats the engine's step (luminance_reduce.glsl): measured + (mean - measured) * speed * time.
##
##   godot --headless --path test_project --script res://tests/test_eye_adaptation.gd


func _initialize() -> void:
	var eye = load("res://addons/cesium_godot/atmosphere/eye_adaptation.gd").new()
	var ok := true
	for seconds in [0.008, 0.05, 0.5, 0.8, 3.0, 15.0]:
		var level := 0.2 # where a bright image leaves it
		var mean := 0.08
		for i in 40:
			var next: float = clampf(level + (mean - level) * eye.frame_speed(seconds) * seconds, 0.057, 0.2)
			if next < mean - 1e-6 or next > level + 1e-6:
				printerr("frames of %.3f s: %.4f follows %.4f, past the mean %.4f" % [seconds, next, level, mean])
				ok = false
				break
			level = next
	if not is_equal_approx(eye.frame_speed(1.0 / 60.0), eye.speed):
		printerr("the speed at 60 images a second changed")
		ok = false
	# Clouds over a street count like blue sky (EyeMeter.result: ground, sky, sky with the limit, share of ground) ...
	var blue: float = eye.metered_level(Vector4(0.04, 0.1, 0.1, 0.7))
	var clouds: float = eye.metered_level(Vector4(0.04, 0.8, 0.1, 0.7))
	if not is_equal_approx(blue, clouds):
		printerr("a street under clouds is measured as %.3f, under blue sky as %.3f" % [clouds, blue])
		ok = false
	# ... but in an image of clouds they keep their brightness, and bright ground counts as it is
	if eye.metered_level(Vector4(0.04, 0.8, 0.1, 0.05)) < 0.7 or eye.metered_level(Vector4(0.4, 0.1, 0.1, 0.9)) < 0.35:
		printerr("bright images are measured too dark")
		ok = false
	# A level given by another computer that shows the same scene is taken as it is, and gone with it
	var camera := Camera3D.new()
	eye.camera = camera
	eye.fixed_level = 0.25
	eye._process(0.016)
	if not is_equal_approx(eye.get_level(), 0.25) or camera.attributes == null \
			or not is_equal_approx(camera.attributes.auto_exposure_max_sensitivity, 200.0):
		printerr("a given level is not used")
		ok = false
	eye.camera = null
	if camera.attributes != null:
		printerr("the camera keeps the exposure of an eye that left it")
		ok = false
	camera.free()
	eye.free()
	print("eye adaptation: ", "ok" if ok else "FAILED")
	quit(0 if ok else 1)
