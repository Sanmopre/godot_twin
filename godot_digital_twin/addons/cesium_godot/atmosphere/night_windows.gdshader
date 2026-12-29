shader_type spatial;
// Lit windows of a facade (NightLights): an additive pass over the facade's own material (its next_pass). The glass
// is a mask NightLights makes from the facade texture (dark, bluish texels, box-filtered to 128 px); each window (cell of `grid` per texture repeat) is lit or not
// by a hash of its cell, its wall and its building (vertex colour), lit_fraction of them. Haze and fog in front dim it.
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled, fog_disabled, skip_vertex_transform;

#include "night_light_areas.gdshaderinc"

uniform sampler2D glass_mask : filter_linear_mipmap, repeat_enable;
uniform vec2 uv_scale = vec2(1.0);
uniform vec2 uv_offset = vec2(0.0);
uniform vec2 grid = vec2(2.0, 2.0);
uniform float lit_fraction = 0.4;
uniform vec3 color = vec3(1.0, 0.68, 0.32);
// Display value of a lit window
uniform float energy = 0.0;
uniform float extinction = 0.0;
// Share of the texture that is glass (measured by NightLights): what a facade too far for its windows to show averages to
uniform float glass_fraction = 0.2;

// Per triangle, not interpolated: the vertex colour varies across a wall (baked shading), and an interpolated seed
// would pick lit or dark per pixel (speckle, flicker)
varying flat vec3 v_seed;
varying flat float v_level; // of the areas the host switches
varying float v_dist;

float hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

void vertex() {
	// Building (vertex colour tint) and wall (normal) of this fragment
	v_seed = floor(COLOR.rgb * 16.0) + round(NORMAL * 2.0) * 17.0;
	v_level = light_area_level((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz);
	vec3 view = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_dist = length(view);
	// A little towards the camera (0.1 %, at least 15 cm): this pass's depth is not bit-identical to the facade's,
	// and would flicker against it (z-fighting); and window panes a few cm in front of the wall (building details)
	// must not hide it
	VERTEX = view - normalize(view) * max(v_dist * 0.001, 0.15);
	NORMAL = normalize((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 uv = UV * uv_scale + uv_offset;
	// 128 texels per repeat, 2 windows: a window is ~64 texels, and less than ~3 pixels from mask level 4.5
	float lod = textureQueryLod(glass_mask, uv).y;
	float glass = texture(glass_mask, uv).r;
	vec2 cell = floor(uv * grid);
	float h = hash(vec3(cell, dot(v_seed, vec3(1.0, 7.0, 13.0))));
	float lit = step(h, lit_fraction);
	float h2 = hash(vec3(cell + 17.0, v_seed.x + v_seed.z));
	// Mostly warm (incandescent, curtains), a few paler ones (LED, TV), each a little dimmer or brighter
	vec3 tint = mix(color, vec3(1.0, 0.85, 0.65), step(0.93, h2)) * mix(0.45, 1.0, fract(h2 * 7.0));
	vec3 near = tint * glass * lit;
	// Windows smaller than a few pixels: their average (else each pixel picks a lit or dark window, and flickers)
	vec3 far = color * 0.72 * glass_fraction * lit_fraction;
	float w = smoothstep(3.5, 5.0, lod);
	ALBEDO = mix(near, far, w) * energy * v_level * exp(-extinction * v_dist);
}
