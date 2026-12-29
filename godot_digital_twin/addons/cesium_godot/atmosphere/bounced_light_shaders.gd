extends RefCounted
## Shaders of BouncedLight: the compute passes that turn captures of the surroundings into light probes, and the code
## that is added to the materials of the scene to use them.

## Voxels of each volume and probes (one every PROBE_STEP voxels). There are two volumes: near and far.
const VOXELS := Vector3i(192, 96, 192)
const PROBE_STEP := 2
const PROBES := Vector3i(96, 48, 96)
const VOLUMES := 2
## Orthographic captures per volume: from the sun, from above, and from four sides.
const VIEWS := 6
const VIEW_SIZE := 512
const FACE_SIZE := 512
## Side of a mirror (an octahedral picture of everything around a point), its mipmaps, and how many are kept.
const MIRROR_SIZE := 1024
const MIRROR_MIPS := 6
const MIRRORS := 3
const RAYS := 64
## Distance stored where a capture sees the sky (m).
const SKY_DISTANCE := 20000.0

const _OCT := """
vec2 oct_encode(vec3 d) {
	d /= abs(d.x) + abs(d.y) + abs(d.z);
	vec2 e = d.xz;
	if (d.y < 0.0) {
		e = (1.0 - abs(d.zx)) * vec2(d.x >= 0.0 ? 1.0 : -1.0, d.z >= 0.0 ? 1.0 : -1.0);
	}
	return e * 0.5 + 0.5;
}
"""

## Copies what a capture camera drew: linear colour, and the distance in alpha (along the view, or from the camera).
const CAPTURE := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D color_texture;
layout(set = 0, binding = 1) uniform sampler2D depth_texture;
layout(set = 0, binding = 2, rgba16f) uniform image2DArray target;
layout(push_constant, std430) uniform Push {
	mat4 inv_projection;
	int layer;
	int radial;
	float sky_distance;
	int color; // 1: the colour, 0: the distance
} pc;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(target).xy;
	if (any(greaterThanEqual(id, size))) {
		return;
	}
	vec2 uv = (vec2(id) + 0.5) / vec2(size);
	vec4 before = imageLoad(target, ivec3(id, pc.layer));
	if (pc.color != 0) {
		vec3 c = textureLod(color_texture, uv, 0.0).rgb;
		// A lamp's bulb or the sun in a pane would light the street as a voxel of 1 m
		imageStore(target, ivec3(id, pc.layer), vec4(min(max(c, vec3(0.0)), vec3(16.0)), before.a));
		return;
	}
	float depth = textureLod(depth_texture, uv, 0.0).r;
	float dist = pc.sky_distance;
	if (depth > 0.0) {
		vec4 p = pc.inv_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
		p.xyz /= p.w;
		dist = pc.radial != 0 ? length(p.xyz) : -p.z;
	}
	imageStore(target, ivec3(id, pc.layer), vec4(before.rgb, dist));
}
"""

## Six faces of a cube to an octahedral mirror. Faces: +X, -X, +Y, -Y, +Z, -Z, see FACES in bounced_light.gd.
const MIRROR := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2DArray faces;
layout(set = 0, binding = 1, rgba16f) writeonly uniform image2D target;
const vec3 RIGHT[6] = vec3[6](vec3(0, 0, 1), vec3(0, 0, -1), vec3(1, 0, 0), vec3(-1, 0, 0), vec3(-1, 0, 0), vec3(1, 0, 0));
const vec3 UP[6] = vec3[6](vec3(0, 1, 0), vec3(0, 1, 0), vec3(0, 0, 1), vec3(0, 0, 1), vec3(0, 1, 0), vec3(0, 1, 0));

vec3 oct_decode(vec2 uv) {
	vec2 e = uv * 2.0 - 1.0;
	vec3 d = vec3(e.x, 1.0 - abs(e.x) - abs(e.y), e.y);
	if (d.y < 0.0) {
		d.xz = (1.0 - abs(d.zx)) * vec2(d.x >= 0.0 ? 1.0 : -1.0, d.z >= 0.0 ? 1.0 : -1.0);
	}
	return normalize(d);
}

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(target);
	vec3 d = oct_decode((vec2(id) + 0.5) / vec2(size));
	vec3 a = abs(d);
	int face = a.x >= a.y && a.x >= a.z ? (d.x > 0.0 ? 0 : 1) : a.y >= a.z ? (d.y > 0.0 ? 2 : 3) : (d.z > 0.0 ? 4 : 5);
	float along = max(a.x, max(a.y, a.z));
	vec2 uv = vec2(dot(d, RIGHT[face]), -dot(d, UP[face])) / along * 0.5 + 0.5;
	vec4 c = textureLod(faces, vec3(uv, face), 0.0);
	// The distance from one texel: between a near and a far surface there is nothing in the middle
	ivec2 texel = clamp(ivec2(uv * vec2(textureSize(faces, 0).xy)), ivec2(0), textureSize(faces, 0).xy - 1);
	c.a = texelFetch(faces, ivec3(texel, face), 0).a;
	imageStore(target, id, c);
}
"""

const MIRROR_MIP := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D source;
layout(set = 0, binding = 1, rgba16f) writeonly uniform image2D target;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(target);
	if (any(greaterThanEqual(id, size))) {
		return;
	}
	vec2 t = 1.0 / vec2(textureSize(source, 0));
	vec2 uv = (vec2(id) + 0.5) / vec2(size);
	vec4 c = vec4(0.0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			c += textureLod(source, uv + vec2(x, y) * t, 0.0) * float((2 - abs(x)) * (2 - abs(y)));
		}
	}
	imageStore(target, id, c / 16.0);
}
"""

## Which voxels are empty (seen through by a capture), solid with a known colour (at a surface that one saw), or solid
## unseen: inside a building, or a wall that no capture reached.
const VOXELISE := """#version 450
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 0, binding = 0) uniform sampler2DArray views;
layout(set = 0, binding = 1) uniform sampler2DArray mirrors;
layout(set = 0, binding = 2, rgba16f) writeonly uniform image3D voxels;
struct View {
	vec4 position; // w: 1 = in use
	vec4 right; // divided by the half width; w of the first: what the mirror's colours are multiplied by
	vec4 up;
	vec4 forward;
};
layout(set = 0, binding = 3, std430) readonly buffer Views {
	vec4 corner; // of the volume, w: size of a voxel
	vec4 mirror; // place of the mirror, w: its layer, or -1
	View view[6];
} v;
""" + _OCT + """
void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	float size = v.corner.w;
	vec3 p = v.corner.xyz + (vec3(id) + 0.5) * size;
	bool empty = false;
	// Seen through: this far in front of what a capture saw. Large voxels need less, or they close narrow streets
	float free = size > 2.0 ? -0.1 : -0.5;
	vec4 color = vec4(0.0);
	ivec2 pixels = textureSize(views, 0).xy;
	for (int i = 0; i < 6; i++) {
		if (v.view[i].position.w < 0.5) {
			continue;
		}
		vec3 q = p - v.view[i].position.xyz;
		vec2 at = vec2(dot(q, v.view[i].right.xyz), -dot(q, v.view[i].up.xyz));
		if (any(greaterThan(abs(at), vec2(0.999)))) {
			continue;
		}
		vec4 s = texelFetch(views, ivec3(ivec2((at * 0.5 + 0.5) * vec2(pixels)), i), 0);
		float behind = (dot(q, v.view[i].forward.xyz) - s.a) / size;
		if (behind < free) {
			empty = true;
		} else if (behind < 1.0) {
			color += vec4(s.rgb, 1.0);
		}
	}
	if (v.mirror.w >= 0.0) {
		vec3 q = p - v.mirror.xyz;
		float r = length(q);
		ivec2 side = textureSize(mirrors, 0).xy;
		vec4 s = texelFetch(mirrors, ivec3(min(ivec2(oct_encode(q) * vec2(side)), side - 1), int(v.mirror.w)), 0);
		s.rgb *= v.view[0].right.w;
		// Beyond this a texel is wider than a voxel
		if (r < size * 200.0) {
			float behind = (r - s.a) / size;
			if (behind < free) {
				empty = true;
			} else if (behind < 1.0) {
				color += vec4(s.rgb, 1.0);
			}
		}
	}
	vec4 result = vec4(0.0);
	if (!empty) {
		result = color.a > 0.0 ? vec4(color.rgb / color.a, 1.0) : vec4(0.0, 0.0, 0.0, 0.5);
	}
	imageStore(voxels, id, result);
}
"""

## Solid voxels that no capture saw take the colour of their neighbours, one voxel further each time.
const SPREAD := """#version 450
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 0, binding = 0, rgba16f) readonly uniform image3D source;
layout(set = 0, binding = 1, rgba16f) writeonly uniform image3D target;

void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	vec4 c = imageLoad(source, id);
	if (c.a > 0.25 && c.a < 0.75) {
		ivec3 size = imageSize(source);
		vec4 sum = vec4(0.0);
		for (int i = 0; i < 6; i++) {
			ivec3 o = ivec3(0);
			o[i / 2] = (i & 1) * 2 - 1;
			ivec3 n = clamp(id + o, ivec3(0), size - 1);
			vec4 s = imageLoad(source, n);
			if (s.a > 0.75) {
				sum += vec4(s.rgb, 1.0);
			}
		}
		if (sum.a > 0.0) {
			c = vec4(sum.rgb / sum.a, 1.0);
		}
	}
	imageStore(target, id, c);
}
"""

## Rays from each probe through the voxels. Stored per probe: the mean of the light that surfaces give back (rgb) and of
## the open sky (a), and their means weighted by the ray's x, y and z (four blocks along z).
const TRACE := """#version 450
layout(local_size_x = 4, local_size_y = 4, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler3D near_voxels;
layout(set = 0, binding = 1) uniform sampler3D far_voxels;
layout(set = 0, binding = 2, rgba16f) writeonly uniform image3D probes;
layout(push_constant, std430) uniform Push {
	vec4 near_corner; // w: size of a voxel
	vec4 far_corner;
	int volume;
	int first_slice;
	int probe_step;
	int rays;
} pc;

// 1: hit (color), 0: left the volume at `at`
bool walk(sampler3D voxels, vec4 corner, inout vec3 at, vec3 dir, out vec3 color) {
	ivec3 size = textureSize(voxels, 0);
	vec3 p = (at - corner.xyz) / corner.w;
	ivec3 cell = ivec3(floor(p));
	ivec3 stride = ivec3(sign(dir));
	vec3 inv = 1.0 / max(abs(dir), vec3(1e-6));
	vec3 next = mix(p - vec3(cell), vec3(cell) + 1.0 - p, greaterThan(dir, vec3(0.0))) * inv;
	float t = 0.0;
	color = vec3(0.0);
	for (int i = 0; i < 480; i++) {
		if (any(lessThan(cell, ivec3(0))) || any(greaterThanEqual(cell, size))) {
			break;
		}
		vec4 s = texelFetch(voxels, cell, 0);
		if (s.a > 0.25) {
			color = s.rgb;
			return true;
		}
		if (next.x <= next.y && next.x <= next.z) {
			t = next.x;
			next.x += inv.x;
			cell.x += stride.x;
		} else if (next.y <= next.z) {
			t = next.y;
			next.y += inv.y;
			cell.y += stride.y;
		} else {
			t = next.z;
			next.z += inv.z;
			cell.z += stride.z;
		}
	}
	at += dir * t * corner.w;
	return false;
}

void main() {
	ivec3 probe = ivec3(gl_GlobalInvocationID.xy, gl_GlobalInvocationID.z + pc.first_slice);
	ivec3 count = ivec3(textureSize(near_voxels, 0)) / pc.probe_step;
	if (any(greaterThanEqual(probe, count))) {
		return;
	}
	vec4 corner = pc.volume == 0 ? pc.near_corner : pc.far_corner;
	vec3 p = corner.xyz + (vec3(probe) + 0.5) * float(pc.probe_step) * corner.w;
	ivec3 cell = ivec3((p - corner.xyz) / corner.w);
	float inside = pc.volume == 0 ? texelFetch(near_voxels, cell, 0).a : texelFetch(far_voxels, cell, 0).a;
	vec4 mean[4] = vec4[4](vec4(0.0), vec4(0.0), vec4(0.0), vec4(0.0));
	if (inside > 0.25) {
		mean[0].a = -1.0; // in a wall: takes the light of its neighbours
	} else {
		for (int i = 0; i < pc.rays; i++) {
			float y = 1.0 - (2.0 * float(i) + 1.0) / float(pc.rays);
			float a = float(i) * 2.39996323;
			vec3 dir = vec3(cos(a) * sqrt(1.0 - y * y), y, sin(a) * sqrt(1.0 - y * y));
			vec3 at = p;
			vec3 color;
			bool hit = false;
			if (pc.volume == 0) {
				hit = walk(near_voxels, pc.near_corner, at, dir, color);
			}
			if (!hit) {
				hit = walk(far_voxels, pc.far_corner, at, dir, color);
			}
			vec4 light = hit ? vec4(color, 0.0) : vec4(0.0, 0.0, 0.0, 1.0);
			mean[0] += light;
			mean[1] += light * dir.x;
			mean[2] += light * dir.y;
			mean[3] += light * dir.z;
		}
		for (int i = 0; i < 4; i++) {
			mean[i] /= float(pc.rays);
		}
	}
	for (int i = 0; i < 4; i++) {
		imageStore(probes, ivec3(probe.xy, probe.z + (pc.volume * 4 + i) * count.z), mean[i]);
	}
}
"""

## Probes in walls take the mean of their neighbours in the open, so that surfaces are not lit by the inside of the wall.
const REPAIR := """#version 450
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 0, binding = 0, rgba16f) readonly uniform image3D source;
layout(set = 0, binding = 1, rgba16f) writeonly uniform image3D target;
layout(push_constant, std430) uniform Push {
	int volume;
	int last;
	int pad0;
	int pad1;
} pc;

void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	ivec3 count = ivec3(imageSize(source).xy, imageSize(source).z / 8);
	if (any(greaterThanEqual(id, count))) {
		return;
	}
	ivec3 at = id + ivec3(0, 0, pc.volume * 4 * count.z);
	vec4 mean[4];
	for (int i = 0; i < 4; i++) {
		mean[i] = imageLoad(source, at + ivec3(0, 0, i * count.z));
	}
	if (mean[0].a < 0.0) {
		vec4 sum[4] = vec4[4](vec4(0.0), vec4(0.0), vec4(0.0), vec4(0.0));
		float weight = 0.0;
		for (int z = -1; z <= 1; z++) {
			for (int y = -1; y <= 1; y++) {
				for (int x = -1; x <= 1; x++) {
					ivec3 n = id + ivec3(x, y, z);
					if (any(lessThan(n, ivec3(0))) || any(greaterThanEqual(n, count))) {
						continue;
					}
					n.z += pc.volume * 4 * count.z;
					vec4 first = imageLoad(source, n);
					if (first.a < 0.0) {
						continue;
					}
					float w = 1.0 / float(x * x + y * y + z * z);
					sum[0] += first * w;
					for (int i = 1; i < 4; i++) {
						sum[i] += imageLoad(source, n + ivec3(0, 0, i * count.z)) * w;
					}
					weight += w;
				}
			}
		}
		if (weight > 0.0) {
			for (int i = 0; i < 4; i++) {
				mean[i] = sum[i] / weight;
			}
		} else if (pc.last != 0) {
			mean[0].a = 0.0;
		}
	}
	for (int i = 0; i < 4; i++) {
		imageStore(target, at + ivec3(0, 0, i * count.z), mean[i]);
	}
}
"""

## The probes in use change softly to the new ones, also when the volume has moved (by whole probes).
const BLEND := """#version 450
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
layout(set = 0, binding = 0, rgba16f) readonly uniform image3D before;
layout(set = 0, binding = 1, rgba16f) readonly uniform image3D after;
layout(set = 0, binding = 2, rgba16f) writeonly uniform image3D target;
layout(push_constant, std430) uniform Push {
	ivec4 moved[2]; // per volume; w: 1 = there was one before
	float share;
	float before_scale;
	float pad1;
	float pad2;
} pc;

void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	ivec3 count = ivec3(imageSize(target).xy, imageSize(target).z / 8);
	int block = id.z / count.z;
	ivec4 moved = pc.moved[block / 4];
	ivec3 old = ivec3(id.xy, id.z - block * count.z) + moved.xyz;
	vec4 c = imageLoad(after, id);
	if (moved.w != 0 && all(greaterThanEqual(old, ivec3(0))) && all(lessThan(old, count))) {
		vec4 b = imageLoad(before, ivec3(old.xy, old.z + block * count.z));
		c = mix(b * vec4(vec3(pc.before_scale), 1.0), c, pc.share);
	}
	imageStore(target, id, c);
}
"""

## What every lit material of the scene gets: global uniforms (declared once per shader) and functions ...
const MATERIAL_HEAD := """
global uniform sampler3D bounced_light_probes : filter_linear, repeat_disable;
global uniform sampler2DArray bounced_light_mirrors : filter_linear_mipmap, repeat_disable;
global uniform mat4 bounced_light_frame;
global uniform vec4 bounced_light_near;
global uniform vec4 bounced_light_far;
global uniform vec4 bounced_light_scale;
global uniform mat4 bounced_light_mirror_places;

const vec3 BL_PROBES = vec3(96.0, 48.0, 96.0);

// The light that reaches a surface facing n (rgb: from other surfaces, a: share of the open sky), and the same for r
float bl_volume(vec4 volume, float block, vec3 p, vec3 n, vec3 r, out vec4 for_n, out vec4 for_r) {
	vec3 at = (p - volume.xyz) / volume.w;
	vec3 inside = min(at, BL_PROBES - at) / (BL_PROBES * 0.08);
	float weight = volume.w > 0.0 ? clamp(min(inside.x, min(inside.y, inside.z)), 0.0, 1.0) : 0.0;
	for_n = vec4(0.0);
	for_r = vec4(0.0);
	if (weight > 0.0) {
		at = clamp(at, vec3(0.5), BL_PROBES - 0.5);
		vec3 uvw = vec3(at.xy / BL_PROBES.xy, (at.z + block * BL_PROBES.z) / (BL_PROBES.z * 8.0));
		vec4 mean = textureLod(bounced_light_probes, uvw, 0.0);
		vec4 x = textureLod(bounced_light_probes, uvw + vec3(0.0, 0.0, 0.125), 0.0);
		vec4 y = textureLod(bounced_light_probes, uvw + vec3(0.0, 0.0, 0.25), 0.0);
		vec4 z = textureLod(bounced_light_probes, uvw + vec3(0.0, 0.0, 0.375), 0.0);
		for_n = max(mean + 2.0 * (x * n.x + y * n.y + z * n.z), vec4(0.0));
		for_r = max(mean + 2.0 * (x * r.x + y * r.y + z * r.z), vec4(0.0));
		for_n.a = min(for_n.a, 1.0);
		for_r.a = min(for_r.a, 1.0);
	}
	return weight;
}

vec2 bl_oct(vec3 d) {
	d /= abs(d.x) + abs(d.y) + abs(d.z);
	vec2 e = d.xz;
	if (d.y < 0.0) {
		e = (1.0 - abs(d.zx)) * vec2(d.x >= 0.0 ? 1.0 : -1.0, d.z >= 0.0 ? 1.0 : -1.0);
	}
	return e * 0.5 + 0.5;
}

float bl_mirror_distance(vec3 q, int layer) {
	vec2 at = bl_oct(q) * 1024.0 - 0.5;
	vec4 d = textureGather(bounced_light_mirrors, vec3((floor(at) + 1.0) / 1024.0, float(layer)), 3);
	vec2 f = fract(at);
	float low = min(min(d.x, d.y), min(d.z, d.w));
	float high = max(max(d.x, d.y), max(d.z, d.w));
	// Smooth along a surface; at its edge the nearest texel (in between there is nothing)
	if (high - low < 0.08 * low) {
		return mix(mix(d.w, d.z, f.x), mix(d.x, d.y, f.x), f.y);
	}
	return f.y < 0.5 ? (f.x < 0.5 ? d.w : d.z) : (f.x < 0.5 ? d.x : d.y);
}

// Follows a reflected ray through what mirror `layer` saw. rgb: the light met, weighted; a: how much of the ray met
// something. Returns how sure that is (the rest: the ray went behind something). Where it goes behind an edge, what is
// there is taken for less and less, and softer: a hard switch would show as ragged patches.
float bl_mirror(int layer, vec4 place, vec3 p, vec3 dir, float lod, out vec4 color) {
	vec3 o = p - place.xyz;
	color = vec4(0.0);
	bool was_open = false;
	float before = 0.0;
	float t = 0.2;
	for (int i = 0; i < 72; i++) {
		vec3 q = o + dir * t;
		bool open = length(q) < bl_mirror_distance(q, layer);
		if (!open && was_open) {
			float a = before;
			float b = t;
			for (int k = 0; k < 6; k++) {
				float m = (a + b) * 0.5;
				vec3 qm = o + dir * m;
				if (length(qm) < bl_mirror_distance(qm, layer)) {
					a = m;
				} else {
					b = m;
				}
			}
			vec3 qb = o + dir * b;
			float off = length(qb) - bl_mirror_distance(qb, layer);
			float slack = 0.35 + 0.03 * b;
			float w = (1.0 - smoothstep(slack * 0.5, slack * 5.0, off)) * (1.0 - color.a);
			float soft = lod + 3.5 * smoothstep(slack * 0.5, slack * 2.5, off);
			color += vec4(textureLod(bounced_light_mirrors, vec3(bl_oct(qb), float(layer)), soft).rgb * place.w, 1.0) * w;
			if (color.a > 0.97) {
				color /= color.a;
				return 1.0;
			}
		}
		was_open = open;
		before = t;
		t = t * 1.08 + 0.03;
	}
	return was_open ? 1.0 : color.a;
}
"""

## ... and this at the end of their fragment(). SMOOTH_GLASS is replaced: two panes reflect more than one surface.
const MATERIAL_TAIL := """
	{
		vec3 bl_n = NORMAL;
		BUMPED_NORMAL
		mat3 bl_turn = mat3(bounced_light_frame) * mat3(INV_VIEW_MATRIX);
		vec3 bl_p = (bounced_light_frame * INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		vec3 bl_face = normalize(bl_turn * NORMAL);
		vec3 bl_r = normalize(bl_turn * reflect(-VIEW, bl_n));
		bl_n = normalize(bl_turn * bl_n);
		vec4 bl_dn;
		vec4 bl_dr;
		vec4 bl_fn;
		vec4 bl_fr;
		// Read a little in front of the surface: the probe behind it belongs to the inside of the wall
		float bl_wn = bl_volume(bounced_light_near, 0.0, bl_p + bl_face * bounced_light_near.w * 0.6, bl_n, bl_r, bl_dn, bl_dr);
		float bl_wf = 0.0;
		if (bl_wn < 1.0) {
			bl_wf = bl_volume(bounced_light_far, 4.0, bl_p + bl_face * bounced_light_far.w * 0.6, bl_n, bl_r, bl_fn, bl_fr);
			// No probes: all sky, as without them
			bl_fn = mix(vec4(0.0, 0.0, 0.0, 1.0), bl_fn, bl_wf);
			bl_fr = mix(vec4(0.0, 0.0, 0.0, 1.0), bl_fr, bl_wf);
			bl_dn = mix(bl_fn, bl_dn, bl_wn);
			bl_dr = mix(bl_fr, bl_dr, bl_wn);
		}
		bl_dn.rgb *= bounced_light_scale.x;
		bl_dr.rgb *= bounced_light_scale.x;
		SMOOTH_GLASS
		// Smooth surfaces: what is really there
		float bl_smooth = 1.0 - smoothstep(0.2, 0.35, ROUGHNESS);
		if (bl_smooth > 0.0) {
			vec4 bl_seen = vec4(0.0);
			float bl_sure = 0.0;
			for (int i = 0; i < 3 && bl_sure < 0.99; i++) {
				vec4 place = bounced_light_mirror_places[i];
				if (place.w <= 0.0) {
					continue;
				}
				vec4 c;
				float sure = bl_mirror(int(bounced_light_scale.w + 0.5) >> (i * 2) & 3, place, bl_p, bl_r, sqrt(ROUGHNESS) * 6.0 - 0.8, c);
				float w = (i == 0 ? bounced_light_scale.z : 1.0) * (1.0 - bl_sure);
				bl_seen += c * w; // already weighted by how sure it is
				bl_sure += sure * w;
			}
			vec4 bl_soft = vec4(bl_dr.rgb, 1.0 - bl_dr.a);
			bl_soft = bl_seen + bl_soft * (1.0 - bl_sure);
			bl_dr = mix(bl_dr, vec4(bl_soft.rgb, 1.0 - bl_soft.a), bl_smooth);
		}
		// The engine keeps its own sky for the open part
		float bl_an = (1.0 - bl_dn.a) * bounced_light_scale.y;
		float bl_ar = (1.0 - bl_dr.a) * bounced_light_scale.y;
		IRRADIANCE = vec4(bl_dn.rgb * bounced_light_scale.y / max(bl_an, 1e-3), bl_an);
		RADIANCE = vec4(bl_dr.rgb * bounced_light_scale.y / max(bl_ar, 1e-3), bl_ar);
	}
"""


## The code of a lit spatial shader with bounced light added; "" if it cannot be added.
static func with_bounced_light(code: String, glass: bool) -> String:
	if code.contains("bounced_light_probes") or code.contains("IRRADIANCE") or code.contains("unshaded"):
		return ""
	var start := code.find("void fragment()")
	if start < 0:
		return ""
	var depth := 0
	var end := -1
	for i in range(code.find("{", start), code.length()):
		var c := code.unicode_at(i)
		if c == 123: # {
			depth += 1
		elif c == 125: # }
			depth -= 1
			if depth == 0:
				end = i
				break
	if end < 0:
		return ""
	var bumped := ""
	if code.contains("NORMAL_MAP ="):
		bumped = """vec3 bl_map = vec3(NORMAL_MAP.xy * 2.0 - 1.0, 0.0);
		bl_map.xy *= NORMAL_MAP_DEPTH;
		bl_map.z = sqrt(max(0.0, 1.0 - dot(bl_map.xy, bl_map.xy)));
		bl_n = normalize(TANGENT * bl_map.x + BINORMAL * bl_map.y + NORMAL * bl_map.z);"""
	var tail := MATERIAL_TAIL.replace("BUMPED_NORMAL", bumped) \
			.replace("SMOOTH_GLASS", "SPECULAR = max(SPECULAR, 0.9);" if glass else "")
	return code.substr(0, start) + MATERIAL_HEAD + code.substr(start, end - start) + tail + code.substr(end)
