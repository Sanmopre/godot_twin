// Sea surface: the tileset's sea tiles (tiler water layer, bodies from the OSM coastline) and, near the camera, Ocean's
// wave mesh (instance uniform `wave_mesh`), which replaces the tiles where the shore field knows the sea.
//
// Waves: FFT cascades from fft/ (GodotOceanWaves by 2Retr0, MIT). The pattern is fixed to the Earth: pattern
// coordinates are a Mercator projection scaled to metres at `Ocean.pattern_latitude`, given around the camera as
// `pattern_origin` + `pattern_east` / `pattern_north` * `pattern_scale` and per cascade an offset (its coordinates there
// modulo the cascade's length), so they stay precise in float and are the same in every IG instance.
// The sea tiles' triangles are ~100 m, so on them the waves only shade the surface (normals, foam). The wave mesh
// (nested square rings, finest at the camera) is displaced by them: each ring moves in steps of twice its spacing
// (vertices stay on points fixed to the sea, no swimming) and, towards its outer edge, slides to the next ring's steps
// with its odd vertices onto even ones (geomorphing: no cracks, no popping). Cascades too fine for a ring's spacing
// are left out of its displacement; the displacement fades to nothing near the coast and the mesh's edge, where the
// tiles take over (both test the same region, in the fragment shader, on the undisplaced surface).
// Lighting: the BSDF of GodotOceanWaves' water.gdshader (Atlas GDC 2019: GGX specular, subsurface tint, foam).
//
// Shore waves: `shore_distance` holds the signed distance to the coast (metres, positive on the sea; green: the sea
// tiles' surface height, which the wave mesh sits on, as the tiles' sea is not level) in a square of
// `shore_extent` metres around `shore_center`, with axes `shore_east` / `shore_north` (engine space, updated by Ocean
// every frame). Wave fronts roll towards the coast, steepen, break into foam and end in a swash line at the water's edge.
//
// Ships' wakes: `wake_mask` (WakeField; red: foam, green: slick) in a square of `wake_extent` metres around
// `wake_center`; foam broken up by noise, the slick lighter (bubbles) and smoother than the sea around it.
shader_type spatial;
render_mode cull_disabled, shadows_disabled; // tile winding is inverted: orientation comes from the view

#define MAX_CASCADES 8
#define REFLECTANCE 0.02

group_uniforms colours;
uniform vec3 water_color : source_color = vec3(0.10, 0.15, 0.18);
uniform vec3 foam_color : source_color = vec3(0.86, 0.88, 0.88);
uniform float roughness : hint_range(0.0, 1.0) = 0.2;
uniform float normal_strength : hint_range(0.0, 4.0) = 1.0;
/// Roughness the sea tends to where its waves are too small to see (far away, from altitude): the unresolved
/// slopes become glossy blur instead of sparkle (the cascades have no mipmaps).
uniform float far_roughness : hint_range(0.0, 1.0) = 0.25;

group_uniforms cascades;
uniform vec4 map_scales[MAX_CASCADES]; // per cascade: uv scale (1 / tile length), displacement scale, normal scale
uniform int num_cascades = 0;
uniform sampler2DArray displacements : filter_linear_mipmap, repeat_enable;
uniform sampler2DArray normals : filter_linear_mipmap, repeat_enable; // xy slope, z dhx/dx, w foam

group_uniforms pattern; // set by Ocean every frame
uniform vec3 pattern_origin = vec3(0.0);
uniform vec3 pattern_east = vec3(1.0, 0.0, 0.0);
uniform vec3 pattern_north = vec3(0.0, 0.0, -1.0);
uniform vec2 pattern_scale = vec2(1.0); // pattern metres per metre east, north
uniform vec2 cascade_offsets[MAX_CASCADES];
uniform vec2 noise_offset = vec2(0.0); // pattern coordinates of the origin modulo the noise period (64 km)

group_uniforms wave_mesh; // set by Ocean every frame
uniform bool mesh_active = false;
uniform vec3 mesh_center = vec3(0.0); // engine: the sea surface under the camera
uniform float mesh_height = 0.0; // mesh_center's ellipsoidal height (m); each vertex goes to the tiles' sea height there
uniform vec3 mesh_up = vec3(0.0, 1.0, 0.0);
uniform vec2 mesh_phase = vec2(0.0); // the camera's pattern coordinates modulo the coarsest ring's step
uniform float mesh_spacing = 0.5; // finest ring's vertex spacing (pattern m)
uniform float mesh_radius = 3000.0; // the mesh replaces the tiles within this (m)
/// The displacement grows from nothing at this distance from the coast (m) to full at the second.
uniform vec2 mesh_coast_fade = vec2(15.0, 120.0);
uniform float displacement_strength : hint_range(0.0, 2.0) = 1.0;
uniform float earth_radius = 6371000.0;
instance uniform bool wave_mesh = false;

group_uniforms wakes; // set by Ocean's WakeField: ships' wakes in a square around the camera
uniform bool wake_enabled = false;
uniform sampler2D wake_mask : filter_linear, repeat_disable; // r foam, g smooth slick
uniform vec3 wake_center = vec3(0.0);
uniform vec3 wake_east = vec3(1.0, 0.0, 0.0);
uniform vec3 wake_north = vec3(0.0, 0.0, -1.0);
uniform float wake_extent = 12000.0;

group_uniforms shore;
uniform bool shore_enabled = false;
uniform sampler2D shore_distance : filter_linear, repeat_disable;
uniform vec3 shore_center = vec3(0.0);
uniform vec3 shore_east = vec3(1.0, 0.0, 0.0);
uniform vec3 shore_north = vec3(0.0, 0.0, -1.0);
uniform float shore_extent = 8192.0;
/// How far from the coast the shore waves reach (m).
uniform float shore_width = 160.0;
/// Distance between wave fronts (m).
uniform float shore_spacing = 30.0;
/// Seconds between two wave fronts reaching the coast.
uniform float shore_period = 8.0;
/// Slope of the shore waves (0 = flat), scaled by the sea state.
uniform float shore_slope = 0.35;
/// Width of the swash (foam at the water's edge, m).
uniform float swash_width = 7.0;
/// 0..1, from the wind: calm sea = small shore waves.
uniform float sea_state = 0.5;

varying vec3 v_flat; // engine position on the undisplaced surface
varying vec2 v_p; // pattern coordinates (m) relative to pattern_origin
varying float foam_factor;
varying float fresnel;
varying float wave_height;
varying float sea_roughness;

// --- noise, periodic over 256 cells (the noise scales below repeat every 64 km: noise_offset is modulo that)
float hash(vec2 p) {
	p = mod(p, 256.0);
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

/** Filter weights for a cubic B-spline. */
vec4 cubic_weights(float a) {
	float a2 = a * a;
	float a3 = a2 * a;
	return vec4(-a3 + a2 * 3.0 - a * 3.0 + 1.0, a3 * 3.0 - a2 * 6.0 + 4.0, -a3 * 3.0 + a2 * 3.0 + a * 3.0 + 1.0, a3) / 6.0;
}

/** Bicubic B-spline filtering (GPU Gems 2, ch. 20), as GodotOceanWaves. */
vec4 texture_bicubic(sampler2DArray s, vec3 uvw) {
	vec2 dims = vec2(textureSize(s, 0).xy);
	vec2 dims_inv = 1.0 / dims;
	uvw.xy = uvw.xy * dims + 0.5;
	vec2 fuv = fract(uvw.xy);
	vec4 wx = cubic_weights(fuv.x);
	vec4 wy = cubic_weights(fuv.y);
	vec4 g = vec4(wx.xz + wx.yw, wy.xz + wy.yw);
	vec4 h = (vec4(wx.yw, wy.yw) / g + vec2(-1.5, 0.5).xyxy + floor(uvw.xy).xxyy) * dims_inv.xxyy;
	vec2 w = g.xz / (g.xz + g.yw);
	return mix(mix(texture(s, vec3(h.yw, uvw.z)), texture(s, vec3(h.xw, uvw.z)), w.x),
			mix(texture(s, vec3(h.yz, uvw.z)), texture(s, vec3(h.xz, uvw.z)), w.x), w.y);
}

vec2 pattern_coords(vec3 world) {
	vec3 d = world - pattern_origin;
	return vec2(dot(d, pattern_east), dot(d, pattern_north)) * pattern_scale;
}

/** Shore field at a point: signed distance to the coast (m, positive on the sea) and the sea surface's ellipsoidal
 * height (m); (-1e4, mesh_height) outside the field. */
vec2 shore_sample(vec3 world) {
	vec3 w = world - shore_center;
	vec2 suv = vec2(dot(w, shore_east), -dot(w, shore_north)) / shore_extent + 0.5; // texture v grows southward
	if (!shore_enabled || any(lessThan(suv, vec2(0.002))) || any(greaterThan(suv, vec2(0.998)))) {
		return vec2(-1e4, mesh_height);
	}
	return textureLod(shore_distance, suv, 0.0).rg;
}

float coast_distance(vec3 world) {
	return shore_sample(world).x;
}

/** True where the wave mesh draws the sea instead of the tiles; `margin` (m) grows the region. */
bool in_mesh(vec3 world, float margin) {
	if (!mesh_active) {
		return false;
	}
	vec3 d = world - mesh_center;
	float r = mesh_radius + margin;
	return dot(d, d) < r * r && coast_distance(world) > 2.0 - margin;
}

void vertex() {
	if (wave_mesh) {
		// VERTEX.xz: ring position (pattern m east, north of the camera); UV: ring level, morph (0 inside, 1 at its edge)
		float s = mesh_spacing * exp2(UV.x);
		float morph = UV.y;
		vec2 k = round(VERTEX.xz / s);
		vec2 local = (k - mod(k, 2.0) * morph) * s;
		vec2 step0 = floor(mesh_phase / (2.0 * s)) * 2.0 * s - mesh_phase;
		vec2 step1 = floor(mesh_phase / (4.0 * s)) * 4.0 * s - mesh_phase;
		vec2 pos = (local + mix(step0, step1, morph)) / pattern_scale; // metres east, north
		float r = length(pos);
		vec3 base = mesh_center + pattern_east * pos.x + pattern_north * pos.y - mesh_up * (r * r / (2.0 * earth_radius));
		// the tiles' sea is not level (it follows the geoid, metres across a coast): sit on it, or the beach covers it
		vec2 shore = shore_sample(base);
		base += mesh_up * (shore.y - mesh_height);
		v_flat = base;
		v_p = pattern_coords(base);
		float fade = smoothstep(mesh_coast_fade.x, mesh_coast_fade.y, shore.x)
				* (1.0 - smoothstep(0.6 * mesh_radius, 0.9 * mesh_radius, r)) * displacement_strength;
		vec3 disp = vec3(0.0);
		float spacing = s * (1.0 + morph); // what this vertex resolves
		for (int i = 0; i < num_cascades && fade > 0.0; ++i) {
			vec4 scales = map_scales[i];
			// a cascade needs ~24 vertices per tile length or it would alias (shimmer)
			float w = (1.0 - smoothstep(1.0 / 48.0, 1.0 / 24.0, spacing * scales.x)) * scales.z;
			if (w > 0.0) {
				disp += textureLod(displacements, vec3((v_p + cascade_offsets[i]) * scales.xy, float(i)), 0.0).xyz * w;
			}
		}
		disp *= fade;
		VERTEX = base + pattern_east * disp.x + pattern_north * disp.z + mesh_up * disp.y; // the mesh's transform is identity
		NORMAL = mesh_up;
	} else {
		v_flat = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		v_p = pattern_coords(v_flat);
	}
}

void fragment() {
	if (in_mesh(v_flat, wave_mesh ? 1.0 : -1.0) != wave_mesh) {
		discard; // the tiles leave the mesh's region to it, the mesh draws nothing outside it (they overlap by 2 m)
	}
	vec2 p = v_p;
	float map_size = float(textureSize(normals, 0).x);
	vec2 fw = fwidth(p);
	float footprint = max(fw.x, fw.y); // metres per pixel

	// --- open sea: FFT cascades (slope and foam). Each cascade fades out where a pixel covers more than ~1.5 of its
	// texels, gradually up to ~3 (beyond it would alias: sparkle, moire, flickering foam); what fades out turns into roughness.
	vec3 gradient = vec3(0.0);
	float height = 0.0;
	float unresolved = 0.0;
	for (int i = 0; i < num_cascades; ++i) {
		vec4 scales = map_scales[i];
		vec3 coords = vec3((p + cascade_offsets[i]) * scales.xy, float(i));
		float texels = footprint * map_size * max(scales.x, scales.y); // texels per pixel
		float keep = 1.0 - smoothstep(0.5, 3.0, texels);
		unresolved += (1.0 - keep) * scales.w;
		if (keep > 0.0) {
			vec4 n = texels < 0.35 ? texture_bicubic(normals, coords) : texture(normals, coords);
			gradient += n.xyw * vec3(scales.ww * keep, keep);
			height += texture(displacements, coords).y * scales.z * keep;
		}
	}
	wave_height = height;
	float foam = smoothstep(0.0, 1.0, gradient.z * 0.75);
	vec2 slope = gradient.xy * normal_strength;
	float total_scale = 0.0;
	for (int i = 0; i < num_cascades; ++i) {
		total_scale += map_scales[i].w;
	}
	sea_roughness = mix(roughness, far_roughness, clamp(unresolved / max(total_scale, 1e-3), 0.0, 1.0) * mix(0.6, 1.0, sea_state));

	// --- shore waves
	if (shore_enabled) {
		vec3 world = v_flat - shore_center;
		vec2 local = vec2(dot(world, shore_east), dot(world, shore_north));
		vec2 suv = vec2(local.x, -local.y) / shore_extent + 0.5; // texture v grows southward
		if (all(greaterThan(suv, vec2(0.002))) && all(lessThan(suv, vec2(0.998)))) {
			float d = abs(texture(shore_distance, suv).r);
			if (d < shore_width) {
				vec2 texel = 1.0 / vec2(textureSize(shore_distance, 0));
				float px = shore_extent * texel.x; // metres per texel
				vec2 dgrad = vec2(abs(texture(shore_distance, suv + vec2(texel.x, 0.0)).r) - abs(texture(shore_distance, suv - vec2(texel.x, 0.0)).r),
						abs(texture(shore_distance, suv - vec2(0.0, texel.y)).r) - abs(texture(shore_distance, suv + vec2(0.0, texel.y)).r)) / (2.0 * px);
				vec2 seaward = length(dgrad) > 1e-4 ? normalize(dgrad) : vec2(0.0);
				vec2 q = p + noise_offset;

				// fronts roll towards the coast; their spacing shrinks a little in shallow water
				float along = value_noise(q * 0.004) * 6.2831853; // phase varies slowly along the coast
				float k = 6.2831853 / (shore_spacing * mix(0.65, 1.0, smoothstep(0.0, shore_width, d)));
				float phase = d * k + TIME * 6.2831853 / shore_period + along;
				float wave = 0.5 + 0.5 * cos(phase);
				float crest = pow(wave, 4.0); // narrow crests, long troughs
				// waves grow towards the coast and die in the swash; fade where a pixel spans a front (moire)
				float zone = smoothstep(shore_width, shore_width * 0.3, d) * smoothstep(0.0, swash_width * 1.5, d);
				float resolve = 1.0 - smoothstep(shore_spacing * 0.15, shore_spacing * 0.5, fwidth(d));
				float amp = zone * resolve * mix(0.35, 1.0, sea_state);
				// slope of h = crest along the seaward direction: dh/dd = -4 wave^3 * 0.5 sin(phase) * k
				float dh_dd = -2.0 * pow(wave, 3.0) * sin(phase) * k * shore_spacing / 6.2831853;
				slope += seaward * dh_dd * shore_slope * amp;
				// breaking foam on the crests near the coast, broken up along the front
				float breakup = smoothstep(0.35, 0.75, value_noise(q * 0.08 + vec2(0.0, TIME * 0.3)));
				float breaking = smoothstep(shore_width * 0.55, swash_width, d);
				foam = max(foam, smoothstep(0.55, 0.95, crest) * breaking * amp * mix(0.5, 1.0, breakup));
				// swash: foam at the water's edge, pulsing with the arriving fronts
				float swash = smoothstep(swash_width, 0.0, d) * (0.65 + 0.35 * cos(TIME * 6.2831853 / shore_period + along));
				foam = max(foam, swash * resolve * mix(0.6, 1.0, value_noise(q * 0.16 + TIME * 0.2)));
			}
		}
	}
	// --- ships' wakes: churned water (foam broken into patches and streaks fixed to the sea, lighter water under it)
	// and the smooth slick the turbulent wake leaves (its small waves damped)
	float aerated = 0.0;
	if (wake_enabled) {
		vec3 w = v_flat - wake_center;
		vec2 wuv = vec2(dot(w, wake_east), -dot(w, wake_north)) / wake_extent + 0.5; // texture v grows southward
		if (all(greaterThan(wuv, vec2(0.001))) && all(lessThan(wuv, vec2(0.999)))) {
			// fading out towards the field's edge (no cut where it ends)
			float wedge = smoothstep(0.0, 0.08, min(min(wuv.x, wuv.y), min(1.0 - wuv.x, 1.0 - wuv.y)));
			vec2 wk = texture(wake_mask, wuv).rg * wedge;
			if (wk.x + wk.y > 0.002) {
				vec2 q = p + noise_offset;
				float breakup = value_noise(q * 0.07) * 0.6 + value_noise(q * 0.29 + vec2(17.0, 3.0)) * 0.4;
				float churn = wk.x * (0.45 + 1.1 * breakup);
				foam = max(foam, smoothstep(0.3, 0.8, churn));
				// the slick shows from afar too: lighter (bubbles) and glossier water, for minutes
				aerated = clamp(max(wk.x * 1.5, wk.y * 1.2), 0.0, 1.0);
				slope *= 1.0 - 0.75 * clamp(wk.y, 0.0, 1.0);
				sea_roughness *= 1.0 - 0.55 * clamp(wk.y, 0.0, 1.0);
			}
		}
	}
	foam_factor = clamp(foam, 0.0, 1.0);

	// --- surface frame. grad_u / grad_v: gradients of the pattern coordinates on the surface (~ unit east / north);
	// slope is d height / d (u, v). The mesh's frame is the local one; the tiles' comes from screen-space derivatives
	// (they carry no tangents, their winding is inverted, and far away the Earth's curvature shows).
	vec3 n;
	vec3 grad_u, grad_v;
	if (wave_mesh) {
		n = normalize((VIEW_MATRIX * vec4(mesh_up, 0.0)).xyz);
		grad_u = (VIEW_MATRIX * vec4(pattern_east, 0.0)).xyz;
		grad_v = (VIEW_MATRIX * vec4(pattern_north, 0.0)).xyz;
	} else {
		vec3 dp1 = dFdx(VERTEX), dp2 = dFdy(VERTEX);
		vec2 du1 = dFdx(p), du2 = dFdy(p);
		vec3 c = cross(dp1, dp2);
		float area = length(c);
		n = area > 1e-12 ? c / area : normalize(NORMAL);
		grad_u = vec3(0.0);
		grad_v = vec3(0.0);
		if (area > 1e-12) {
			vec3 p2 = cross(dp2, n), p1 = cross(n, dp1);
			grad_u = (p2 * du1.x + p1 * du2.x) / area;
			grad_v = (p2 * du1.y + p1 * du2.y) / area;
		}
		n = dot(n, VIEW) < 0.0 ? -n : n; // up = towards the camera (always above the sea)
	}
	vec3 wn = normalize(n - slope.x * grad_u - slope.y * grad_v);
	// keep the reflection above the horizon: steep slopes would mirror the ground of the radiance map (dark patches)
	for (int i = 0; i < 4 && dot(reflect(-VIEW, wn), n) < 0.03; ++i) {
		wn = normalize(mix(wn, n, 0.5));
	}
	NORMAL = wn;

	ALBEDO = mix(mix(water_color, vec3(0.03, 0.11, 0.12), aerated * 0.7), foam_color, foam_factor);
	fresnel = mix(pow(1.0 - dot(VIEW, NORMAL), 5.0 * exp(-2.69 * sea_roughness)) / (1.0 + 22.7 * pow(sea_roughness, 1.5)), 1.0, REFLECTANCE);
	ROUGHNESS = (1.0 - fresnel) * foam_factor + sea_roughness * mix(0.25, 1.0, foam_factor);
	// a lobe reaching under the horizon would blur in the sky's lit ground (khaki sea); from a wave it would only
	// see more sea: near the horizon the reflection narrows (alpha = ROUGHNESS^2 ~ the reflection's elevation)
	float elevation = max(dot(reflect(-VIEW, NORMAL), n), 0.0);
	ROUGHNESS = min(ROUGHNESS, max(sqrt(elevation * 1.5), foam_factor));
	SPECULAR = 0.5;
}

float smith_masking_shadowing(float cos_theta, float alpha) {
	float a = cos_theta / (alpha * sqrt(1.0 - cos_theta * cos_theta));
	float a_sq = a * a;
	return a < 1.6 ? (1.0 - 1.259 * a + 0.396 * a_sq) / (3.535 * a + 2.181 * a_sq) : 0.0;
}

float ggx_distribution(float cos_theta, float alpha) {
	float a_sq = alpha * alpha;
	float d = 1.0 + (a_sq - 1.0) * cos_theta * cos_theta;
	return a_sq / (PI * d * d);
}

void light() {
	vec3 halfway = normalize(LIGHT + VIEW);
	float dot_nl = max(dot(NORMAL, LIGHT), 2e-5);
	float dot_nv = max(dot(NORMAL, VIEW), 2e-5);

	// specular
	float light_mask = smith_masking_shadowing(sea_roughness, dot_nv);
	float view_mask = smith_masking_shadowing(sea_roughness, dot_nl);
	float microfacet = ggx_distribution(dot(NORMAL, halfway), sea_roughness);
	float geometric_attenuation = 1.0 / (1.0 + light_mask + view_mask);
	SPECULAR_LIGHT += fresnel * microfacet * geometric_attenuation / (4.0 * dot_nv + 0.1) * ATTENUATION * LIGHT_COLOR;

	// diffuse with a subsurface tint on the wave crests
	const vec3 sss_modifier = vec3(0.9, 1.15, 0.85);
	float sss_height = max(0.0, wave_height + 2.5) * pow(max(dot(LIGHT, -VIEW), 0.0), 4.0) * pow(0.5 - 0.5 * dot(LIGHT, NORMAL), 3.0);
	float sss_near = 0.5 * pow(dot_nv, 2.0);
	float lambertian = 0.5 * dot_nl;
	DIFFUSE_LIGHT += mix((sss_height + sss_near) * sss_modifier / (1.0 + light_mask) + lambertian, foam_color, foam_factor)
			* (1.0 - fresnel) * ATTENUATION * LIGHT_COLOR;
}
