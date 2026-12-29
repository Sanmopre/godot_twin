extends CompositorEffect
## Compositor effect of the camera of GroundWeather that looks down on the surroundings: turns its depth into a map of
## heights and hollows. Used on the render thread only, but for set_target() (called through it).

const Shaders := preload("ground_weather_shaders.gd")

var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _sampler := RID()
var _target := RID()
var _eye := 0.0


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	access_resolved_depth = true


## Where the next picture goes, and the height of its camera.
func set_target(texture: RID, eye: float) -> void:
	_target = texture
	_eye = eye


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		for rid in [_pipeline, _shader, _sampler]:
			if rid.is_valid():
				_rd.free_rid(rid)


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if callback_type != effect_callback_type or not _target.is_valid():
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var scene_data := render_data.get_render_scene_data() as RenderSceneDataRD
	if buffers == null or scene_data == null:
		return
	if _rd == null:
		_rd = RenderingServer.get_rendering_device()
		var source := RDShaderSource.new()
		source.source_compute = Shaders.MAP
		var spirv := _rd.shader_compile_spirv_from_source(source)
		if spirv.compile_error_compute != "":
			push_error("GroundWeather: the map's shader failed to compile:\n" + spirv.compile_error_compute)
			return
		_shader = _rd.shader_create_from_spirv(spirv, "ground_weather_map")
		_pipeline = _rd.compute_pipeline_create(_shader)
		_sampler = _rd.sampler_create(RDSamplerState.new())
	if not _pipeline.is_valid():
		return
	var uniforms: Array[RDUniform] = []
	for i in 2:
		var u := RDUniform.new()
		u.binding = i
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE if i == 1 else RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		if i == 0:
			u.add_id(_sampler)
		u.add_id(_target if i == 1 else buffers.get_depth_layer(0))
		uniforms.append(u)
	var uniform_set := UniformSetCacheRD.get_cache(_shader, 0, uniforms)
	var push := PackedFloat32Array()
	var inverse := scene_data.get_view_projection(0).inverse()
	for c in 4:
		var column: Vector4 = inverse[c]
		push.append_array([column.x, column.y, column.z, column.w])
	push.append_array([_eye, Shaders.NOTHING])
	for step in 2:
		var bytes := push.to_byte_array()
		bytes.append_array(PackedInt32Array([step, 0]).to_byte_array())
		var list := _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(list, _pipeline)
		_rd.compute_list_bind_uniform_set(list, uniform_set, 0)
		_rd.compute_list_set_push_constant(list, bytes, bytes.size())
		_rd.compute_list_dispatch(list, ceili(Shaders.MAP_SIZE / 8.0), ceili(Shaders.MAP_SIZE / 8.0), 1)
		_rd.compute_list_end()
