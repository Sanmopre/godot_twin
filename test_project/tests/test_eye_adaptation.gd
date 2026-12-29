extends SceneTree
## Headless test of addons/cesium_godot/atmosphere/eye_adaptation.gd: slow frames must not make the brightness jump
## past where it goes. Repeats the engine's step (luminance_reduce.glsl): measured + (mean - measured) * speed * time.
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
	eye.free()
	print("eye adaptation: ", "ok" if ok else "FAILED")
	quit(0 if ok else 1)
