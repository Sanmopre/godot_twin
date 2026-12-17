extends RefCounted
## GLSL compute shaders for the volumetric clouds, compiled at runtime with RenderingDevice.
##
## The cloud shape (layered noise shaped by a height gradient), the shadow-ray march and
## the adaptive step / temporal accumulation scheme are ported from SunshineClouds2
## (David House, MIT licence, see LICENSE_SunshineClouds2.txt), commit a73a80b:
## `sampleScene`, `sampleLighting` and `main` of SunshineCloudsCompute.glsl.
##
## Changed for a georeferenced globe (see atmosphere.md section 11):
## - the cloud layer is a spherical shell (altitude = distance to the planet centre - R),
##   with ray / shell intersections instead of a flat Y slab;
## - noise is sampled in Earth-fixed space (ECEF axes; per-layer offsets wrapped on the CPU
##   in double precision), so clouds stay put while the floating origin moves;
## - lighting uses the atmosphere's transmittance LUT (sunlight reddened at the cloud's
##   altitude, Earth shadow), its sky-view LUTs for the ambient light, real units times the
##   exposure, and the moon as a second light;
## - haze in front of the clouds comes from the shared aerial-perspective integrator;
## - temporal reprojection goes through an engine -> previous-clip matrix built on the CPU.
##
## Units: engine metres for the march (camera near the origin, +Y up at the georeference
## origin), kilometres for the atmosphere LUT functions.

const AtmosphereShaders := preload("../atmosphere/atmosphere_lut_shaders.gd")

const PARAMS := """
// One volumetric layer (VolumetricClouds packs up to MAX_LAYERS)
struct Layer {
	vec4 band;       // x floor (m), y ceiling (m), z coverage, w density multiplier
	vec4 kind;       // x type (0 cumulus, 1 stratocumulus, 2 stratus), y extinction (1/m), z sharpness, w small noise power
	vec4 off_large;  // xyz wrapped ECEF offset (m), w noise scale (m)
	vec4 off_medium;
	vec4 off_small;
	vec4 xl;         // xy wrapped east/north offset (m), z scale (m)
};

layout(set = 0, binding = 5, std430) restrict readonly buffer CloudParams {
	mat4 inv_projection;
	mat4 cam_to_engine;       // camera transform (engine space); the shadow map's frame in the shadow pass
	mat4 engine_to_prev_clip; // engine point (this frame) -> previous frame's clip space
	mat4 engine_to_ecef;      // rotation only (upper 3x3)
	vec4 east_engine;         // anchor east axis in engine space
	vec4 north_engine;        // anchor north axis in engine space
	vec4 planet;              // x planet radius (m), y origin height (m), z layer count, w step growth per m
	vec4 march;               // x min step, y max step (m), z max steps, w max distance (m)
	vec4 lighting;            // x shadow ray length (m), y shadow steps, z anisotropy, w powder
	vec4 sun;                 // xyz direction, w frame index
	vec4 moon;                // xyz direction, w moon / sun illuminance ratio
	vec4 display;             // x luminance scale, y history weight (0 = reset), z lit ground's glow (per unit sun
	                          // illuminance), w ambient strength
	vec4 sizes;               // xy cloud buffer size, zw full resolution; shadow pass: x map size (texels), y extent (m)
	vec4 cirrus;              // x height (m), y coverage (0 = none), z opacity, w scale (m)
	vec4 cirrus_off;          // xy wrapped east/north offset (m)
	Layer layers[3];
} c;
"""

## Bindings and functions of the cloud shape, shared by the march and the shadow map (after PARAMS).
const SHAPE := """
layout(set = 0, binding = 6) uniform sampler3D noise_large;
layout(set = 0, binding = 7) uniform sampler3D noise_medium;
layout(set = 0, binding = 8) uniform sampler3D noise_small;
layout(set = 0, binding = 9) uniform sampler2D noise_xl;
layout(set = 0, binding = 10) uniform sampler2D height_gradient;

float remap(float v, float a0, float a1, float b0, float b1) {
	return b0 + (v - a0) * (b1 - b0) / max(a1 - a0, 1e-5);
}

// --- Cloud shape (after SunshineClouds2 sampleScene) -------------------------------------
// Height profile of a type (h: 0 base, 1 top): r large-shape weight, g small-noise weight, b coverage-map weight.
vec4 profile(int type, float h) {
	if (type == 0) {
		return textureLod(height_gradient, vec2(h, 0.5), 0.0); // cumulus: SunshineClouds2's gradient
	}
	if (type == 1) {
		return vec4(1.0, 0.75, 0.95, 1.0) * smoothstep(1.0, 0.45, h); // stratocumulus: lumps rounded at the top
	}
	return vec4(1.0, 0.25, 1.0, 1.0); // stratus
}

// Density of layer i at P (engine space), at this altitude (m above the planet radius), 0..1.
float cloud_density(int i, vec3 P, float altitude, float lod) {
	Layer l = c.layers[i];
	float h = (altitude - l.band.x) / (l.band.y - l.band.x);
	if (h <= 0.0 || h >= 1.0) {
		return 0.0;
	}
	int type = int(l.kind.x);
	vec4 g = profile(type, h);
	float edge = type == 2 ? smoothstep(0.0, 0.15, h) * smoothstep(1.0, 0.75, h)
			: min(smoothstep(0.0, 0.1, h), smoothstep(1.0, 0.9, h));
	vec2 en = vec2(dot(P, c.east_engine.xyz), dot(P, c.north_engine.xyz));
	float xl = textureLod(noise_xl, (en + l.xl.xy) / l.xl.z, 0.0).r;
	vec3 e = mat3(c.engine_to_ecef) * P;
	float coverage = l.band.z * 1.01;
	float large = textureLod(noise_large, (e + l.off_large.xyz) / l.off_large.w, 0.0).r;
	float medium = 1.0 - textureLod(noise_medium, (e + l.off_medium.xyz) / l.off_medium.w, 0.0).r;
	if (type == 2) {
		// Stratus: a sheet, broken into rifts below overcast, slightly uneven
		float sheet = mix(xl, large, 0.35);
		float shape = smoothstep(1.0 - coverage - 0.05, 1.0 - coverage + 0.25, sheet);
		return shape * mix(1.0, 1.0 - medium, 0.35) * edge;
	}
	large *= (type == 1 ? mix(0.55, 1.0, xl) : xl) * g.b;
	large = smoothstep(coverage, coverage - 0.1, 1.0 - large * g.r);
	if (large <= 0.0) {
		return 0.0;
	}
	float shape = clamp(remap(medium, 1.0 - large, 1.0, 0.0, 1.0), 0.0, 1.0);
	if (lod > 0.3) {
		float small = textureLod(noise_small, (e + l.off_small.xyz) / l.off_small.w, 0.0).r
				* g.g * pow(1.0 - medium, l.kind.w);
		shape = clamp(remap(shape, small, 1.0, 0.0, 1.0), 0.0, 1.0);
	}
	return shape * edge;
}

float extinction_at(int i, float density) {
	Layer l = c.layers[i];
	return l.kind.y * pow(clamp(density * l.band.w, 0.0, 1.0), l.kind.z);
}

// Extinction (1/m) of every layer at P.
float extinction_all(vec3 P, float altitude, float lod) {
	float sigma = 0.0;
	for (int i = 0; i < int(c.planet.z); i++) {
		if (altitude > c.layers[i].band.x && altitude < c.layers[i].band.y) {
			sigma += extinction_at(i, cloud_density(i, P, altitude, lod));
		}
	}
	return sigma;
}

float top_of_layers() {
	float top = -1e9;
	for (int i = 0; i < int(c.planet.z); i++) {
		top = max(top, c.layers[i].band.y);
	}
	return top;
}

"""

## Cloud shadow map: the sunlight's transmittance through every layer, for points of a square on the plane of the
## lowest cloud base (cam_to_engine: origin at its centre, x and z its axes; sizes.x texels, sizes.y metres a side).
## A point below finds its texel by following the sun up to that plane (AerialPerspectiveEffect, VolumetricClouds).
const SHADOW := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
""" + PARAMS + SHAPE + """
layout(set = 0, binding = 1, r16f) uniform restrict writeonly image2D shadow_map;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	int size = int(c.sizes.x);
	if (id.x >= size || id.y >= size) {
		return;
	}
	vec3 L = normalize(c.sun.xyz);
	if (L.y < 0.02 || int(c.planet.z) == 0) {
		imageStore(shadow_map, id, vec4(1.0));
		return;
	}
	vec2 uv = (vec2(id) + 0.5) / float(size) - 0.5;
	vec3 Q = c.cam_to_engine[3].xyz + c.cam_to_engine[0].xyz * (uv.x * c.sizes.y) + c.cam_to_engine[2].xyz * (uv.y * c.sizes.y);
	float R = c.planet.x;
	vec3 o = Q + vec3(0.0, R + c.planet.y, 0.0);
	float alt0 = length(o) - R;
	float top = top_of_layers();
	float length_up = min((top - alt0) / L.y, 40000.0);
	const int STEPS = 48;
	float dt = length_up / float(STEPS);
	float od = 0.0;
	for (int i = 0; i < STEPS; i++) {
		float t = (float(i) + 0.5) * dt;
		vec3 P = Q + L * t;
		float alt = length(o + L * t) - R;
		od += extinction_all(P, alt, 0.6) * dt;
	}
	imageStore(shadow_map, id, vec4(exp(-od)));
}
"""

## March pass: one invocation per cloud-buffer pixel (reduced resolution).
const MARCH := AtmosphereShaders.COMMON + "#define USE_MULTISCATTERING\n" + AtmosphereShaders.LUT_SAMPLERS \
		+ AtmosphereShaders.AERIAL_SEGMENT + PARAMS + SHAPE + """
layout(set = 0, binding = 1, rgba16f) uniform restrict writeonly image2D out_color;
layout(set = 0, binding = 4) uniform sampler2D depth_texture;
layout(set = 0, binding = 13, rgba32f) uniform restrict writeonly image2D out_data;
layout(set = 0, binding = 14) uniform sampler2D sky_view_lut;
layout(set = 0, binding = 15) uniform sampler2D sky_view_moon_lut;

float henyey_greenstein(float g, float cos_theta) {
	return (1.0 - g * g) / (4.0 * PI * pow(max(1.0 + g * g - 2.0 * g * cos_theta, 1e-4), 1.5));
}

// Near and far intersections with a sphere around the planet centre (o relative to it);
// x = -1 when the sphere is missed.
vec2 sphere_hits(vec3 o, vec3 d, float radius) {
	float b = dot(o, d);
	float cc = dot(o, o) - radius * radius;
	float disc = b * b - cc;
	if (disc < 0.0) {
		return vec2(-1.0, -1.0);
	}
	float s = sqrt(disc);
	return vec2(-b - s, -b + s);
}

// --- Shadow ray towards a light (after SunshineClouds2 sampleLighting) -------------------
// Optical depth from P towards L, quadratic step spacing (dense near the sample); then the layers above the end of
// that ray, one sample each at their middle (other layers' shadows).
float light_optical_depth(vec3 o_centre, vec3 P, vec3 L, float lod) {
	int n = max(int(c.lighting.y * mix(0.5, 1.0, lod)), 2);
	float total = c.lighting.x;
	float od = 0.0;
	float prev_t = 0.0;
	float R = c.planet.x;
	float top = top_of_layers();
	for (int i = 1; i <= n; i++) {
		float f = float(i) / float(n);
		float t = total * f * f;
		float mid = 0.5 * (prev_t + t);
		float alt = length(o_centre + L * mid) - R;
		if (alt > top) {
			return od;
		}
		od += extinction_all(P + L * mid, alt, lod * 0.5) * (t - prev_t);
		prev_t = t;
	}
	float end_alt = length(o_centre + L * total) - R;
	float mu = max(dot(L, normalize(o_centre)), 0.05);
	for (int i = 0; i < int(c.planet.z); i++) {
		Layer l = c.layers[i];
		float mid_alt = 0.5 * (l.band.x + l.band.y);
		if (mid_alt <= end_alt) {
			continue;
		}
		float t_mid = total + (mid_alt - end_alt) / mu;
		od += extinction_at(i, cloud_density(i, P + L * t_mid, mid_alt, 0.0)) * (l.band.y - l.band.x) / mu;
	}
	return od;
}

// Multiple scattering approximation (Wrenninge): octaves of weaker extinction and phase
float scattered_light(float od, float cos_theta) {
	float a = 1.0;
	float b = 1.0;
	float k = 1.0;
	float sum = 0.0;
	for (int i = 0; i < 3; i++) {
		float phase = mix(henyey_greenstein(-0.15 * k, cos_theta), henyey_greenstein(c.lighting.z * k, cos_theta), 0.7);
		sum += b * phase * exp(-od * a);
		a *= 0.25;
		b *= 0.5;
		k *= 0.5;
	}
	return sum;
}

// --- Sky-view LUT lookup (same mapping as the sky shader) --------------------------------
vec2 sky_view_uv(float r, float view_zenith_cos, float light_view_cos) {
	float bottom = p.radii.x;
	float v_horizon = sqrt(max(r * r - bottom * bottom, 0.0));
	float beta = acos(clamp(v_horizon / r, -1.0, 1.0));
	float zenith_horizon_angle = PI - beta;
	float cc = acos(clamp(view_zenith_cos, -1.0, 1.0)) / zenith_horizon_angle;
	cc = 1.0 - sqrt(max(1.0 - cc, 0.0));
	float u = sqrt(clamp(-light_view_cos * 0.5 + 0.5, 0.0, 1.0));
	vec2 size = vec2(textureSize(sky_view_lut, 0));
	return vec2(from_unit_to_sub_uvs(u, size.x), from_unit_to_sub_uvs(cc * 0.5, size.y));
}

// Average sky radiance of the upper hemisphere (relative to the sun's illuminance):
// zenith plus 4 directions at 30 degrees, for the sun- and the moonlit sky.
vec3 sky_ambient(float r) {
	vec3 s = textureLod(sky_view_lut, sky_view_uv(r, 1.0, 0.0), 0.0).rgb * 2.0;
	vec3 m = textureLod(sky_view_moon_lut, sky_view_uv(r, 1.0, 0.0), 0.0).rgb * 2.0;
	for (int i = 0; i < 4; i++) {
		float lv = float(i) / 1.5 - 1.0; // -1, -1/3, 1/3, 1
		s += textureLod(sky_view_lut, sky_view_uv(r, 0.5, lv), 0.0).rgb;
		m += textureLod(sky_view_moon_lut, sky_view_uv(r, 0.5, lv), 0.0).rgb;
	}
	return (s + m * c.moon.w) / 6.0;
}

// Ray-start jitter: interleaved gradient noise (well spread over any 3x3 block, which the
// resolve pass averages), rotated each frame by the golden ratio so that every pixel also
// walks evenly through [0, 1) over time (no fixed lattice once accumulated).
float interleaved_gradient_noise(vec2 pixel, float frame) {
	float ign = fract(52.9829189 * fract(0.06711056 * pixel.x + 0.00583715 * pixel.y));
	return fract(ign + 0.61803399 * mod(frame, 1024.0));
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(c.sizes.xy);
	if (id.x >= size.x || id.y >= size.y) {
		return;
	}
	ivec2 full = ivec2(c.sizes.zw);
	vec2 uv = (vec2(id) + 0.5) / vec2(size);

	// Furthest scene depth under this cloud pixel (reversed Z: smallest value)
	ivec2 block = max(full / size, ivec2(1));
	float depth = 1.0;
	for (int y = 0; y < block.y; y++) {
		for (int x = 0; x < block.x; x++) {
			depth = min(depth, texelFetch(depth_texture, min(id * block + ivec2(x, y), full - 1), 0).r);
		}
	}
	vec4 view_dir = c.inv_projection * vec4(uv * 2.0 - 1.0, 1.0, 1.0);
	vec3 d = normalize(mat3(c.cam_to_engine) * normalize(view_dir.xyz / view_dir.w));
	vec3 ro = c.cam_to_engine[3].xyz;
	float scene_dist = 1e30;
	if (depth > 0.0) {
		vec4 vp = c.inv_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
		scene_dist = length(vp.xyz / vp.w);
	}

	// Planet centre in engine space: below the georeference origin
	float R = c.planet.x;
	vec3 o = ro + vec3(0.0, R + c.planet.y, 0.0); // camera relative to the planet centre
	float r_cam = length(o);
	vec2 h_ground = sphere_hits(o, d, R);
	float t_limit = min(scene_dist, c.march.w);

	// The ray's span in each layer's shell, nearest first
	int count = int(c.planet.z);
	vec2 spans[3];
	int order[3];
	int n_spans = 0;
	for (int i = 0; i < count; i++) {
		float r_floor = R + c.layers[i].band.x;
		float r_ceil = R + c.layers[i].band.y;
		vec2 h_ceil = sphere_hits(o, d, r_ceil);
		vec2 h_floor = sphere_hits(o, d, r_floor);
		float t0 = 1e30;
		float t1 = -1.0;
		if (r_cam < r_floor) {
			// Below the layer: from leaving the floor shell to leaving the ceiling shell
			if (!(h_ground.x > 0.0)) {
				t0 = h_floor.y;
				t1 = h_ceil.y;
			}
		} else if (r_cam < r_ceil) {
			// Inside the layer
			t0 = 0.0;
			t1 = h_floor.x > 0.0 ? h_floor.x : h_ceil.y;
		} else if (h_ceil.x > 0.0) {
			// Above the layer
			t0 = h_ceil.x;
			t1 = h_floor.x > 0.0 ? h_floor.x : h_ceil.y;
		}
		t1 = min(t1, t_limit);
		if (t1 > t0) {
			int k = n_spans;
			while (k > 0 && spans[k - 1].x > t0) {
				spans[k] = spans[k - 1];
				order[k] = order[k - 1];
				k--;
			}
			spans[k] = vec2(t0, t1);
			order[k] = i;
			n_spans++;
		}
	}
	// Cirrus: a sheet at its height
	float t_cirrus = -1.0;
	if (c.cirrus.y > 0.0) {
		vec2 hc = sphere_hits(o, d, R + c.cirrus.x);
		t_cirrus = r_cam < R + c.cirrus.x ? hc.y : hc.x;
		if (h_ground.x > 0.0 && h_ground.x < t_cirrus || t_cirrus > min(scene_dist, 4.0 * c.march.w)) {
			t_cirrus = -1.0;
		}
	}

	vec3 sun = normalize(c.sun.xyz);
	vec3 moon = normalize(c.moon.xyz);
	float cos_sun = dot(d, sun);
	float cos_moon = dot(d, moon);
	float dither = interleaved_gradient_noise(vec2(id), c.sun.w);

	vec3 L = vec3(0.0);
	float T = 1.0;
	float first_hit = 1e30;
	float weight_sum = 0.0;
	float depth_sum = 0.0;

	if (n_spans > 0 || t_cirrus > 0.0) {
		// Ambient: sky above (sky-view LUTs) and light bounced by the ground below, plus its lights' glow
		float r_lut = p.radii.z;
		vec3 amb_top = sky_ambient(r_lut) * c.display.w;
		vec3 ground_e = transmittance_to_top(p.radii.x, sun.y) * max(sun.y, 0.0)
				+ c.moon.w * transmittance_to_top(p.radii.x, moon.y) * max(moon.y, 0.0) + amb_top * PI;
		vec3 amb_bottom = p.albedo.xyz * ground_e / PI * c.display.w + vec3(c.display.z);

		float min_step = c.march.x;
		float max_step = c.march.y;
		int steps_left = int(c.march.z);
		bool cirrus_done = t_cirrus <= 0.0;
		for (int s = 0; s <= n_spans && T > 0.0; s++) {
			float next_start = s < n_spans ? spans[s].x : 1e30;
			if (!cirrus_done && t_cirrus < next_start) {
				// Thin ice sheet: streaks along the wind, lit by the sun above most of the air
				cirrus_done = true;
				vec3 oc = o + d * t_cirrus;
				vec3 P = ro + d * t_cirrus;
				vec2 en = vec2(dot(P, c.east_engine.xyz), dot(P, c.north_engine.xyz)) + c.cirrus_off.xy;
				float streaks = textureLod(noise_xl, en / (c.cirrus.w * vec2(1.0, 0.22)), 0.0).r;
				float detail = textureLod(noise_xl, en / (c.cirrus.w * 0.17) + vec2(0.37, 0.71), 0.0).r;
				float cov = c.cirrus.y;
				float a = smoothstep(1.0 - cov, 1.0 - cov + 0.3, mix(streaks, detail, 0.3)) * c.cirrus.z;
				if (a > 0.0) {
					vec3 up = oc / length(oc);
					float r_km = length(oc) * 0.001;
					vec3 S = amb_top * 0.6 + amb_bottom * 0.4;
					if (ray_sphere(oc * 0.001, sun, p.radii.x) < 0.0) {
						S += transmittance_to_top(r_km, dot(sun, up)) * p.sun_color.xyz * scattered_light(0.0, cos_sun);
					}
					if (c.moon.w > 0.0 && ray_sphere(oc * 0.001, moon, p.radii.x) < 0.0) {
						S += transmittance_to_top(r_km, dot(moon, up)) * p.sun_color.xyz * c.moon.w * scattered_light(0.0, cos_moon);
					}
					L += T * S * a;
					weight_sum += T * a;
					depth_sum += T * a * t_cirrus;
					first_hit = min(first_hit, t_cirrus);
					T *= 1.0 - a;
				}
			}
			if (s == n_spans) {
				break;
			}
			int layer = order[s];
			float t0 = spans[s].x;
			float t1 = spans[s].y;
			float h_floor = c.layers[layer].band.x;
			float h_span = c.layers[layer].band.y - h_floor;
			// Jitter by a whole step at the entry distance (steps grow with distance)
			float t = t0 + dither * max_step * (1.0 + t0 * c.planet.w);
			for (; steps_left > 0 && t < t1; steps_left--) {
				vec3 P = ro + d * t;
				vec3 oc = o + d * t; // relative to the planet centre
				float altitude = length(oc) - R;
				float lod = 1.0 - clamp(t / c.march.w, 0.0, 1.0);
				float growth = 1.0 + t * c.planet.w;
				float dens = cloud_density(layer, P, altitude, lod);
				float step_len = max_step * growth;
				if (dens > 0.0) {
					step_len = mix(max_step, min_step, pow(dens, 0.1)) * growth;
					float sigma = extinction_at(layer, dens);
					if (sigma > 0.0) {
						first_hit = min(first_hit, t);
						vec3 up = oc / length(oc);
						float h01 = clamp((altitude - h_floor) / h_span, 0.0, 1.0);
						vec3 S = mix(amb_bottom, amb_top, sqrt(h01));
						float r_km = length(oc) * 0.001;
						float powder = mix(1.0, 1.0 - exp(-2.0 * sigma * min_step), c.lighting.w);
						// Sun: shadow ray through the clouds, sunlight reddened by the air above
						if (ray_sphere(oc * 0.001, sun, p.radii.x) < 0.0) {
							vec3 e_sun = transmittance_to_top(r_km, dot(sun, up)) * p.sun_color.xyz;
							if (dot(e_sun, e_sun) > 1e-12) {
								S += e_sun * scattered_light(light_optical_depth(oc, P, sun, lod), cos_sun) * powder;
							}
						}
						if (c.moon.w > 0.0 && ray_sphere(oc * 0.001, moon, p.radii.x) < 0.0) {
							vec3 e_moon = transmittance_to_top(r_km, dot(moon, up)) * p.sun_color.xyz * c.moon.w;
							S += e_moon * scattered_light(light_optical_depth(oc, P, moon, lod * 0.5), cos_moon) * powder;
						}
						// Energy-conserving integration over the step (Hillaire 2016)
						float st = exp(-sigma * step_len);
						L += T * S * (1.0 - st);
						float absorbed = T * (1.0 - st);
						weight_sum += absorbed;
						depth_sum += absorbed * t;
						T *= st;
						if (T < 0.01) {
							T = 0.0;
							break;
						}
					}
				}
				t += step_len;
			}
		}
	}

	float alpha = 1.0 - T;
	// Representative cloud distance: opacity-weighted; empty pixels use the first layer's entry, which
	// is smooth across the screen (keeps the reprojection of soft edges stable)
	float entry = n_spans > 0 ? spans[0].x : (t_cirrus > 0.0 ? t_cirrus : 1e30);
	float mean_depth = weight_sum > 1e-5 ? depth_sum / weight_sum : (entry < 1e29 ? entry + 0.5 * c.march.y : 1e30);
	vec3 color = vec3(0.0);
	if (alpha > 0.0) {
		// Haze between the camera and the clouds (the scene behind already carries its own)
		vec3 ok = o * 0.001;
		float dist = mean_depth * 0.001;
		if (dot(ok, ok) > p.radii.y * p.radii.y) {
			float t_enter = ray_sphere(ok, d, p.radii.y);
			if (t_enter >= 0.0 && t_enter < dist) {
				ok += d * t_enter;
				dist -= t_enter;
			} else {
				dist = 0.0;
			}
		}
		vec3 L_ap = vec3(0.0);
		vec3 T_ap = vec3(1.0);
		if (dist > 0.001) {
			integrate_segment(ok, d, dist, sun, vec4(moon, c.moon.w), clamp(int(ceil(dist / 4.0)) + 2, 3, 10), L_ap, T_ap);
		}
		color = (L * T_ap + L_ap * alpha) * c.display.x;
		// Fog layer in front of the clouds (the scene behind already carries it)
		vec3 fs = fog_span(o * 0.001, d, mean_depth * 0.001);
		if (fs.z > 0.0) {
			float tf = exp(-p.fog.x * fs.z);
			vec3 F = fog_radiance(o * 0.001 + d * (0.5 * (fs.x + fs.y)), d, sun, vec4(moon, c.moon.w), 1.0);
			color = color * tf + F * c.display.x * (1.0 - tf) * alpha;
		}
	}
	vec4 current = vec4(color, alpha);
	vec4 data = vec4(first_hit, mean_depth, 0.0, 1.0);
	imageStore(out_color, id, current);
	imageStore(out_data, id, data);
}
"""

## Resolve pass (cloud-buffer resolution): spatial 3x3 average of this frame's march (removes
## the jitter pattern), then temporal accumulation with the reprojected history clipped to
## this frame's neighbourhood (no ghosting or smearing while the camera moves).
const RESOLVE := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
""" + PARAMS + """
layout(set = 0, binding = 0) uniform sampler2D raw_color;
layout(set = 0, binding = 1) uniform sampler2D raw_data;
layout(set = 0, binding = 2) uniform sampler2D history_color;
layout(set = 0, binding = 3) uniform sampler2D history_data;
layout(set = 0, binding = 4, rgba16f) uniform restrict writeonly image2D out_color;
layout(set = 0, binding = 6, rgba32f) uniform restrict writeonly image2D out_data;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(c.sizes.xy);
	if (id.x >= size.x || id.y >= size.y) {
		return;
	}
	// Neighbourhood statistics of this frame (premultiplied colour + alpha)
	// and opacity-weighted first-hit distance (the composite cuts the clouds with it against
	// the scene depth; unfiltered, terrain inside a cloud shows through in the jitter pattern)
	vec4 m1 = vec4(0.0);
	vec4 m2 = vec4(0.0);
	float hit_sum = 0.0;
	float hit_weight = 0.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			ivec2 q = clamp(id + ivec2(x, y), ivec2(0), size - 1);
			vec4 s = texelFetch(raw_color, q, 0);
			m1 += s;
			m2 += s * s;
			float hit = texelFetch(raw_data, q, 0).x;
			if (hit < 1e29 && s.a > 0.0) {
				hit_sum += hit * s.a;
				hit_weight += s.a;
			}
		}
	}
	m1 /= 9.0;
	m2 /= 9.0;
	vec4 sigma = sqrt(max(m2 - m1 * m1, vec4(0.0)));
	vec4 current = m1;
	vec4 data = texelFetch(raw_data, id, 0);
	data.x = hit_weight > 0.0 ? hit_sum / hit_weight : 1e30;
	float mean_depth = data.y;

	float history_weight = c.display.y;
	if (history_weight > 0.0) {
		vec2 uv = (vec2(id) + 0.5) / vec2(size);
		vec4 view_dir = c.inv_projection * vec4(uv * 2.0 - 1.0, 1.0, 1.0);
		vec3 d = normalize(mat3(c.cam_to_engine) * normalize(view_dir.xyz / view_dir.w));
		vec3 ro = c.cam_to_engine[3].xyz;
		vec4 prev_clip = c.engine_to_prev_clip * vec4(ro + d * min(mean_depth, 1e7), 1.0);
		if (prev_clip.w > 0.0) {
			vec2 prev_uv = (prev_clip.xy / prev_clip.w) * 0.5 + 0.5;
			if (all(greaterThanEqual(prev_uv, vec2(0.0))) && all(lessThanEqual(prev_uv, vec2(1.0)))) {
				vec4 hist = textureLod(history_color, prev_uv, 0.0);
				vec4 hist_data = textureLod(history_data, prev_uv, 0.0);
				// Variance clipping: history outside this frame's range is stale
				vec4 lo = m1 - 1.25 * sigma;
				vec4 hi = m1 + 1.25 * sigma;
				hist = clamp(hist, lo, hi);
				current = mix(current, hist, history_weight);
				data.y = mix(mean_depth, hist_data.y, history_weight);
				if (data.x < 1e29 && hist_data.x < 1e29) {
					data.x = mix(data.x, hist_data.x, history_weight);
				}
			}
		}
	}
	imageStore(out_color, id, current);
	imageStore(out_data, id, data);
}
"""

## Composite pass, full resolution: scene * (1 - alpha) + cloud colour, cut by scene depth.
## Before the transparent pass: keeps the opaque depth (the march's), and clears the colour's alpha so that the
## translucent effects leave their coverage in it (blend_mix: a + dst.a (1 - a); IrisFx's cloud masks add the glow).
const PREPARE := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0, rgba16f) uniform restrict image2D color_image;
layout(set = 0, binding = 1) uniform sampler2D depth_texture;
layout(set = 0, binding = 2, r32f) uniform restrict writeonly image2D opaque_depth;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(color_image);
	if (id.x >= size.x || id.y >= size.y) {
		return;
	}
	imageStore(opaque_depth, id, vec4(texelFetch(depth_texture, id, 0).r));
	vec4 color = imageLoad(color_image, id);
	color.a = 0.0;
	imageStore(color_image, id, color);
}
"""

## After the transparent pass: blends the clouds over the scene, cut by the opaque depth. Where a translucent effect
## wrote its depth in front of the opaque surface (IrisFx's cloud masks), the cloud in front of the effect goes over
## it and the cloud behind it shows through it by what the effect leaves uncovered (the colour's alpha). Restores
## the alpha.
const COMPOSITE := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0, rgba16f) uniform restrict image2D color_image;
layout(set = 0, binding = 1) uniform sampler2D cloud_color;
layout(set = 0, binding = 2) uniform sampler2D cloud_data;
layout(set = 0, binding = 3) uniform sampler2D depth_texture;
layout(set = 0, binding = 4, std430) restrict readonly buffer CompositeParams {
	mat4 inv_projection;
	vec4 sizes; // xy full resolution
} k;
layout(set = 0, binding = 5) uniform sampler2D opaque_depth;

// Share of the cloud in front of a surface at this depth (reversed Z, 0 = nothing)
float in_front(float depth, vec2 uv, vec4 data) {
	if (depth <= 0.0) {
		return 1.0;
	}
	vec4 vp = k.inv_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
	float dist = length(vp.xyz / vp.w);
	// Geometry in front of the cloud hides it; partially when it is inside the cloud
	return dist <= data.x ? 0.0 : smoothstep(data.x, max(data.y, data.x + 1.0), dist);
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(k.sizes.xy);
	if (id.x >= size.x || id.y >= size.y) {
		return;
	}
	vec2 uv = (vec2(id) + 0.5) / vec2(size);
	vec4 color = imageLoad(color_image, id);
	float covered = clamp(color.a, 0.0, 1.0);
	color.a = 1.0;
	vec4 cloud = textureLod(cloud_color, uv, 0.0);
	if (cloud.a > 0.0 || cloud.r + cloud.g + cloud.b > 0.0) {
		vec4 data = textureLod(cloud_data, uv, 0.0);
		float opaque = texelFetch(opaque_depth, id, 0).r;
		float depth = texelFetch(depth_texture, id, 0).r;
		float visible = in_front(opaque, uv, data);
		if (depth > opaque) {
			// An effect in front of the opaque surface: the cloud behind it first, through what it leaves uncovered
			float front = min(in_front(depth, uv, data), visible);
			float behind = (visible - front) * (1.0 - covered);
			color.rgb = color.rgb * (1.0 - cloud.a * behind) + cloud.rgb * behind;
			visible = front;
		}
		color.rgb = color.rgb * (1.0 - cloud.a * visible) + cloud.rgb * visible;
	}
	imageStore(color_image, id, color);
}
"""
