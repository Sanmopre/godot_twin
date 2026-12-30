extends RefCounted
## Shader code of PlantWind: how the wind bends a plant.

## Side of the cube after which the noise's coordinates start again (m); every size it is used in divides this.
const WRAP := 1024.0
## Swings a second that everything is made of: a tall tree, a small one and the boughs, twigs and stalks, leaves.
const SWINGS := [0.29, 0.77, 1.7, 3.6]
## How fast gusts travel (m/s).
const GUSTS := 7.0

const GLOBALS := {
	&"plant_wind": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"plant_wind_swing": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"plant_wind_earth": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"plant_wind_gusts_a": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"plant_wind_gusts_b": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"plant_wind_noise": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D,
}

## The movement is a function of the place in the plant at rest, and of nothing else: what touches (leaves and boughs, the
## detailed tree and the simple one that casts its shadow or stands farther away) moves together.
const HEAD := """
global uniform vec4 plant_wind;         // xyz: where it blows to (world), w: speed (m/s)
global uniform vec4 plant_wind_swing;   // phases of four swings, slow to fast
global uniform mat4 plant_wind_earth;   // world -> coordinates fixed to the Earth, for the noise
global uniform vec4 plant_wind_gusts_a; // how far the gusts have travelled in two directions (xyz) ...
global uniform vec4 plant_wind_gusts_b; // ... and w: the share of the second one
global uniform sampler3D plant_wind_noise : filter_linear, repeat_enable;

// How far a point of a plant is from its place at rest (world, m). at: the point at rest; foot: where the plant stands;
// tall: its height, below 0 for stalks without wood (corn, grass); leaf: 1 = a leaf, 0 = wood. turn: what to add to a leaf's normal.
vec3 plant_wind_offset(vec3 at, vec3 foot, float tall, float leaf, out vec3 turn) {
	turn = vec3(0.0);
	vec3 up = normalize(foot + vec3(0.0, 6371000.0, 0.0));
	vec3 arm = at - foot;
	float h = dot(arm, up);
	float tree = step(0.0, tall);
	tall = abs(tall);
	if (plant_wind.w < 0.05 || tall < 0.05 || h <= 0.0) {
		return vec3(0.0);
	}
	vec3 to = plant_wind.xyz;
	vec3 side = cross(up, to);
	float big = smoothstep(2.5, 7.0, tall);
	vec3 e = (plant_wind_earth * vec4(at, 1.0)).xyz;
	float size = tree > 0.5 ? 128.0 : 32.0; // (waves in a field)
	float gust = mix(textureLod(plant_wind_noise, (e - plant_wind_gusts_a.xyz) / size, 0.0).r,
			textureLod(plant_wind_noise, (e - plant_wind_gusts_b.xyz) / size, 0.0).r, plant_wind_gusts_b.w);
	// Neighbours do not swing in step; a field is one
	vec3 own = textureLod(plant_wind_noise, (plant_wind_earth * vec4(mix(at, foot, tree), 1.0)).xyz / 16.0, 0.0).gba * 25.0;
	float speed = plant_wind.w * (0.4 + 1.2 * smoothstep(0.25, 0.75, gust));

	// The whole plant leans and swings, its top most
	float yields = mix(7.0, 15.0, tree);
	float bends = mix(mix(0.32, 0.12, smoothstep(0.9, 2.0, tall)), 0.12, tree);
	float lean = bends * tall * speed * speed / (speed * speed + yields * yields)
			* pow(min(h / tall, 1.1), mix(1.3, 1.8, tree));
	vec4 swing = plant_wind_swing;
	float ahead = mix(sin(swing.y + own.x) + 0.4 * sin(swing.z + own.y), sin(swing.x + own.x) + 0.4 * sin(swing.y + own.y), big);
	float across = mix(sin(swing.y + own.z) + 0.3 * sin(swing.z + own.x), sin(swing.x + own.z) + 0.4 * sin(swing.y + own.x), big);
	vec3 d = to * (lean * (0.7 + 0.42 * ahead)) + side * (lean * 0.3 * across);

	// Boughs: the farther from the trunk, the more, each at its own pace
	float reach = mix(h * 0.3, min(length(arm - up * h), tall * 0.45), tree);
	float place = dot(arm, vec3(1.9, 1.3, 2.3));
	float loose = reach * 0.11 * speed / (speed + 9.0);
	d += up * (loose * sin(swing.y + place + own.y)) + to * (loose * 0.7 * sin(swing.z + place * 1.3 + own.z))
			+ side * (loose * 0.6 * sin(swing.y + place * 0.8 + own.x));

	// Leaves
	if (leaf > 0.0) {
		float flutter = leaf * min(speed / 7.0, 1.6) * min(tall, 1.0);
		vec3 p = arm * vec3(7.1, 5.3, 6.1);
		vec3 f = vec3(sin(swing.w + p.x + p.z), sin(swing.w + p.y - p.x + own.x), sin(swing.z + p.z - p.y + own.y));
		d += f * (0.022 * flutter);
		turn = f.zxy * (0.16 * flutter);
	}
	// What leans over also gets lower
	vec3 level = d - up * dot(d, up);
	return d - up * min(dot(level, level) / (2.0 * max(h, 0.1)), h * 0.5);
}

// The vertex of a mesh of plants. custom: the foot of its plant in the mesh, and its height (TilePlants of the loader)
void plant_wind_bend(inout vec3 vertex, inout vec3 normal, vec4 custom, mat4 model, float leaf) {
	vec3 turn;
	vec3 at = (model * vec4(vertex, 1.0)).xyz;
	vec3 foot = (model * vec4(custom.xyz, 1.0)).xyz;
	float tall = custom.w * length(model[1].xyz);
	vec3 d = plant_wind_offset(at, foot, tall, leaf, turn);
	mat3 back = inverse(mat3(model));
	vertex += back * d;
	normal = normalize(normal + back * turn * length(model[1].xyz));
}
"""

const LINES := """
	plant_wind_bend(VERTEX, NORMAL, CUSTOM1, MODEL_MATRIX, LEAF);
"""


## The code of a spatial shader with the wind at the end of its vertex(); "" if it cannot be added.
static func with_wind(code: String, leaves: bool) -> String:
	var start := code.find("void vertex()")
	if start < 0 or code.contains("plant_wind"):
		return ""
	var depth := 0
	for i in range(code.find("{", start), code.length()):
		var c := code.unicode_at(i)
		if c == 123: # {
			depth += 1
		elif c == 125: # }
			depth -= 1
			if depth == 0:
				return code.substr(0, start) + HEAD + code.substr(start, i - start) \
						+ LINES.replace("LEAF", "1.0" if leaves else "0.0") + code.substr(i)
	return ""
