extends SceneTree
## Headless test of NightLights' glass masks: windows painted on a facade picture light up at night, dark bluish bricks
## and joints of a wall without windows do not.
##
## Usage (exit code 0 = pass, 1 = fail):
##   godot --headless --path test_project --script res://tests/test_night_windows.gd

const Tiles := preload("res://addons/cesium_godot/atmosphere/night/tile_reader.gd")
const WALL := Color(0.75, 0.68, 0.6)
const GLASS := Color(0.16, 0.19, 0.24)


func _initialize() -> void:
	var ok := true
	# Two windows of 1.2 x 1.5 m on a wall of 6 x 6 m
	var facade := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	facade.fill(WALL)
	facade.fill_rect(Rect2i(90, 180, 102, 128), GLASS)
	facade.fill_rect(Rect2i(330, 180, 102, 128), GLASS)
	ok = _check("painted windows", facade, true) and ok
	# Every fifth brick bluish and dark, as in old mixed brickwork
	var bricks := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	bricks.fill(WALL)
	for row in 32:
		for i in 10:
			if (row * 7 + i * 3) % 5 == 0:
				bricks.fill_rect(Rect2i(i * 52 + row % 2 * 26, row * 16, 48, 13), GLASS)
	ok = _check("dark bricks", bricks, false) and ok
	var plain := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	plain.fill(WALL)
	ok = _check("plain wall", plain, false) and ok
	print("[windows] ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)


func _check(what: String, image: Image, windows: bool) -> bool:
	var glass := Tiles.glass_of(ImageTexture.create_from_image(image))
	var good: bool = (glass.share >= 0.01) == windows and (glass.mask != null) == windows
	print("[windows] %s: %s (glass %.3f)" % ["ok" if good else "FAILED", what, glass.share])
	return good
