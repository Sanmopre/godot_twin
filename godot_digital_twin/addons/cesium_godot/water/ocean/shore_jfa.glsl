#[compute]
#version 450
// Distance to the coast by jump flooding (Rong & Tan 2006), for ShoreField.
// mode 0: seeds from the coast mask (black = coastline pixels seed themselves), 1: one flood step of `step` pixels,
// 2: signed distance in metres from each pixel to its nearest coast seed (`max_dist` if none): positive where the mask
// is sea (green < 0.5: sea tiles, red 1, coast lines over them red 0), negative elsewhere; and the sea surface's height
// (blue - `height_bias` + `height_ref`), off the sea the height of the sea pixel nearest to the pixel's coast seed.

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D sea_mask; // r < 0.5 = coastline, g < 0.5 = sea, b sea height
layout(rg32f, set = 0, binding = 1) uniform restrict image2D seeds_in;
layout(rg32f, set = 0, binding = 2) uniform restrict writeonly image2D seeds_out;
layout(rg32f, set = 0, binding = 3) uniform restrict writeonly image2D distance_out; // signed distance, sea height

layout(push_constant, std430) uniform Params {
	int mode;
	int step;
	float px_size;
	float max_dist;
	float height_ref;
	float height_bias; // mask blue = height - height_ref + height_bias
} params;

void main() {
	ivec2 size = imageSize(seeds_out);
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	if (id.x >= size.x || id.y >= size.y) {
		return;
	}
	if (params.mode == 0) {
		float sea = texelFetch(sea_mask, id, 0).r;
		imageStore(seeds_out, id, sea > 0.5 ? vec4(-1.0) : vec4(vec2(id), 0.0, 0.0));
	} else if (params.mode == 1) {
		vec2 best = vec2(-1.0);
		float best_d = 1e30;
		for (int y = -1; y <= 1; ++y) {
			for (int x = -1; x <= 1; ++x) {
				ivec2 q = id + ivec2(x, y) * params.step;
				if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) {
					continue;
				}
				vec2 s = imageLoad(seeds_in, q).xy;
				if (s.x < 0.0) {
					continue;
				}
				float d = dot(s - vec2(id), s - vec2(id));
				if (d < best_d) {
					best_d = d;
					best = s;
				}
			}
		}
		imageStore(seeds_out, id, vec4(best, 0.0, 0.0));
	} else {
		vec2 s = imageLoad(seeds_in, id).xy;
		float d = s.x < 0.0 ? params.max_dist : min(length(s - vec2(id)) * params.px_size, params.max_dist);
		vec4 m = texelFetch(sea_mask, id, 0);
		bool sea = m.g < 0.5;
		float h = m.b;
		if (!sea && s.x >= 0.0) {
			// the coast lines are 1.5 px wide over the sea's edge: a sea pixel lies within a few pixels of the seed
			ivec2 c = ivec2(s);
			float best = 1e30;
			h = params.height_bias; // none found: height_ref
			for (int y = -3; y <= 3; ++y) {
				for (int x = -3; x <= 3; ++x) {
					ivec2 q = clamp(c + ivec2(x, y), ivec2(0), size - 1);
					vec4 n = texelFetch(sea_mask, q, 0);
					float dd = float(x * x + y * y);
					if (n.g < 0.5 && dd < best) {
						best = dd;
						h = n.b;
					}
				}
			}
		} else if (!sea) {
			h = params.height_bias;
		}
		imageStore(distance_out, id, vec4(sea ? d : -d, h - params.height_bias + params.height_ref, 0.0, 0.0));
	}
}
