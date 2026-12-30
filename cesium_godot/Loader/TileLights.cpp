#include "Loader/TileLights.h"

#include <godot_cpp/classes/shader_material.hpp>

namespace tile_loader {

namespace {

/// Away from the Earth at a point of a tile (its vertices are relative to the anchor, in ECEF axes).
glm::dvec3 up_at(const glm::dvec3& anchorEcef, const Vector3& point) {
	return CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(anchorEcef + glm::dvec3(point.x, point.y, point.z));
}

/// Light sprites: a light point per lamp, a quad facing the camera with a glow falling off from the centre, drawn
/// additively. Its size and brightness follow the light the lamp sends to the camera (inverse square of the distance,
/// as seen through the view: zooming in brings lamps closer), so near lamps are larger and brighter and far ones
/// smaller and dimmer, and overlapping far lamps add up to no more than their light. Occlusion is tested against the
/// depth buffer at the lamp's centre and just above it, not per pixel: the lamp's own fixture or the pavement in
/// front of it at a grazing view would otherwise cut the point.
const char* const LIGHT_SPRITE_HEADER = R"(shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_disabled, shadows_disabled;
)";
const char* const LIGHT_LAMP_HEADER = R"(shader_type spatial;
render_mode cull_disabled, shadows_disabled;
)";
/// How a lamp looks from where the viewer is, and now: shared by the lamps' shader and the sprites'.
const char* const LIGHT_BEHAVIOUR = R"(
uniform vec3 color : source_color = vec3(1.0);
// The colour seen from below the beam's axis (two_colours), as in a PAPI unit
uniform vec3 color_below : source_color = vec3(1.0);
uniform bool two_colours = false;
// Half the height of the zone where the colours mix (degrees): about 3 minutes of arc in all
uniform float colour_transition = 0.025;
// Horizontal and vertical half angles (degrees) at which the light has fallen to half; 0: all directions
uniform vec2 beam = vec2(0.0);
// Period, time lit in it, phase (s); period 0: steady
uniform vec3 flash = vec3(0.0);
uniform float flash_time = 0.0;
// Haze and fog (1/m)
uniform float extinction = 0.0;

// The angle of `v` above the horizontal (degrees)
float elevation(vec3 v, vec3 up) {
	return degrees(asin(clamp(dot(v, up), -1.0, 1.0)));
}

// Colour (rgb) and share of its full light (a) that a lamp at `position` (view space), whose lens faces `axis`, sends to
// the camera
vec4 lamp_seen(vec3 position, vec3 axis, vec3 up) {
	float distance_m = length(position);
	vec3 to_camera = -position / max(distance_m, 0.001);
	float above = elevation(to_camera, up) - elevation(axis, up);
	vec3 seen = color;
	if (two_colours) {
		seen = mix(color_below, color, smoothstep(-colour_transition, colour_transition, above));
	}
	float light = exp(-extinction * distance_m);
	if (beam.x > 0.0) {
		vec3 flat_axis = axis - up * dot(axis, up);
		vec3 flat_view = to_camera - up * dot(to_camera, up);
		float turn = length(flat_axis) > 0.001 && length(flat_view) > 0.001
				? degrees(acos(clamp(dot(normalize(flat_axis), normalize(flat_view)), -1.0, 1.0))) : 0.0;
		vec2 off = vec2(turn, above) / beam;
		light *= exp(-0.6931 * dot(off, off)) * smoothstep(-0.02, 0.02, dot(to_camera, axis));
	}
	if (flash.x > 0.0) {
		float t = mod(flash_time - flash.z, flash.x);
		light *= smoothstep(0.0, 0.03, t) * (1.0 - smoothstep(flash.y, flash.y + 0.06, t));
	}
	return vec4(seen, light);
}
)";
/// The lamp itself, near by: dark glass that glows as lamp_seen says. CUSTOM0 = up.
const char* const LIGHT_LAMP_SHADER = R"(
uniform float energy = 4.0;
varying vec4 v_seen;

void vertex() {
	mat3 m = mat3(MODELVIEW_MATRIX);
	v_seen = lamp_seen((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, normalize(m * NORMAL), normalize(m * CUSTOM0.xyz));
}

void fragment() {
	ALBEDO = vec3(0.04);
	ROUGHNESS = 0.15;
	EMISSION = v_seen.rgb * energy * max(v_seen.a, 0.0);
}
)";
/// CUSTOM0 = up, NORMAL = the way the lens faces.
const char* const LIGHT_SPRITE_SHADER = R"(
// Brightness at reference_distance
uniform float energy = 4.0;
// The lamp's light compared with an ordinary one
uniform float intensity = 1.0;
// A lamp is drawn as a light point: at reference_distance it is reference_pixels wide at `energy`. The light it
// sends to the screen falls as distance^-falloff (2 = inverse square; lower keeps far lights visible longer); the
// point's size follows that light as light^size_exponent, between min_pixels and max_pixels, and its brightness
// is what is left (light / area). So nearer lamps grow and brighten, farther ones shrink and dim, and a row of far
// lamps whose points overlap adds up to no more light than the lamps send.
uniform float reference_distance = 600.0;
uniform float reference_pixels = 5.0;
uniform float falloff = 2.0;
uniform float size_exponent = 0.25;
uniform float min_pixels = 2.0;
uniform float max_pixels = 24.0;
// Brightness at most energy times this (very close lamps)
uniform float max_brightness = 6.0;
// The point is never smaller than the lamp's radius times this
uniform float lamp_scale = 1.5;
// Fades out between these distances (m)
uniform float fade_start = 20000.0;
uniform float fade_end = 40000.0;
// Vertical field of view (degrees) the distances are meant for: a narrower view (zoomed in) brings lamps closer
uniform float reference_fov = 75.0;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;

varying vec3 v_center;
varying float v_brightness;
varying vec3 v_color;
varying float v_probe;

void vertex() {
	vec4 c = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float depth = max(-c.z, 0.01);
	float p11 = abs(PROJECTION_MATRIX[1][1]);
	// metres per pixel at the lamp
	float mpp = 2.0 * depth / (p11 * VIEWPORT_SIZE.y);
	float zoom = p11 * tan(radians(reference_fov) * 0.5);
	mat3 m = mat3(MODELVIEW_MATRIX);
	vec4 seen = lamp_seen(c.xyz, normalize(m * NORMAL), normalize(m * CUSTOM0.xyz));
	v_color = seen.rgb;
	float light = max(seen.a * intensity, 1.0e-6) * pow(reference_distance * zoom / depth, falloff);
	float lamp_px = 2.0 * UV2.x * lamp_scale / mpp;
	float size = max(clamp(reference_pixels * pow(light, size_exponent), min_pixels, max_pixels), lamp_px);
	v_brightness = min(light * (reference_pixels * reference_pixels) / (size * size), max_brightness)
			* (1.0 - smoothstep(fade_start, fade_end, depth / zoom));
	v_center = c.xyz;
	v_probe = max(UV2.x * 2.0, 1.5 * mpp);
	if (PROJECTION_MATRIX[3][3] > 0.5) {
		size = 0.0; // an orthogonal camera (maps, captures of the scene) has no distance to size a light point by
	}
	c.xy += (UV * 2.0 - 1.0) * (0.5 * size * mpp);
	POSITION = PROJECTION_MATRIX * c;
}

// Is the scene at view-space point p farther than p (minus a tolerance)?
float clear_at(vec3 p, float tolerance, mat4 proj, mat4 inv_proj) {
	vec4 clip = proj * vec4(p, 1.0);
	vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return 1.0;
	}
	float raw = textureLod(depth_texture, uv, 0.0).r;
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, raw, 1.0);
	float scene = -v.z / v.w;
	return step(-p.z - tolerance, scene);
}

void fragment() {
	// Occlusion: the depth test would let the ground or the lamp's own fixture cut the point; instead the lamp is
	// hidden only if the scene is in front of it at its centre and just above it (on the ground at a grazing view,
	// the pixel of the lamp itself can be the pavement in front of it).
	float tol = v_probe;
	float vis = clear_at(v_center, tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
	vis = max(vis, clear_at(v_center + vec3(0.0, v_probe, 0.0), tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX));
	vis = max(vis, clear_at(v_center + vec3(0.0, 2.0 * v_probe, 0.0), tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX));
	vec2 p = UV * 2.0 - 1.0;
	float glow = max(exp(-5.0 * dot(p, p)) - exp(-5.0), 0.0) / (1.0 - exp(-5.0));
	ALBEDO = v_color * energy * glow * v_brightness * vis;
}
)";

} // namespace

void add_lamp_ups(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces) {
	for (TileSurfaceData& surface : surfaces) {
		if (!surface.hasNormals || surface.materialIndex < 0 || surface.materialIndex >= static_cast<int32_t>(materials.size()) ||
				!materials[surface.materialIndex].behaves()) {
			continue;
		}
		surface.ups.resize(surface.vertices.size() * 3);
		float* out = surface.ups.ptrw();
		for (int64_t i = 0; i < surface.vertices.size(); ++i) {
			const glm::dvec3 up = up_at(anchorEcef, surface.vertices[i]);
			for (int k = 0; k < 3; ++k) {
				*out++ = static_cast<float>(up[k]);
			}
		}
	}
}

void add_light_sprites(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces) {
	const size_t count = surfaces.size();
	for (size_t s = 0; s < count; ++s) {
		const TileSurfaceData& surface = surfaces[s];
		const bool light = surface.materialIndex >= 0 && surface.materialIndex < static_cast<int32_t>(materials.size()) &&
				materials[surface.materialIndex].light;
		if (!light || surface.lightSprites || surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES ||
				surface.vertices.is_empty() || surface.indices.is_empty()) {
			continue;
		}
		const int64_t n = surface.vertices.size();
		const Vector3* v = surface.vertices.ptr();
		const int32_t* idx = surface.indices.ptr();
		std::vector<int32_t> parent(n);
		for (int64_t i = 0; i < n; ++i) {
			parent[i] = static_cast<int32_t>(i);
		}
		auto find = [&](int32_t a) {
			while (parent[a] != a) {
				a = parent[a] = parent[parent[a]];
			}
			return a;
		};
		auto join = [&](int32_t a, int32_t b) {
			a = find(a);
			b = find(b);
			if (a != b) {
				parent[b] = a;
			}
		};
		for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
			join(idx[i], idx[i + 1]);
			join(idx[i], idx[i + 2]);
		}
		std::unordered_map<uint64_t, int32_t> at; // 1 cm cell -> a vertex there
		for (int64_t i = 0; i < n; ++i) {
			auto q = [](real_t x) { return static_cast<uint64_t>(static_cast<int64_t>(std::llround(x * 100.0)) & 0x1FFFFF); };
			const uint64_t key = q(v[i].x) | (q(v[i].y) << 21) | (q(v[i].z) << 42);
			auto [it, added] = at.emplace(key, static_cast<int32_t>(i));
			if (!added) {
				join(it->second, static_cast<int32_t>(i));
			}
		}
		std::unordered_map<int32_t, AABB> lamps; // root -> bounds
		std::unordered_map<int32_t, Vector3> axes; // root -> sum of the normals: the way a lens faces
		std::vector<int32_t> order;
		for (int64_t i = 0; i < n; ++i) {
			const int32_t r = find(static_cast<int32_t>(i));
			auto it = lamps.find(r);
			if (it == lamps.end()) {
				lamps.emplace(r, AABB(v[i], Vector3()));
				order.push_back(r);
			} else {
				it->second.expand_to(v[i]);
			}
			if (surface.hasNormals) {
				axes[r] += surface.normals[i];
			}
		}
		TileSurfaceData sprites;
		sprites.materialIndex = surface.materialIndex;
		sprites.lightSprites = true;
		sprites.hasNormals = true;
		sprites.hasUv0 = true;
		sprites.hasUv1 = true;
		const int64_t lampCount = static_cast<int64_t>(order.size());
		sprites.vertices.resize(lampCount * 4);
		sprites.normals.resize(lampCount * 4);
		sprites.uv0.resize(lampCount * 4);
		sprites.uv1.resize(lampCount * 4);
		sprites.indices.resize(lampCount * 6);
		sprites.ups.resize(lampCount * 4 * 3);
		static const Vector2 corners[4] = { Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1) };
		for (int64_t l = 0; l < lampCount; ++l) {
			const AABB& box = lamps[order[l]];
			const Vector3 centre = box.get_center();
			const glm::dvec3 up = up_at(anchorEcef, centre);
			const Vector3 axis = axes[order[l]];
			const Vector3 normal = axis.length() > 1e-3f ? axis.normalized() : Vector3(up.x, up.y, up.z);
			const real_t radius = MAX(box.size.x, MAX(box.size.y, box.size.z)) * 0.5f;
			for (int c = 0; c < 4; ++c) {
				sprites.vertices.set(l * 4 + c, centre);
				sprites.normals.set(l * 4 + c, normal);
				sprites.uv0.set(l * 4 + c, corners[c]);
				sprites.uv1.set(l * 4 + c, Vector2(radius, 0));
				for (int k = 0; k < 3; ++k) {
					sprites.ups.set((l * 4 + c) * 3 + k, static_cast<float>(up[k]));
				}
			}
			const int32_t b = static_cast<int32_t>(l * 4);
			const int32_t quad[6] = { b, b + 1, b + 2, b, b + 2, b + 3 };
			for (int k = 0; k < 6; ++k) {
				sprites.indices.set(l * 6 + k, quad[k]);
			}
		}
		surfaces.push_back(std::move(sprites));
	}
}

Ref<Shader> create_light_sprite_shader() {
	Ref<Shader> shader;
	shader.instantiate();
	shader->set_code(String(LIGHT_SPRITE_HEADER) + LIGHT_BEHAVIOUR + LIGHT_SPRITE_SHADER);
	return shader;
}

Ref<Shader> create_light_lamp_shader() {
	Ref<Shader> shader;
	shader.instantiate();
	shader->set_code(String(LIGHT_LAMP_HEADER) + LIGHT_BEHAVIOUR + LIGHT_LAMP_SHADER);
	return shader;
}

void update_light_material(Material* material, const TileLightState& state) {
	const double strength = material->get_meta("emissive_strength", 1.0);
	const String group = material->get_meta("light_group", String());
	const double energy = strength * state.energy_of(group.utf8().get_data(), material->get_meta("light_hours", 0));
	if (StandardMaterial3D* standard = Object::cast_to<StandardMaterial3D>(material)) {
		standard->set_emission_energy_multiplier(energy);
	} else if (ShaderMaterial* shaded = Object::cast_to<ShaderMaterial>(material)) {
		shaded->set_shader_parameter("energy", energy);
		shaded->set_shader_parameter("flash_time", state.time);
		shaded->set_shader_parameter("extinction", state.extinction);
	}
}

} // namespace tile_loader
