extends RefCounted
## Shaders of GroundWeather: the map of what is under the open sky, and the code that makes the materials of the scene
## wet and white.

## Side of the map: pixels and metres (25 cm a pixel).
const MAP_SIZE := 1024
const MAP_METRES := 256.0
## The camera of the map sees this layer only: tiles, no vehicles, no particles.
const MAP_LAYER := 1 << 26
## Period of the noise's coordinates (m): every size it is used in divides this.
const WRAP := 1024.0
## Height stored where there is nothing.
const NOTHING := -10000.0

const GLOBALS := {
	&"ground_weather": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"ground_weather_rain": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
	&"ground_weather_frame": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"ground_weather_earth": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"ground_weather_map": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D,
	&"ground_weather_places": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"ground_weather_stores": RenderingServer.GLOBAL_VAR_TYPE_MAT4,
	&"ground_weather_noise": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER3D,
}

## The depth seen from above to heights (r), and how much lower each place lies than its surroundings (g, in metres):
## that is where water stays, along kerbs and in worn hollows.
const MAP := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D depth_texture;
layout(set = 0, binding = 1, rg32f) uniform image2D target;
layout(push_constant, std430) uniform Push {
	mat4 inv_projection;
	float eye; // height of the camera
	float nothing;
	int hollows; // 0: heights, 1: hollows
	int pad;
} pc;

float height(ivec2 id) {
	return imageLoad(target, clamp(id, ivec2(0), imageSize(target) - 1)).r;
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(target);
	if (any(greaterThanEqual(id, size))) {
		return;
	}
	if (pc.hollows == 0) {
		vec2 uv = (vec2(id) + 0.5) / vec2(size);
		float depth = textureLod(depth_texture, uv, 0.0).r;
		float h = pc.nothing;
		if (depth > 0.0) {
			vec4 p = pc.inv_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
			h = pc.eye + p.z / p.w;
		}
		imageStore(target, id, vec4(h, 0.0, 0.0, 0.0));
		return;
	}
	float h = height(id);
	float sum = 0.0;
	float slope = 0.0;
	const ivec2 PAIRS[8] = ivec2[8](ivec2(2, 0), ivec2(0, 2), ivec2(2, 2), ivec2(2, -2), ivec2(5, 1), ivec2(-1, 5), ivec2(4, 4), ivec2(4, -4));
	for (int i = 0; i < 8; i++) {
		float a = height(id + PAIRS[i]) - h;
		float b = height(id - PAIRS[i]) - h;
		// A wall, a car: not a slope. An edge down: the water runs off
		a = a > 0.3 ? min(max(-b, 0.0), 0.02) : max(a, -0.3);
		b = b > 0.3 ? min(max(-a, 0.0), 0.02) : max(b, -0.3);
		sum += (a + b) * 0.5;
		slope = max(slope, abs(a - b) / (length(vec2(PAIRS[i])) * 0.5));
	}
	float hollow = sum / 8.0;
	// Down a steep street it runs away
	hollow -= smoothstep(0.05, 0.14, slope) * 0.03;
	imageStore(target, id, vec4(h, hollow, 0.0, 0.0));
}
"""

## What every lit material of the scene gets: global uniforms and functions ...
const HEAD := """
global uniform vec4 ground_weather;       // film of water 0..1, puddles 0..1, snow (m), 1 = the map is there
global uniform vec4 ground_weather_rain;  // xyz: where the rain comes from (world), length: how hard; w: time (s)
global uniform mat4 ground_weather_frame; // world -> map (x, z: 0..1, y: height)
global uniform mat4 ground_weather_earth; // world -> coordinates fixed to the Earth, for the noise
global uniform mat4 ground_weather_places; // up to 4 places of their own: middle (world x, z), half sizes; 0: none
global uniform mat4 ground_weather_stores; // each: film, puddles, snow as above, width of the border (below 0: a rectangle)
global uniform sampler2D ground_weather_map : filter_linear, repeat_disable;
global uniform sampler3D ground_weather_noise : filter_linear, repeat_enable;

vec3 gw_up(vec3 p) {
	return normalize(p + vec3(0.0, 6371000.0, 0.0));
}

// Film of water, puddles and snow (m) at a place under the open sky
vec3 gw_here(vec3 p) {
	vec3 now = ground_weather.xyz;
	for (int i = 0; i < 4; i++) {
		vec4 place = ground_weather_places[i];
		if (place.z <= 0.0) {
			break;
		}
		vec4 store = ground_weather_stores[i];
		vec2 q = abs(p.xz - place.xy);
		float inside = store.w > 0.0 ? (1.0 - length(q / place.zw)) * min(place.z, place.w) : min(place.z - q.x, place.w - q.y);
		float share = smoothstep(0.0, abs(store.w), inside);
		if (share > 0.0 && share < 1.0) {
			// An uneven border, kilometres wide. A little snow is as white as much of it: it has to end sooner.
			float uneven = textureLod(ground_weather_noise, vec3((p.xz - place.xy) / 9000.0, 0.5), 0.0).g;
			share = clamp(share + (uneven - 0.5) * 2.5 * share * (1.0 - share), 0.0, 1.0);
		}
		now = mix(now, store.xyz, vec3(share, share, share * share * share * share));
	}
	return now;
}

// Share of the open sky's rain and snow that falls on a place: what lies higher shelters it, with a soft edge
float gw_open(vec3 p, vec3 n, out float hollow) {
	hollow = 0.0;
	if (ground_weather.w < 0.5) {
		return 1.0;
	}
	// A wall is judged from in front of it, or its own eaves and cornice would always keep it dry
	vec3 at = (ground_weather_frame * vec4(p + vec3(n.x, 0.0, n.z) * 0.45, 1.0)).xyz;
	vec2 edge = min(at.xz, 1.0 - at.xz) * 256.0;
	float inside = clamp(min(edge.x, edge.y) / 8.0, 0.0, 1.0);
	if (inside <= 0.0) {
		return 1.0;
	}
	hollow = textureLod(ground_weather_map, at.xz, 0.0).g * inside;
	float open = 0.0;
	for (int i = 0; i < 4; i++) {
		vec2 o = vec2(float(i & 1) * 2.0 - 1.0, float(i >> 1) * 2.0 - 1.0) * (0.35 / 256.0);
		vec2 texel = (at.xz + o) * 1024.0 - 0.5;
		vec4 top = textureGather(ground_weather_map, (floor(texel) + 1.0) / 1024.0, 0);
		vec4 free = vec4(1.0) - smoothstep(vec4(at.y + 0.25), vec4(at.y + 0.6), top);
		vec2 f = fract(texel);
		open += mix(mix(free.w, free.z, f.x), mix(free.x, free.y, f.x), f.y) * 0.25;
	}
	return mix(1.0, open, inside);
}

// Snow on a place: 0..1. snow: its depth (m) under the open sky; noise: r wide, g small
float gw_snow(float snow, vec3 n, float up, float open, vec2 noise, float share) {
	float lies = smoothstep(0.35, 0.8, up + (noise.g - 0.5) * 0.25);
	float depth = snow * open * lies * share;
	// The first centimetres lie in patches
	return smoothstep(0.0, 0.16, depth / 0.009 - (noise.r * 0.55 + noise.g * 0.45) * 1.25);
}
"""

const _FRAGMENT_HEAD := """
uniform vec4 ground_weather_kind = vec4(1.0, 1.0, 1.0, 0.0); // how much snow stays, puddles, film of water; w: sieve

vec2 gw_hash(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	q += dot(q, q.yzx + 33.33);
	return fract((q.xx + q.yz) * q.zy);
}

// Slopes of the rings that drops make on a puddle
vec2 gw_rings(vec2 p, float t, float amount) {
	vec2 slope = vec2(0.0);
	for (int i = 0; i < 3; i++) {
		vec2 q = p * (3.2 + float(i) * 0.9) + float(i) * 17.3;
		vec2 cell = floor(q);
		vec2 h = gw_hash(cell + float(i) * 7.0);
		float clock = t * (1.1 + 0.3 * h.y) + h.x * 9.0;
		vec2 place = gw_hash(cell + floor(clock) * 13.7);
		if (place.x > amount) {
			continue;
		}
		float age = fract(clock);
		vec2 d = fract(q) - 0.3 - 0.4 * gw_hash(cell + floor(clock) * 5.1);
		float r = length(d);
		float w = (r - age * 0.45) * 38.0;
		slope += d / max(r, 1e-3) * sin(w) * exp(-w * w * 0.06) * (1.0 - age) * smoothstep(0.5, 0.35, r);
	}
	return slope;
}
"""

## ... and this at the end of their fragment(), before the bounced light looks at the result.
const _TAIL := """
	SIEVE
	{
		// Differences between pixels have to be taken outside of any branch
		vec3 gw_p = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float gw_pixel = max(length(dFdx(VERTEX)), length(dFdy(VERTEX)));
		vec3 gw_now = gw_here(gw_p);
		if (max(gw_now.x, max(gw_now.y, gw_now.z)) > 0.001) {
			mat3 gw_view = mat3(VIEW_MATRIX);
			vec3 gw_n = normalize(mat3(INV_VIEW_MATRIX) * NORMAL);
			vec3 gw_top = gw_up(gw_p);
			float gw_level = dot(gw_n, gw_top);
			float gw_hollow;
			float gw_free = gw_open(gw_p, gw_n, gw_hollow);
			vec3 gw_e = (ground_weather_earth * vec4(gw_p, 1.0)).xyz;
			// Noise in three sizes; what is smaller than a pixel goes over into its mean
			vec4 gw_wide = textureLod(ground_weather_noise, gw_e / 128.0, 0.0);
			vec4 gw_mid = textureLod(ground_weather_noise, gw_e / 16.0, 0.0);
			vec4 gw_fine = textureLod(ground_weather_noise, gw_e / 2.0, 0.0);
			vec4 gw_grain = textureLod(ground_weather_noise, gw_e * 2.0, 0.0);
			gw_mid = mix(gw_mid, vec4(0.5), smoothstep(0.3, 2.0, gw_pixel));
			gw_fine = mix(gw_fine, vec4(0.5), smoothstep(0.04, 0.25, gw_pixel));
			gw_grain = mix(gw_grain, vec4(0.5), smoothstep(0.01, 0.06, gw_pixel));

			float gw_white = gw_snow(gw_now.z, gw_n, gw_level, gw_free, vec2(gw_mid.r * 0.6 + gw_wide.g * 0.4, gw_fine.g * 0.6 + gw_grain.g * 0.4), ground_weather_kind.x);

			// Water: a film on all that the rain reaches; walls get little of it, more on the side of the wind, in streaks
			vec3 gw_from = ground_weather_rain.xyz;
			float gw_beaten = clamp(dot(gw_n, gw_from) * 1.5, 0.0, 1.0);
			float gw_wall = mix(0.25, 1.0, gw_beaten) * smoothstep(-0.2, 0.05, gw_level);
			float gw_reach = mix(gw_wall, 1.0, smoothstep(0.1, 0.6, gw_level));
			// Splashes and drips carry some of it to the edge of dry places
			float gw_film = smoothstep(0.0, 0.7, gw_free) * gw_reach;
			gw_film = smoothstep(0.0, 1.0, gw_now.x * gw_film * 1.9 - (gw_mid.b * 0.5 + gw_fine.b * 0.4) * (1.0 - gw_now.x * gw_film * 0.8));
			// Drying ground stays dark longest where it is low
			gw_film = max(gw_film, smoothstep(0.0, 0.02, gw_hollow) * smoothstep(0.02, 0.3, gw_now.y) * gw_free * 0.8);
			gw_film *= ground_weather_kind.z;

			// Puddles: on flat ground, where it is lower than around, with ragged edges
			float gw_pool = 0.0;
			float gw_flat = smoothstep(0.985, 0.997, gw_level) * step(0.01, ground_weather_kind.y) * smoothstep(0.3, 0.9, gw_free);
			if (gw_now.y > 0.001 && gw_flat > 0.0) {
				float low = clamp(gw_hollow * 22.0, -0.6, 0.55) + (gw_wide.r - 0.5) * 0.7 + (gw_mid.g - 0.5) * 0.9 + (gw_fine.r - 0.5) * 0.16;
				float shore = mix(0.85, 0.38, sqrt(gw_now.y)) + (1.0 - ground_weather_kind.y) * 0.25;
				gw_pool = smoothstep(shore, shore + 0.07 + gw_pixel * 0.2, low) * gw_flat;
				gw_film = max(gw_film, smoothstep(shore - 0.25, shore, low) * gw_flat);
			}
			gw_film *= 1.0 - gw_white;
			gw_pool *= 1.0 - gw_white;

			// Water in the pores darkens a rough surface and makes its colour deeper; it also smooths it
			float gw_porous = clamp((ROUGHNESS - 0.3) / 0.4, 0.0, 1.0) * (1.0 - METALLIC);
			vec3 gw_dark = pow(max(ALBEDO, vec3(0.0)), vec3(1.25)) * 0.64;
			ALBEDO = mix(ALBEDO, gw_dark, gw_film * gw_porous);
			float gw_gloss = mix(0.52, mix(0.34, 0.42, smoothstep(15.0, 60.0, -VERTEX.z)), smoothstep(0.7, 0.95, gw_level) * ground_weather_kind.y);
			ROUGHNESS = mix(ROUGHNESS, min(ROUGHNESS, gw_gloss + (gw_fine.a - 0.5) * 0.16), gw_film);

			if (gw_pool > 0.0) {
				vec3 gw_flow = gw_top;
				float gw_hard = length(gw_from);
				float gw_near = 1.0 - smoothstep(0.012, 0.05, gw_pixel);
				if (gw_hard > 0.0 && gw_near > 0.0) {
					vec2 rings = gw_rings((ground_weather_frame * vec4(gw_p, 1.0)).xz * 256.0, ground_weather_rain.w, clamp(gw_hard * 1.2, 0.0, 1.0));
					gw_flow = normalize(gw_top + vec3(rings.x, 0.0, rings.y) * 0.16 * gw_near);
				}
				ALBEDO *= mix(1.0, 0.55, gw_pool);
				ROUGHNESS = mix(ROUGHNESS, 0.03, gw_pool);
				METALLIC *= 1.0 - gw_pool;
				SPECULAR = mix(SPECULAR, 0.36, gw_pool);
				NORMAL = normalize(mix(NORMAL, gw_view * gw_flow, gw_pool));
				FLATTEN_POOL
			}
			FILM_ALPHA

			if (gw_white > 0.0) {
				// Settled, not even: it is a little lower here, a little higher there; and grey while it melts
				vec3 gw_bumps = (gw_mid.rgb - 0.5) * 0.35 + (gw_fine.rgb - 0.5) * 0.5 + (gw_grain.rgb - 0.5) * 0.5;
				vec3 gw_lying = normalize(gw_n + gw_bumps * min(gw_now.z * 20.0, 1.0));
				float gw_melting = gw_now.x * 0.7 + 0.3 * gw_now.y;
				vec3 gw_colour = mix(vec3(0.89, 0.90, 0.92), vec3(0.50, 0.52, 0.54), gw_melting * (0.45 + 0.55 * gw_fine.r)) * (0.87 + 0.12 * gw_mid.b + 0.08 * gw_fine.a + 0.06 * gw_grain.a);
				ALBEDO = mix(ALBEDO, gw_colour, gw_white);
				ROUGHNESS = mix(ROUGHNESS, mix(0.85, 0.45, gw_melting), gw_white);
				METALLIC *= 1.0 - gw_white;
				SPECULAR = mix(SPECULAR, 0.4, gw_white);
				NORMAL = normalize(mix(NORMAL, gw_view * gw_lying, gw_white * 0.8));
				FLATTEN_SNOW
				BACKLIGHT_SNOW
			}
		}
	}
"""


## The code of a lit spatial shader with the weather added; "" if it cannot be added.
## picture: a blended picture on another surface (a stain, graffiti): snow hides it, and a puddle.
static func with_weather(code: String, picture: bool) -> String:
	if code.contains("ground_weather") or code.contains("unshaded"):
		return ""
	var bumped := code.contains("NORMAL_MAP =")
	var sieved := code.contains("ALPHA_SCISSOR_THRESHOLD")
	var tail := _TAIL.replace("FLATTEN_POOL", "NORMAL_MAP_DEPTH *= 1.0 - gw_pool;" if bumped else "") \
			.replace("FLATTEN_SNOW", "NORMAL_MAP_DEPTH *= 1.0 - gw_white * 0.85;" if bumped else "") \
			.replace("BACKLIGHT_SNOW", "BACKLIGHT *= 1.0 - gw_white;" if code.contains("BACKLIGHT =") else "") \
			.replace("FILM_ALPHA", "ALPHA *= (1.0 - gw_white) * (1.0 - 0.7 * gw_pool);" if picture else "") \
			.replace("SIEVE", """// Leaves let part of the rain and the snow through: the map sees them with holes
	if ((CAMERA_VISIBLE_LAYERS & 67108864u) != 0u && ground_weather_kind.w > 0.0) {
		vec3 gw_s = (ground_weather_earth * INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		ALPHA *= step(ground_weather_kind.w, gw_hash(floor(gw_s.xy * 3.0) + floor(gw_s.z * 3.0) * 31.0).x);
	}""" if sieved else "")
	return TileMaterials.insert(code, HEAD + _FRAGMENT_HEAD, tail)
