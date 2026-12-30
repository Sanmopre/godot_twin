extends RefCounted
## The shader of a StandardMaterial3D (or ORMMaterial3D), written out here so that TileMaterials can add lines to it.
##
## Godot keeps the shader it makes for such a material to itself. This is the same shader for what tiles, vehicles and people
## use, with the same names of uniforms: the material goes on setting them, so its properties keep working. Compared pixel by
## pixel with Godot's own in test_project/tests/test_surface_shader.gd: run it after an update of Godot.

const FILTERS := ["filter_nearest", "filter_linear", "filter_nearest_mipmap", "filter_linear_mipmap",
	"filter_nearest_mipmap_anisotropic", "filter_linear_mipmap_anisotropic"]
const BLENDS := ["blend_mix", "blend_add", "blend_sub", "blend_mul", "blend_premul_alpha"]
const DEPTHS := ["depth_draw_opaque", "depth_draw_always", "depth_draw_never"]
const CULLS := ["cull_back", "cull_front", "cull_disabled"]
const DIFFUSES := ["diffuse_burley", "diffuse_lambert", "diffuse_lambert_wrap", "diffuse_toon"]
const SPECULARS := ["specular_schlick_ggx", "specular_toon", "specular_disabled"]
const HOLE_EDGES := ["", "alpha_to_coverage", "alpha_to_coverage_and_one"]
const CHANNELS := ["r", "g", "b", "a", "gray"]
const CHANNEL_WEIGHTS := ["vec4(1.0, 0.0, 0.0, 0.0)", "vec4(0.0, 1.0, 0.0, 0.0)", "vec4(0.0, 0.0, 1.0, 0.0)",
	"vec4(0.0, 0.0, 0.0, 1.0)", "vec4(0.333333, 0.333333, 0.333333, 0.0)"]
## Flags that only add a render mode.
const MODES := {
	BaseMaterial3D.FLAG_DONT_RECEIVE_SHADOWS: "shadows_disabled",
	BaseMaterial3D.FLAG_DISABLE_AMBIENT_LIGHT: "ambient_light_disabled",
	BaseMaterial3D.FLAG_USE_SHADOW_TO_OPACITY: "shadow_to_opacity",
	BaseMaterial3D.FLAG_DISABLE_FOG: "fog_disabled",
	BaseMaterial3D.FLAG_DISABLE_SPECULAR_OCCLUSION: "specular_occlusion_disabled",
	BaseMaterial3D.FLAG_DISABLE_DEPTH_TEST: "depth_test_disabled",
}
## What is not written out here: a material that uses one of these keeps Godot's shader.
const OTHER_FLAGS := {
	BaseMaterial3D.FLAG_ALBEDO_TEXTURE_MSDF: "a signed distance field", BaseMaterial3D.FLAG_UV1_USE_TRIPLANAR: "triplanar mapping",
	BaseMaterial3D.FLAG_UV2_USE_TRIPLANAR: "triplanar mapping", BaseMaterial3D.FLAG_USE_POINT_SIZE: "a point size",
	BaseMaterial3D.FLAG_FIXED_SIZE: "a fixed size", BaseMaterial3D.FLAG_PARTICLE_TRAILS_MODE: "particle trails",
	BaseMaterial3D.FLAG_USE_Z_CLIP_SCALE: "a clip scale", BaseMaterial3D.FLAG_USE_FOV_OVERRIDE: "a field of view of its own",
}
const OTHER_FEATURES := {
	BaseMaterial3D.FEATURE_ANISOTROPY: "anisotropy", BaseMaterial3D.FEATURE_HEIGHT_MAPPING: "a height map",
	BaseMaterial3D.FEATURE_REFRACTION: "refraction", BaseMaterial3D.FEATURE_DETAIL: "a detail layer",
	BaseMaterial3D.FEATURE_BENT_NORMAL_MAPPING: "a bent normal map",
}


## Lines that go into the shader: functions and uniforms, the end of vertex(), the end of fragment().
class Lines:
	var head := ""
	var vertex := ""
	var fragment := ""

	func _init(in_head := "", in_vertex := "", in_fragment := "") -> void:
		head = in_head
		vertex = in_vertex
		fragment = in_fragment


## All of a material that decides its shader. Two materials with equal kinds (key()) have the same one.
class Kind:
	var orm := false
	var shading := 0
	var blend := 0
	var depth_draw := 0
	var cull := 0
	var diffuse := 0
	var specular := 0
	var filter := 0
	var repeat := false
	var transparency := 0
	var distance_fade := 0
	var roughness_channel := 0
	var modes := "" # of MODES
	var srgb_colors := false # vertex colours
	var vertex_colors := false
	var srgb_albedo := false
	var normal_map := false
	var emission := false
	var emission_adds := false
	var emission_uv2 := false
	var occlusion := false
	var occlusion_uv2 := false
	var backlight := false
	var rim := false
	var clearcoat := false
	var grow := false
	var hole_edges := 0 # antialiasing of the edges of holes (ALPHA_ANTIALIASING_*)
	var scattering := false # light in the skin
	var skin := false
	var transmittance := false

	func _init(m: BaseMaterial3D) -> void:
		orm = m is ORMMaterial3D
		shading = m.shading_mode
		blend = m.blend_mode
		depth_draw = m.depth_draw_mode
		cull = m.cull_mode
		diffuse = m.diffuse_mode
		specular = m.specular_mode
		filter = m.texture_filter
		repeat = m.texture_repeat
		transparency = m.transparency
		distance_fade = m.distance_fade_mode
		roughness_channel = m.roughness_texture_channel
		for flag in MODES:
			if m.get_flag(flag):
				modes += ", " + MODES[flag]
		srgb_colors = m.vertex_color_is_srgb
		vertex_colors = m.vertex_color_use_as_albedo
		srgb_albedo = m.albedo_texture_force_srgb
		normal_map = m.normal_enabled
		emission = m.emission_enabled
		emission_adds = m.emission_operator == BaseMaterial3D.EMISSION_OP_ADD
		emission_uv2 = m.emission_on_uv2
		occlusion = m.ao_enabled
		occlusion_uv2 = m.ao_on_uv2
		backlight = m.backlight_enabled
		rim = m.rim_enabled
		clearcoat = m.clearcoat_enabled
		grow = m.grow
		if transparency in [BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.TRANSPARENCY_ALPHA_HASH]:
			hole_edges = m.alpha_antialiasing_mode
		scattering = m.subsurf_scatter_enabled
		skin = scattering and m.subsurf_scatter_skin_mode
		transmittance = m.subsurf_scatter_transmittance_enabled

	func key() -> Array:
		return [orm, shading, blend, depth_draw, cull, diffuse, specular, filter, repeat, transparency, distance_fade,
			roughness_channel, modes, srgb_colors, vertex_colors, srgb_albedo, normal_map, emission, emission_adds, emission_uv2,
			occlusion, occlusion_uv2, backlight, rim, clearcoat, grow, hole_edges, scattering, skin, transmittance]

	func is_lit() -> bool:
		return shading != BaseMaterial3D.SHADING_MODE_UNSHADED

	## Pixels below a threshold of alpha are left out.
	func has_holes() -> bool:
		return transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR


## What the material uses that this shader does not have, or "".
static func missing(m: BaseMaterial3D) -> String:
	for flag in OTHER_FLAGS:
		if m.get_flag(flag):
			return OTHER_FLAGS[flag]
	for feature in OTHER_FEATURES:
		if m.get_feature(feature):
			return OTHER_FEATURES[feature]
	if m.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED:
		return "a billboard"
	if m.proximity_fade_enabled:
		return "proximity fade"
	if m.stencil_mode != BaseMaterial3D.STENCIL_MODE_DISABLED:
		return "a stencil"
	if m.depth_test != BaseMaterial3D.DEPTH_TEST_DEFAULT:
		return "an inverted depth test"
	return ""


## The shader for a kind of material, with the lines added in their order.
static func code(k: Kind, added: Array[Lines] = []) -> String:
	var sampling: String = FILTERS[k.filter] + (", repeat_enable" if k.repeat else ", repeat_disable")
	var see_through := k.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or k.modes.contains("shadow_to_opacity") \
			or k.distance_fade == BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA
	var out := PackedStringArray()

	var modes := ", ".join([BLENDS[k.blend], DEPTHS[k.depth_draw], CULLS[k.cull], DIFFUSES[k.diffuse], SPECULARS[k.specular]]) + k.modes
	if k.shading == BaseMaterial3D.SHADING_MODE_UNSHADED:
		modes += ", unshaded"
	elif k.shading == BaseMaterial3D.SHADING_MODE_PER_VERTEX:
		modes += ", vertex_lighting"
	if k.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS:
		modes += ", depth_prepass_alpha"
	if k.hole_edges != BaseMaterial3D.ALPHA_ANTIALIASING_OFF:
		modes += ", " + HOLE_EDGES[k.hole_edges]
	if k.skin:
		modes += ", sss_mode_skin"
	out.append("shader_type spatial;\nrender_mode %s;\n" % modes)

	out.append("""
uniform vec4 albedo : source_color;
uniform sampler2D texture_albedo : source_color, %s;
uniform vec3 uv1_scale;
uniform vec3 uv1_offset;
""" % sampling)
	if k.orm:
		out.append("uniform sampler2D texture_orm : hint_roughness_g, %s;\n" % sampling)
	else:
		out.append("""uniform float roughness : hint_range(0.0, 1.0);
uniform sampler2D texture_metallic : hint_default_white, %s;
uniform vec4 metallic_texture_channel;
uniform sampler2D texture_roughness : hint_roughness_%s, %s;
uniform float specular : hint_range(0.0, 1.0, 0.01);
uniform float metallic : hint_range(0.0, 1.0, 0.01);
""" % [sampling, CHANNELS[k.roughness_channel], sampling])
	if k.grow:
		out.append("uniform float grow : hint_range(-16.0, 16.0, 0.001);\n")
	if k.distance_fade != BaseMaterial3D.DISTANCE_FADE_DISABLED:
		out.append("uniform float distance_fade_min;\nuniform float distance_fade_max;\n")
	if k.has_holes():
		out.append("uniform float alpha_scissor_threshold : hint_range(0.0, 1.0, 0.001);\n")
	elif k.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_HASH:
		out.append("uniform float alpha_hash_scale : hint_range(0.0, 2.0, 0.01);\n")
	if k.hole_edges != BaseMaterial3D.ALPHA_ANTIALIASING_OFF:
		out.append("uniform float alpha_antialiasing_edge : hint_range(0.0, 1.0, 0.01);\nuniform ivec2 albedo_texture_size;\n")
	if k.scattering:
		out.append("""uniform float subsurface_scattering_strength : hint_range(0.0, 1.0, 0.01);
uniform sampler2D texture_subsurface_scattering : hint_default_white, %s;
""" % sampling)
	if k.transmittance:
		out.append("""uniform vec4 transmittance_color : source_color;
uniform float transmittance_depth : hint_range(0.001, 8.0, 0.001);
uniform sampler2D texture_subsurface_transmittance : hint_default_white, %s;
uniform float transmittance_boost : hint_range(0.0, 1.0, 0.01);
""" % sampling)
	if k.emission:
		out.append("""uniform sampler2D texture_emission : source_color, hint_default_black, %s;
uniform vec4 emission : source_color;
uniform float emission_energy : hint_range(0.0, 100.0, 0.01);
""" % sampling)
	if k.normal_map:
		out.append("uniform sampler2D texture_normal : hint_roughness_normal, %s;\nuniform float normal_scale : hint_range(-16.0, 16.0);\n" % sampling)
	if k.rim:
		out.append("uniform float rim;\nuniform float rim_tint;\nuniform sampler2D texture_rim : hint_default_white, %s;\n" % sampling)
	if k.clearcoat:
		out.append("uniform float clearcoat;\nuniform float clearcoat_roughness;\nuniform sampler2D texture_clearcoat : hint_default_white, %s;\n" % sampling)
	if k.occlusion:
		out.append("""uniform sampler2D texture_ambient_occlusion : hint_default_white, %s;
uniform vec4 ao_texture_channel;
uniform float ao_light_affect : hint_range(0.0, 1.0, 0.01);
""" % sampling)
	if k.backlight:
		out.append("uniform vec4 backlight : source_color;\nuniform sampler2D texture_backlight : hint_default_black, %s;\n" % sampling)
	for lines in added:
		out.append(lines.head)

	out.append("\nvoid vertex() {\n")
	if k.srgb_colors:
		out.append("""	if (!OUTPUT_IS_SRGB) {
		COLOR.rgb = mix(pow((COLOR.rgb + vec3(0.055)) * (1.0 / (1.0 + 0.055)), vec3(2.4)), COLOR.rgb * (1.0 / 12.92),
				lessThan(COLOR.rgb, vec3(0.04045)));
	}
""")
	if k.shading == BaseMaterial3D.SHADING_MODE_PER_VERTEX and not k.orm:
		out.append("	ROUGHNESS = roughness;\n")
	out.append("	UV = UV * uv1_scale.xy + uv1_offset.xy;\n")
	if k.grow:
		out.append("	VERTEX += NORMAL * grow;\n")
	for lines in added:
		out.append(lines.vertex)

	out.append("""}

void fragment() {
	vec4 albedo_tex = texture(texture_albedo, UV);
""")
	if k.srgb_albedo:
		out.append("""	albedo_tex.rgb = mix(pow((albedo_tex.rgb + vec3(0.055)) * (1.0 / (1.0 + 0.055)), vec3(2.4)), albedo_tex.rgb * (1.0 / 12.92),
			lessThan(albedo_tex.rgb, vec3(0.04045)));
""")
	if k.vertex_colors:
		out.append("	albedo_tex *= COLOR;\n")
	out.append("	ALBEDO = albedo.rgb * albedo_tex.rgb;\n")
	if k.orm:
		out.append("	vec4 orm_tex = texture(texture_orm, UV);\n	ROUGHNESS = orm_tex.g;\n	METALLIC = orm_tex.b;\n")
	else:
		out.append("""	float metallic_tex = dot(texture(texture_metallic, UV), metallic_texture_channel);
	METALLIC = metallic_tex * metallic;
	SPECULAR = specular;
	vec4 roughness_texture_channel = %s;
	float roughness_tex = dot(texture(texture_roughness, UV), roughness_texture_channel);
	ROUGHNESS = roughness_tex * roughness;
""" % CHANNEL_WEIGHTS[k.roughness_channel])
	if k.normal_map:
		out.append("	NORMAL_MAP = texture(texture_normal, UV).rgb;\n	NORMAL_MAP_DEPTH = normal_scale;\n")
	if k.emission:
		out.append("	EMISSION = (emission.rgb %s texture(texture_emission, %s).rgb) * emission_energy;\n"
				% ["+" if k.emission_adds else "*", "UV2" if k.emission_uv2 else "UV"])
	if see_through:
		out.append("	ALPHA *= albedo.a * albedo_tex.a;\n")
	if k.has_holes():
		out.append("	ALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;\n")
	elif k.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_HASH:
		out.append("	ALPHA_HASH_SCALE = alpha_hash_scale;\n")
	if k.hole_edges != BaseMaterial3D.ALPHA_ANTIALIASING_OFF:
		out.append("	ALPHA_ANTIALIASING_EDGE = alpha_antialiasing_edge;\n	ALPHA_TEXTURE_COORDINATE = UV * vec2(albedo_texture_size);\n")
	if k.distance_fade == BaseMaterial3D.DISTANCE_FADE_PIXEL_ALPHA:
		out.append("	ALPHA *= clamp(smoothstep(distance_fade_min, distance_fade_max, length(VERTEX)), 0.0, 1.0);\n")
	elif k.distance_fade != BaseMaterial3D.DISTANCE_FADE_DISABLED:
		out.append("""	{
		float fade_distance = length(%s);
		const vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
		float fade = clamp(smoothstep(distance_fade_min, distance_fade_max, fade_distance), 0.0, 1.0);
		if (fade < 0.001 || fade < fract(magic.z * fract(dot(FRAGCOORD.xy, magic.xy)))) {
			discard;
		}
	}
""" % ("VIEW_MATRIX * MODEL_MATRIX[3]" if k.distance_fade == BaseMaterial3D.DISTANCE_FADE_OBJECT_DITHER else "VERTEX"))
	if k.rim:
		out.append("	vec2 rim_tex = texture(texture_rim, UV).xy;\n	RIM = rim * rim_tex.x;\n	RIM_TINT = rim_tint * rim_tex.y;\n")
	if k.clearcoat:
		out.append("""	vec2 clearcoat_tex = texture(texture_clearcoat, UV).xy;
	CLEARCOAT = clearcoat * clearcoat_tex.x;
	CLEARCOAT_ROUGHNESS = clearcoat_roughness * clearcoat_tex.y;
""")
	if k.occlusion:
		out.append("	AO = %s;\n	AO_LIGHT_AFFECT = ao_light_affect;\n" % ("orm_tex.r" if k.orm
				else "dot(texture(texture_ambient_occlusion, %s), ao_texture_channel)" % ("UV2" if k.occlusion_uv2 else "UV")))
	if k.scattering:
		out.append("	SSS_STRENGTH = subsurface_scattering_strength * texture(texture_subsurface_scattering, UV).r;\n")
	if k.transmittance:
		out.append("""	SSS_TRANSMITTANCE_COLOR = transmittance_color * texture(texture_subsurface_transmittance, UV);
	SSS_TRANSMITTANCE_DEPTH = transmittance_depth;
	SSS_TRANSMITTANCE_BOOST = transmittance_boost;
""")
	if k.backlight:
		out.append("	BACKLIGHT = backlight.rgb + texture(texture_backlight, UV).rgb;\n")
	for lines in added:
		out.append(lines.fragment)
	out.append("}\n")
	return "".join(out)
