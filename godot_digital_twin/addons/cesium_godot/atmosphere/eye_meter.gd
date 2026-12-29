class_name EyeMeter
extends CompositorEffect
## Measures how bright the image of one camera is, for EyeAdaptation: the mean of the ground and of the sky, apart.
## Runs last on the WorldEnvironment's compositor (after the clouds), on points of a grid, a few times a second.

const GRID := Vector2i(96, 54)

const SHADER := """#version 450
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2D color_texture;
layout(set = 0, binding = 1) uniform sampler2D depth_texture;
layout(set = 0, binding = 2, std430) writeonly buffer Result {
	float rows[];
};
layout(push_constant, std430) uniform Push {
	ivec2 grid;
	float sky_cap;
	float pad;
} p;

// One row of the grid: ground (sum, points), sky (sum, sum with the clouds held at sky_cap)
void main() {
	vec4 sum = vec4(0.0);
	int row = int(gl_GlobalInvocationID.x);
	for (int x = 0; x < p.grid.x; x++) {
		vec2 uv = (vec2(x, row) + 0.5) / vec2(p.grid);
		vec3 c = textureLod(color_texture, uv, 0.0).rgb;
		// The engine's own measure
		float l = clamp(max(c.r, max(c.g, c.b)), 0.0, 100.0);
		if (textureLod(depth_texture, uv, 0.0).r > 0.0) {
			sum.xy += vec2(l, 1.0);
		} else {
			sum.zw += vec2(l, min(l, p.sky_cap));
		}
	}
	for (int i = 0; i < 4; i++) {
		rows[row * 4 + i] = sum[i];
	}
}
"""

## Set by EyeAdaptation every frame: the camera measured (other views share the compositor), and the limit of the sky.
var camera_transform := Transform3D.IDENTITY
var sky_cap := 0.1
## Means of the ground, of the sky and of the sky with sky_cap, and the ground's share of the image. x < 0: none yet.
var result := Vector4(-1, 0, 0, 0)

var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _sampler := RID()
var _buffer := RID()
var _reading := false
var _frame := 0


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	access_resolved_color = true
	access_resolved_depth = true


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		for rid in [_pipeline, _shader, _sampler, _buffer]:
			if rid.is_valid():
				_rd.free_rid(rid)


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if callback_type != effect_callback_type or _reading:
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var scene_data := render_data.get_render_scene_data() as RenderSceneDataRD
	if buffers == null or scene_data == null:
		return
	var at := scene_data.get_cam_transform()
	if at.origin.distance_to(camera_transform.origin) > 0.5 or at.basis.z.dot(camera_transform.basis.z) < 0.999:
		return
	_frame += 1
	if _frame % 4 != 1:
		return
	if _rd == null:
		_rd = RenderingServer.get_rendering_device()
		var source := RDShaderSource.new()
		source.source_compute = SHADER
		var spirv := _rd.shader_compile_spirv_from_source(source)
		if spirv.compile_error_compute != "":
			push_error("EyeMeter: shader failed to compile:\n" + spirv.compile_error_compute)
			return
		_shader = _rd.shader_create_from_spirv(spirv, "eye_meter")
		_pipeline = _rd.compute_pipeline_create(_shader)
		_sampler = _rd.sampler_create(RDSamplerState.new())
		_buffer = _rd.storage_buffer_create(GRID.y * 16)
	if not _pipeline.is_valid():
		return
	var uniforms: Array[RDUniform] = []
	for i in 3:
		var u := RDUniform.new()
		u.binding = i
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER if i == 2 else RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		if i < 2:
			u.add_id(_sampler)
		u.add_id([buffers.get_color_layer(0), buffers.get_depth_layer(0), _buffer][i])
		uniforms.append(u)
	var push := PackedInt32Array([GRID.x, GRID.y]).to_byte_array()
	push.append_array(PackedFloat32Array([sky_cap, 0.0]).to_byte_array())
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipeline)
	_rd.compute_list_bind_uniform_set(list, UniformSetCacheRD.get_cache(_shader, 0, uniforms), 0)
	_rd.compute_list_set_push_constant(list, push, push.size())
	_rd.compute_list_dispatch(list, GRID.y, 1, 1)
	_rd.compute_list_end()
	_reading = true
	_rd.buffer_get_data_async(_buffer, _on_data)


func _on_data(data: PackedByteArray) -> void:
	_reading = false
	var sum := Vector4.ZERO
	var rows := data.to_float32_array()
	for i in range(0, rows.size() - 3, 4):
		sum += Vector4(rows[i], rows[i + 1], rows[i + 2], rows[i + 3])
	var points := float(GRID.x * GRID.y)
	var sky := maxf(points - sum.y, 1.0)
	result = Vector4(sum.x / maxf(sum.y, 1.0), sum.z / sky, sum.w / sky, sum.y / points)
