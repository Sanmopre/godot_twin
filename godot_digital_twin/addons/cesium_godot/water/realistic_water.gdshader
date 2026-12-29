// Realistic water with traced and simple reflection and refraction (V2)
// by smallcableboi, CC0 (public domain):
// https://godotshaders.com/shader/realistic-water-with-traced-and-simple-reflection-and-refraction-v2/
//
// Adapted for tileset water surfaces (Cesium3DTileset.water_material). Changes from the original:
// - Texture coordinates come from the mesh UV (metres east/north of the layer's origin, continuous
//   across tiles) instead of the world position: the world origin follows the camera here, so
//   world-space UVs would slide as the camera moves.
// - The tangent frame is built from screen-space derivatives of the UV: tiles have no tangents.
// - Rivers: the waves move along the flow direction in UV2 (two-phase flow map). UV2 = (0, 0) on lakes.
// - water_colour / water_colour_mix: a lit body colour over the refraction, for tiles without a bed (the
//   terrain is 0.3 m under the surface there, so depth cannot colour the water).
// - Water with a bed (tiler: COLOR alpha below 1, the share of the bed the water hides): the colour comes from the real
//   depth. The bed shows through at the shore and fades with `turbidity`; from far away the depth of the vertices is used.
// - White water: where a river falls (length of UV2 above 1) foam runs with the flow.
// - edge_effect switches the depth-based shore foam/fade off by default, for the same reason.
// - height displacement is off by default (water tiles are not finely subdivided).
shader_type spatial;
render_mode world_vertex_coords, cull_disabled, depth_draw_always;

uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap_anisotropic, repeat_disable;
group_uniforms colours;
// Seconds on the clock that several computers share (Ocean.shared_time); negative: TIME.
uniform float shared_time = -1.0;

float clock() {
	return shared_time < 0.0 ? TIME : shared_time;
}
uniform vec3 absorptioncolour : source_color = vec3(0.55, 0.78, 0.82);
uniform float absorptionmultiplier = 1.0;
/// Lit colour of the water body, mixed over the refraction.
uniform vec3 water_colour : source_color = vec3(0.05, 0.17, 0.21);
uniform float water_colour_mix : hint_range(0.0, 1.0, 0.01) = 0.85;

group_uniforms depth;
/// Share of the bed that a metre of water hides: 1 - exp(-turbidity). x: lakes and reservoirs, y: rivers.
uniform vec2 turbidity = vec2(0.45, 0.9);
/// Lit colour of deep and of shallow water in lakes and reservoirs, and of rivers.
uniform vec3 deep_colour : source_color = vec3(0.09, 0.21, 0.25);
uniform vec3 shallow_colour : source_color = vec3(0.22, 0.35, 0.31);
uniform vec3 river_colour : source_color = vec3(0.24, 0.30, 0.21);
/// What a metre of river water leaves of the light from the bed (lakes: absorptioncolour).
uniform vec3 river_absorption : source_color = vec3(0.88, 0.88, 0.76);
/// Between these distances (m) the depth of the vertices takes over from the depth on the screen, which follows the terrain's level of detail.
uniform vec2 depth_far = vec2(1500.0, 4000.0);
uniform vec3 foam_colour : source_color = vec3(0.86, 0.88, 0.87);

group_uniforms material;
uniform float AirIOR = 1.0;
uniform float IOR = 1.33;

group_uniforms textures;
uniform vec2 sampler1speed = vec2(0.02, 0.0);
uniform vec2 sampler2speed = vec2(0.0, 0.02);
uniform float samplermix : hint_range(0.0, 1.0, 0.1) = 0.5;
uniform vec2 samplerscale = vec2(0.1);
uniform sampler2D normal1tex : filter_linear_mipmap_anisotropic, hint_normal;
uniform sampler2D normal2tex : filter_linear_mipmap_anisotropic, hint_normal;
uniform float normalstrength : hint_range(0.0, 5.0, 0.01) = 1.0;
uniform sampler2D height1tex : filter_linear_mipmap_anisotropic;
uniform sampler2D height2tex : filter_linear_mipmap_anisotropic;
uniform float heightstrength : hint_range(0.0, 5.0, 0.01) = 0.0;
uniform sampler2D edge1tex : filter_linear_mipmap_anisotropic;
uniform sampler2D edge2tex : filter_linear_mipmap_anisotropic;

group_uniforms flow;
/// Speed of the waves along the river (m/s), using the flow direction in UV2.
uniform float flow_speed = 0.8;
/// Length of one flow-map phase (s).
uniform float flow_cycle = 4.0;

varying vec2 position;
varying vec3 wposition;
varying vec2 metres; // UV: metres east, north
varying vec2 flow;   // UV2: flow direction, length 1 + share of white water; (0, 0) on standing water
varying float cover; // COLOR alpha: share of the bed the water hides there; 1 without a bed

group_uniforms refraction;
uniform int refraction_type : hint_enum("None", "Simple", "Traced") = 1;
uniform float simple_refraction_amount = 0.1;
uniform float traced_refraction_far_clip = 50.0;
uniform int traced_refraction_steps : hint_range(64, 1024, 16) = 512;

group_uniforms edge;

uniform bool edge_effect = false;
uniform float edge_size : hint_range(0.01, 0.5, 0.01) = 0.1;
uniform bool foam_or_fade = false;

uniform sampler2D DEPTH_TEXTURE : hint_depth_texture, filter_linear_mipmap, repeat_disable;

group_uniforms screen_space_reflection;

uniform int ssr_type : hint_enum("None", "Simple", "Traced") = 2;
uniform float traced_ssr_far_clip = 50.0;
uniform int traced_ssr_steps : hint_range(64, 1024, 16) = 512;
uniform float ssr_screen_fade : hint_range(0.01, 0.5, 0.01) = 0.05;

float schlickfresnel(float ior1, float ior2, vec3 view, vec3 norm) {
	float incident = dot(view, norm);
	float reflectance = ((ior2 - ior1)/(ior2 + ior1)) * ((ior2 - ior1)/(ior2 + ior1));
	float fresnelincident = reflectance + (1.0 - reflectance) * pow(1.0 - cos(incident), 5.0);
	return clamp(fresnelincident / incident, 0.0, 1.0);
}

void vertex() {
	metres = UV;
	flow = UV2;
	cover = COLOR.a;
	position = metres;
	UV = metres * samplerscale + (sampler1speed * clock());
	UV2 = metres * samplerscale + (sampler2speed * clock());
	float height = mix(texture(height1tex, UV),texture(height2tex, UV2),samplermix).x;
	VERTEX.y += (height - 0.5) * heightstrength;
	wposition = VERTEX;
}

float snells_window(vec3 normal, vec3 view, float ior) {
	float cos_theta = dot(normal, view);
	return step(sqrt(1.0 - cos_theta * cos_theta) * ior, 1.0);
}

float linear_depth(float nonlinear_depth, mat4 inv_projection_matrix) {
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		nonlinear_depth = nonlinear_depth * 2.0 - 1.0;
	#endif
	return 1.0 / (nonlinear_depth * inv_projection_matrix[2].w + inv_projection_matrix[3].w);
}

float nonlinear_depth(float linear_depth, mat4 inv_projection_matrix) {
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		linear_depth = linear_depth * 0.5 + 0.5;
	#endif
	return (1.0 / linear_depth - inv_projection_matrix[3].w) / inv_projection_matrix[2].w;
}

vec2 view2uv(vec3 position_view_space, mat4 proj_m)
{
	vec4 position_clip_space = proj_m * vec4(position_view_space.xyz, 1.0);
	vec2 position_ndc = position_clip_space.xy / position_clip_space.w;
	return position_ndc.xy * 0.5 + 0.5;
}

float remap(float x, float min1, float max1, float min2, float max2) {
	return ((x - min1) / (max1 - min1) + min2) * (max2 - min2);
}
float remap1(float x, float min1, float max1) {
	return (x - min1) / (max1 - min1);
}

float edge_fade(vec2 uv, float size) {
	float x1 = clamp(remap1(uv.x, 0.0, size), 0.0, 1.0);
	float x2 = clamp(remap1(uv.x, 1.0, 1.0 - size), 0.0, 1.0);
	float y1 = clamp(remap1(uv.y, 0.0, size), 0.0, 1.0);
	float y2 = clamp(remap1(uv.y, 1.0, 1.0 - size), 0.0, 1.0);
	return x1*x2*y1*y2;
}

void refraction(vec3 normal, vec3 vertex, vec2 normmap, bool reverse, mat4 projection_matrix, vec3 tangent, vec3 binormal, vec2 screen_uv, vec2 viewport_size, inout vec3 emission) {
	vec3 view = normalize(-vertex);
	mat4 inv_proj_mat = inverse(projection_matrix);
	if (refraction_type == 2) {

		vec3 refracted = refract(view, normal, AirIOR / -IOR);
		if (reverse) {
			refracted = refract(view, normal, -IOR / AirIOR);
		}
		vec3 pos = vertex;
		float dist = 0.0;
		int curstep = 0;
		bool finished = false;
		vec2 uv;
		float currentdepth = -vertex.z;
		float lastdepth1 = -vertex.z;

		while (curstep < traced_refraction_steps) {
			float step_scale = float(curstep + 1) / float(traced_refraction_steps);
			float step_dist = step_scale * step_scale * traced_refraction_far_clip;
			pos += refracted * step_dist;
			dist += step_dist;
			curstep += 1;
			float lastdepth2 = lastdepth1;
			float lastdepth1 = currentdepth;
			currentdepth = -pos.z;
			uv = view2uv(pos, projection_matrix);
			float testdepth = linear_depth(texture(DEPTH_TEXTURE, uv).r, inv_proj_mat);
			if (testdepth < lastdepth2) {
				break;
			}
			if (testdepth < currentdepth) {
				finished = true;
				break;
			}
		}

		vec3 newvolcolour = vec3(1.0);
		if (reverse) {
		} else {
			newvolcolour = pow(absorptioncolour, vec3(dist * absorptionmultiplier));
		}
		emission = newvolcolour * texture(screen, uv).rgb;
	} else if (refraction_type == 1) {

		float lineardepth = linear_depth(texture(DEPTH_TEXTURE, screen_uv).r, inv_proj_mat);
		float selfdepth = -vertex.z;
		float depth_diff = lineardepth - selfdepth;
		float x_mult = viewport_size.y / viewport_size.x;
		vec3 tanx = binormal * (normmap.x - 0.5) * normalstrength * x_mult;
		vec3 tany = tangent * (normmap.y - 0.5) * normalstrength;
		vec2 refracted_uv = screen_uv + (tanx + tany).xy * simple_refraction_amount * depth_diff / lineardepth;
		float newdepth = linear_depth(texture(DEPTH_TEXTURE, refracted_uv).r, inv_proj_mat);
		if (newdepth >= selfdepth) {
			depth_diff = newdepth - selfdepth;
		}
		vec3 newvolcolour;
		if (reverse) {
			newvolcolour = vec3(1.0);
		} else {
			newvolcolour = pow(absorptioncolour, vec3(depth_diff * absorptionmultiplier));
		}
		emission = newvolcolour * texture(screen, refracted_uv).rgb;

		if (newdepth < selfdepth) {
			emission = newvolcolour * texture(screen, screen_uv).rgb;
		}

	} else {
		float lineardepth = linear_depth(texture(DEPTH_TEXTURE, screen_uv).r, inv_proj_mat);
		float selfdepth = -vertex.z;
		float depth_diff = lineardepth - selfdepth;
		vec3 newvolcolour;
		if (reverse) {
			newvolcolour = vec3(1.0);
		} else {
			newvolcolour = pow(absorptioncolour, vec3(depth_diff * absorptionmultiplier));
		}
		emission = newvolcolour * texture(screen, screen_uv).rgb;
	}
}

void reflection(vec3 normal, vec3 vertex, mat4 projection_matrix, inout vec3 emission, inout float specular) {
	vec3 view = normalize(-vertex);
	mat4 inv_proj_mat = inverse(projection_matrix);
	if (ssr_type == 2) {
		vec3 reflected = -reflect(view, normal);
		vec3 pos = vertex;
		int curstep = 0;
		bool finished = false;
		vec2 uv;
		float currentdepth = -vertex.z;
		float lastdepth1 = -vertex.z;
		while (curstep < traced_ssr_steps) {
			float step_scale = float(curstep + 1) / float(traced_ssr_steps);
			float step_dist = step_scale * step_scale * traced_ssr_far_clip;
			pos += reflected * step_dist;
			curstep += 1;
			float lastdepth2 = lastdepth1;
			float lastdepth1 = currentdepth;
			currentdepth = -pos.z;
			uv = view2uv(pos, projection_matrix);
			if (!(uv.x < 1.0 && uv.y < 1.0 && uv.x > 0.0 && uv.y > 0.0)) {
				break;
			}
			float testdepth = linear_depth(texture(DEPTH_TEXTURE, uv).r, inv_proj_mat);
			if (testdepth < lastdepth2) {
				break;
			}
			if (testdepth < currentdepth) {
				finished = true;
				break;
			}
		}
		if (finished && currentdepth < traced_ssr_far_clip * 0.99) {
			specular *= 1.0 - edge_fade(uv, ssr_screen_fade);
			emission += texture(screen, uv).xyz * schlickfresnel(1.0, 1.33, view, normal) * edge_fade(uv, ssr_screen_fade);
		}
	} else if (ssr_type == 1) {
		vec3 reflected = -reflect(view, normal);
		if (reflected.z < 0.0) {
			vec2 uv = view2uv(reflected, projection_matrix);
			float testdepth = texture(DEPTH_TEXTURE, uv).r;

			if (testdepth > 0.0) {
				specular *= 1.0 - edge_fade(uv, ssr_screen_fade);
				emission += texture(screen, uv).xyz * schlickfresnel(1.0, 1.33, view, normal) * edge_fade(uv, ssr_screen_fade);
			}
		}
	}

}

/// Blend of the two scrolling normal textures at p (metres).
vec2 sample_normal(vec2 p) {
	vec2 uv1 = p * samplerscale + sampler1speed * clock();
	vec2 uv2 = p * samplerscale + sampler2speed * clock();
	return mix(texture(normal1tex, uv1), texture(normal2tex, uv2), samplermix).xy;
}

void fragment() {

	vec3 onorm = NORMAL;

	// Tangent frame along UV (east, north), from screen-space derivatives (view space)
	vec3 dp1 = dFdx(VERTEX);
	vec3 dp2 = dFdy(VERTEX);
	vec2 duv1 = dFdx(metres);
	vec2 duv2 = dFdy(metres);
	vec3 dp2perp = cross(dp2, NORMAL);
	vec3 dp1perp = cross(NORMAL, dp1);
	vec3 tangent = dp2perp * duv1.x + dp1perp * duv2.x;
	vec3 binormal = dp2perp * duv1.y + dp1perp * duv2.y;
	float frame_scale = inversesqrt(max(max(dot(tangent, tangent), dot(binormal, binormal)), 1e-20));
	tangent *= frame_scale;
	binormal *= frame_scale;

	vec2 normmap;
	float white = 0.0; // foam
	if (dot(flow, flow) > 0.25) {
		// Rivers: two phases offset along the flow, crossfaded, so the pattern moves
		// downstream without stretching over time
		float t0 = fract(clock() / flow_cycle);
		float t1 = fract(clock() / flow_cycle + 0.5);
		float rush = clamp(length(flow) - 1.0, 0.0, 1.0);
		vec2 dir = normalize(flow) * flow_speed * (1.0 + 2.0 * rush) * flow_cycle;
		float w = abs(t0 * 2.0 - 1.0);
		normmap = mix(sample_normal(metres - dir * t0), sample_normal(metres - dir * t1 + vec2(17.3, 5.1)), w);
		if (rush > 0.01) {
			// patches a few metres wide, frayed by finer ones
			vec2 grain = mix(sample_normal((metres - dir * t0) * 3.0), sample_normal((metres - dir * t1) * 3.0 + vec2(3.1, 9.7)), w);
			float ragged = 0.5 + (normmap.x + normmap.y - 1.0) * 1.1 + (grain.x + grain.y - 1.0) * 0.7;
			float least = mix(0.8, 0.4, rush);
			white = smoothstep(least - 0.1, least + 0.35, ragged) * smoothstep(0.0, 0.15, rush) * 0.9;
			normmap = mix(normmap, 0.5 + (normmap - 0.5) * 2.5, rush);
		}
	} else {
		normmap = sample_normal(metres);
	}
	NORMAL += tangent * (normmap.x - 0.5) * normalstrength;
	NORMAL += binormal * (normmap.y - 0.5) * normalstrength;
	NORMAL = normalize(NORMAL);

	ROUGHNESS = 0.05;
	METALLIC = 0.0;
	ALBEDO = vec3(0.0);
	if (FRONT_FACING) {
		float fres = clamp(schlickfresnel(AirIOR, IOR, VIEW, NORMAL), 0.0, 1.0);

		float lineardepth = linear_depth(texture(DEPTH_TEXTURE, SCREEN_UV).r, INV_PROJECTION_MATRIX);
		float selfdepth = -VERTEX.z;
		float depth_diff = lineardepth - selfdepth;
		// REFRACTION

		refraction(NORMAL, VERTEX, normmap, false, PROJECTION_MATRIX, tangent, binormal, SCREEN_UV, VIEWPORT_SIZE, EMISSION);
		EMISSION *= 1.0 - fres;
		float hides = water_colour_mix;
		vec3 body = water_colour;
		if (cover < 0.995) {
			bool river = dot(flow, flow) > 0.25;
			float murk = river ? turbidity.y : turbidity.x;
			float from_above = clamp(dot(onorm, VIEW), 0.0, 1.0);
			// depth straight down, then the way the light bent into the water takes through it
			float depth = max(depth_diff, 0.0) * length(VERTEX) / selfdepth * from_above;
			float below = sqrt(1.0 - (1.0 - from_above * from_above) / (IOR * IOR));
			float seen = 1.0 - exp(-murk * depth / below);
			hides = mix(seen, cover, smoothstep(depth_far.x, depth_far.y, length(VERTEX)));
			if (river) {
				EMISSION *= pow(river_absorption / absorptioncolour, vec3(clamp(depth_diff * absorptionmultiplier, 0.0, 8.0)));
			}
			body = river ? river_colour : mix(shallow_colour, deep_colour, smoothstep(0.3, 1.0, hides));
		}
		// The water's own colour, lit, over what shows through it
		EMISSION *= 1.0 - hides;
		ALBEDO = body * hides * (1.0 - fres);
		// SSR
		reflection(NORMAL, VERTEX, PROJECTION_MATRIX, EMISSION, SPECULAR);
		if (white > 0.0) {
			ALBEDO = mix(ALBEDO, foam_colour, white);
			EMISSION *= 1.0 - white;
			ROUGHNESS = mix(ROUGHNESS, 0.9, white);
		}
		// EDGE EFFECT

		float distfromedge = depth_diff * dot(normalize(NORMAL), normalize(-VERTEX)) / VIEW.z;
		if (edge_effect && distfromedge < edge_size) {
			distfromedge /= edge_size;
			if (foam_or_fade) {
				ALPHA = distfromedge;
			} else {
				float edgetex = mix(texture(edge1tex, UV).r, texture(edge2tex, UV2).r, samplermix);
				if (edgetex > distfromedge) {
					ALBEDO = vec3(1.0);
					ROUGHNESS = 1.0;
					METALLIC = 1.0;
					EMISSION = vec3(0.0);
					NORMAL = onorm;
				}
			}
		} else {
			ALPHA = 1.0;
		}

	} else {

		// SNELLS WINDOW
		float window = dot(refract(VIEW, NORMAL, IOR / AirIOR), -NORMAL);

		if (window >= 1.00) {
			SPECULAR = 0.0;
			refraction(NORMAL, VERTEX, normmap, true, PROJECTION_MATRIX, tangent, binormal, SCREEN_UV, VIEWPORT_SIZE, EMISSION);
		} else if (window <= 0.0) {
			// SSR

			reflection(NORMAL, VERTEX, PROJECTION_MATRIX, EMISSION, SPECULAR);

		} else {
			SPECULAR *= clamp(1.0 - window, 0.0, 1.0);

			refraction(NORMAL, VERTEX, normmap, true, PROJECTION_MATRIX, tangent, binormal, SCREEN_UV, VIEWPORT_SIZE, EMISSION);
			EMISSION *= window;
			// SSR

			reflection(NORMAL, VERTEX, PROJECTION_MATRIX, EMISSION, SPECULAR);
		}

	}
	ALPHA = clamp(ALPHA, 0.0, 1.0);
}
