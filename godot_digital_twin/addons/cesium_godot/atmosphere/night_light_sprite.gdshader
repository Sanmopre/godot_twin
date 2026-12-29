shader_type spatial;
// Glow sprite of a street lamp (NightLights): a camera-facing quad at each lamp's light (a MultiMesh whose instances
// are the lamps' lights). `size` metres wide near, at least min_pixels wide far: there it dims so the lamp's light
// stays the same, smoothly with distance (no step). The glow falls to exactly 0 inside the quad, so its square never
// shows. Fades out between fade.x and fade.y (m), and with the haze and fog in front (extinction).
// It writes its depth and its glow as alpha: the clouds' composite (after the transparent pass) then keeps the glow
// in front of a cloud behind it, and shows that cloud through it by 1 - alpha (else it paints the cloud over it).
render_mode unshaded, blend_add, depth_draw_always, cull_disabled, shadows_disabled, fog_disabled, skip_vertex_transform;

#include "night_light_areas.gdshaderinc"

uniform vec3 color = vec3(1.0, 0.78, 0.52);
// Display value at the core of a sprite of `size`
uniform float energy = 0.0;
uniform float size = 0.9;
uniform float min_pixels = 4.0;
uniform vec2 fade = vec2(3000.0, 9000.0);
uniform float extinction = 0.0;

varying float v_scale;

void vertex() {
	vec3 centre = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float dist = length(centre);
	// An orthogonal camera (the pictures of BouncedLight) shows all distances at the same size
	float metres_per_pixel = 2.0 * (PROJECTION_MATRIX[3][3] > 0.5 ? 1.0 : dist) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	// Smooth maximum of the two sizes: no kink where the pixel minimum takes over
	float px = min_pixels * metres_per_pixel;
	float s = sqrt(size * size + px * px);
	float dim = (size * size) / (s * s);
	v_scale = energy * dim * (1.0 - smoothstep(fade.x, fade.y, dist)) * exp(-extinction * dist)
			* light_area_level(MODEL_MATRIX[3].xyz);
	// A little towards the camera, so the lamp's own head does not cut it (never past the camera's near side)
	vec3 towards = -normalize(centre) * min(0.6, dist * 0.3);
	VERTEX = centre + towards + vec3(VERTEX.xy * s, 0.0);
}

void fragment() {
	float r2 = dot(UV * 2.0 - 1.0, UV * 2.0 - 1.0);
	// Bright core and soft halo, exactly 0 at the inscribed circle
	float a = (exp(-12.0 * r2) * 0.8 + exp(-3.0 * r2) * 0.2) * smoothstep(1.0, 0.6, r2);
	// blend_add weighs the colour by ALPHA
	ALBEDO = color * v_scale;
	ALPHA = a;
}
