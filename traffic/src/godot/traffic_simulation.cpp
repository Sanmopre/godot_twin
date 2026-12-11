#include "traffic_simulation.h"

#include <godot_cpp/classes/base_material3d.hpp>
#include <godot_cpp/classes/camera3d.hpp>
#include <godot_cpp/classes/capsule_mesh.hpp>
#include <godot_cpp/classes/box_mesh.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/geometry_instance3d.hpp>
#include <godot_cpp/classes/material.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/packed_scene.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/resource_loader.hpp>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/classes/standard_material3d.hpp>
#include <godot_cpp/classes/sub_viewport.hpp>
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/classes/window.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <cmath>

namespace godot {

namespace {

const char *kDefaultCars[] = {"compact", "coupe", "hatchback", "minivan", "offroad",
		"pickup", "sedan", "sport", "suv", "wagon"};

const Color kPeopleColours[8] = {Color(0.80f, 0.22f, 0.20f), Color(0.20f, 0.35f, 0.70f), Color(0.25f, 0.55f, 0.30f),
		Color(0.85f, 0.75f, 0.30f), Color(0.30f, 0.30f, 0.32f), Color(0.85f, 0.85f, 0.85f), Color(0.55f, 0.35f, 0.60f),
		Color(0.90f, 0.50f, 0.20f)};

std::string to_std(const String &s) { return std::string(s.utf8().get_data()); }

String globalize(const String &path) {
	if (path.begins_with("res://") || path.begins_with("user://"))
		return ProjectSettings::get_singleton()->globalize_path(path);
	return path;
}

// One mesh with every MeshInstance3D of a scene, transforms baked (relative to the scene root).
Ref<ArrayMesh> merge_meshes(Node *root) {
	Ref<ArrayMesh> out;
	out.instantiate();
	std::vector<std::pair<Node *, Transform3D>> stack{{root, Transform3D()}};
	while (!stack.empty()) {
		auto [node, parent] = stack.back();
		stack.pop_back();
		Transform3D xf = parent;
		if (Node3D *n3 = Object::cast_to<Node3D>(node); n3 && node != root) xf = parent * n3->get_transform();
		if (MeshInstance3D *mi = Object::cast_to<MeshInstance3D>(node)) {
			Ref<Mesh> mesh = mi->get_mesh();
			if (mesh.is_valid()) {
				for (int s = 0; s < mesh->get_surface_count(); ++s) {
					Array arrays = mesh->surface_get_arrays(s);
					PackedVector3Array v = arrays[Mesh::ARRAY_VERTEX];
					for (int64_t i = 0; i < v.size(); ++i) v.set(i, xf.xform(v[i]));
					arrays[Mesh::ARRAY_VERTEX] = v;
					if (arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
						PackedVector3Array n = arrays[Mesh::ARRAY_NORMAL];
						for (int64_t i = 0; i < n.size(); ++i) n.set(i, xf.basis.xform(n[i]).normalized());
						arrays[Mesh::ARRAY_NORMAL] = n;
					}
					if (arrays[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
						PackedFloat32Array t = arrays[Mesh::ARRAY_TANGENT];
						for (int64_t i = 0; i + 3 < t.size(); i += 4) {
							const Vector3 d = xf.basis.xform(Vector3(t[i], t[i + 1], t[i + 2])).normalized();
							t.set(i, d.x);
							t.set(i + 1, d.y);
							t.set(i + 2, d.z);
						}
						arrays[Mesh::ARRAY_TANGENT] = t;
					}
					out->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
					out->surface_set_material(out->get_surface_count() - 1, mi->get_active_material(s));
				}
			}
		}
		for (int i = 0; i < node->get_child_count(); ++i) stack.push_back({node->get_child(i), xf});
	}
	return out;
}

} // namespace

TrafficSimulation::TrafficSimulation() {
	for (const char *c : kDefaultCars) car_models_.push_back(c);
}

TrafficSimulation::~TrafficSimulation() { stop_all(); }

void TrafficSimulation::_bind_methods() {
	ClassDB::bind_method(D_METHOD("place_on_origin"), &TrafficSimulation::place_on_origin);
	ClassDB::bind_method(D_METHOD("set_area", "latitude", "longitude", "radius"), &TrafficSimulation::set_area);
	ClassDB::bind_method(D_METHOD("set_areas", "areas"), &TrafficSimulation::set_areas);
	ClassDB::bind_method(D_METHOD("get_areas"), &TrafficSimulation::get_areas);
	ClassDB::bind_method(D_METHOD("rebuild"), &TrafficSimulation::rebuild);
	ClassDB::bind_method(D_METHOD("get_status"), &TrafficSimulation::get_status);
	ClassDB::bind_method(D_METHOD("get_drawn_transforms", "pedestrians"), &TrafficSimulation::get_drawn_transforms);

#define PROP(type, name, setter, getter)                                                    \
	ClassDB::bind_method(D_METHOD(#setter, "value"), &TrafficSimulation::setter);         \
	ClassDB::bind_method(D_METHOD(#getter), &TrafficSimulation::getter);                  \
	ADD_PROPERTY(PropertyInfo(Variant::type, name), #setter, #getter);

#define PROP_RANGE(type, name, setter, getter, range)                                       \
	ClassDB::bind_method(D_METHOD(#setter, "value"), &TrafficSimulation::setter);         \
	ClassDB::bind_method(D_METHOD(#getter), &TrafficSimulation::getter);                  \
	ADD_PROPERTY(PropertyInfo(Variant::type, name, PROPERTY_HINT_RANGE, range), #setter, #getter);

	PROP(BOOL, "enabled", set_enabled, is_enabled)
	PROP(STRING, "tileset_path", set_tileset_path, get_tileset_path)
	PROP(NODE_PATH, "georeference", set_georeference, get_georeference)
	ADD_GROUP("Area", "");
	PROP(FLOAT, "center_latitude", set_center_latitude, get_center_latitude)
	PROP(FLOAT, "center_longitude", set_center_longitude, get_center_longitude)
	PROP_RANGE(FLOAT, "radius", set_radius, get_radius, "100,10000,50,or_greater")
	ADD_GROUP("Density", "");
	PROP_RANGE(FLOAT, "car_density", set_car_density, get_car_density, "0,30,0.5,or_greater")
	PROP_RANGE(INT, "max_cars", set_max_cars, get_max_cars, "0,10000,50,or_greater")
	PROP_RANGE(FLOAT, "pedestrian_density", set_pedestrian_density, get_pedestrian_density, "0,50,0.5,or_greater")
	PROP_RANGE(INT, "max_pedestrians", set_max_pedestrians, get_max_pedestrians, "0,10000,50,or_greater")
	ADD_GROUP("Drawing", "");
	PROP_RANGE(FLOAT, "draw_distance_cars", set_draw_distance_cars, get_draw_distance_cars, "50,5000,10,or_greater")
	PROP_RANGE(FLOAT, "draw_distance_pedestrians", set_draw_distance_pedestrians, get_draw_distance_pedestrians, "20,2000,10,or_greater")
	PROP(STRING, "cars_dir", set_cars_dir, get_cars_dir)
	PROP(PACKED_STRING_ARRAY, "car_models", set_car_models, get_car_models)
	ADD_GROUP("Simulation", "");
	PROP(INT, "seed", set_seed, get_seed)
	PROP(FLOAT, "step_length", set_step_length, get_step_length)
	PROP(FLOAT, "through_traffic", set_through_traffic, get_through_traffic)
	PROP(STRING, "cache_dir", set_cache_dir, get_cache_dir)
	PROP(STRING, "netconvert_path", set_netconvert_path, get_netconvert_path)
#undef PROP
#undef PROP_RANGE

	ADD_SIGNAL(MethodInfo("network_ready", PropertyInfo(Variant::DICTIONARY, "stats")));
	ADD_SIGNAL(MethodInfo("network_failed", PropertyInfo(Variant::STRING, "reason")));
}

// ------------------------------------------------------------------------------------------------ lifecycle
void TrafficSimulation::_ready() {
	add_to_group("geo_placers");
	set_process(true);
}

void TrafficSimulation::_exit_tree() { stop_all(); }

void TrafficSimulation::_process(double) {
	if (Engine::get_singleton()->is_editor_hint()) return;
	if (state_ == State::Building && build_done_.load()) {
		if (build_thread_.joinable()) build_thread_.join();
		if (build_result_.ok) {
			start_engine();
		} else {
			state_ = State::Failed;
			error_ = String::utf8(build_result_.error.c_str());
			UtilityFunctions::push_warning("TrafficSimulation: ", error_);
			emit_signal("network_failed", error_);
		}
	}
	if (enabled_ && state_ == State::Idle) start_build();
	if (state_ == State::Running && engine_) {
		const twin_traffic::EngineStatus st = engine_->status();
		if (st.state == "failed") {
			state_ = State::Failed;
			error_ = String::utf8(st.error.c_str());
			UtilityFunctions::push_warning("TrafficSimulation: ", error_);
			emit_signal("network_failed", error_);
		}
	}
	// Without GeoViews (no GeoCamera / GeoViewCamera in the scene), place here.
	if (!geo_views_drive() && placed_frame_ != Engine::get_singleton()->get_process_frames()) place_on_origin();
}

bool TrafficSimulation::geo_views_drive() const {
	// GeoViews (cesium_godot) adds itself under the root as "GeoViews" and calls the geo_placers group each frame
	return is_inside_tree() && get_tree()->get_root()->has_node(NodePath("GeoViews"));
}

void TrafficSimulation::start_build() {
	if (tileset_path_.is_empty() || radius_ <= 0) return;
	if (build_thread_.joinable()) build_thread_.join();
	build_options_ = twin_traffic::BuildOptions{};
	build_options_.tileset_path = to_std(globalize(tileset_path_));
	build_options_.circles.push_back({lat_, lon_, radius_});
	for (int i = 0; i < extra_areas_.size(); ++i) {
		const Dictionary d = extra_areas_[i];
		build_options_.circles.push_back({double(d.get("latitude", 0.0)), double(d.get("longitude", 0.0)),
				double(d.get("radius", 0.0))});
	}
	build_options_.cache_dir = to_std(globalize(cache_dir_));
	build_options_.netconvert = to_std(resolve_netconvert());
	build_options_.pedestrians = true;  // sidewalks always: the pedestrian density can change at run time
	build_done_ = false;
	build_cancel_ = false;
	error_ = "";
	state_ = State::Building;
	build_thread_ = std::thread([this] {
		build_result_ = twin_traffic::build_network(build_options_, &build_cancel_);
		build_done_ = true;
	});
}

void TrafficSimulation::start_engine() {
	ensure_visuals();
	twin_traffic::EngineConfig c;
	c.net_path = build_result_.net_path;
	c.work_dir = build_result_.dir + "/run";
	c.center_lat_deg = build_result_.center_lat_deg;
	c.center_lon_deg = build_result_.center_lon_deg;
	c.circles = build_options_.circles;
	c.step = step_;
	c.seed = seed_;
	c.car_density = car_density_;
	c.pedestrian_density = ped_density_;
	c.max_cars = max_cars_;
	c.max_pedestrians = max_peds_;
	c.through_traffic = through_;
	for (const CarVisual &v : cars_) c.car_types.push_back({to_std(v.name), 1.0, v.length, v.width, v.height});
	engine_ = std::make_unique<twin_traffic::TrafficEngine>();
	if (!engine_->start(c)) {
		engine_.reset();
		state_ = State::Failed;
		error_ = "another traffic simulation is running in this process (libsumo runs one at a time)";
		UtilityFunctions::push_warning("TrafficSimulation: ", error_);
		emit_signal("network_failed", error_);
		return;
	}
	state_ = State::Running;
	const twin_traffic::BuildStats &s = build_result_.stats;
	Dictionary d;
	d["net"] = String::utf8(build_result_.net_path.c_str());
	d["cached"] = build_result_.cached;
	d["edges"] = s.edges;
	d["nodes"] = s.nodes;
	d["km"] = s.km;
	d["signals"] = s.signals_placed;
	d["snapped"] = s.snapped;
	d["boundary_nodes"] = s.boundary_nodes;
	d["seconds"] = s.seconds;
	emit_signal("network_ready", d);
}

void TrafficSimulation::stop_all() {
	build_cancel_ = true;
	if (build_thread_.joinable()) build_thread_.join();
	build_cancel_ = false;
	if (engine_) {
		engine_->stop();
		engine_.reset();
	}
	if (state_ != State::Failed) state_ = State::Idle;
	for (CarVisual &v : cars_)
		if (v.multimesh.is_valid()) v.multimesh->set_visible_instance_count(0);
	if (ped_multimesh_.is_valid()) ped_multimesh_->set_visible_instance_count(0);
	drawn_cars_ = drawn_peds_ = 0;
	car_buf_.clear();
	ped_buf_.clear();
}

void TrafficSimulation::rebuild() {
	stop_all();
	state_ = State::Idle;
}

// ------------------------------------------------------------------------------------------------ visuals
void TrafficSimulation::ensure_visuals() {
	if (visuals_ready_) return;
	visuals_ready_ = true;
	ResourceLoader *loader = ResourceLoader::get_singleton();
	for (int i = 0; i < car_models_.size(); ++i) {
		const String name = car_models_[i];
		const String path = cars_dir_.path_join(name).path_join(name + String(".glb"));
		CarVisual v;
		v.name = name;
		Ref<PackedScene> scene = loader->exists(path) ? Ref<PackedScene>(loader->load(path)) : Ref<PackedScene>();
		if (scene.is_valid()) {
			Node *root = scene->instantiate();
			if (root) {
				v.mesh = merge_meshes(root);
				memdelete(root);
			}
		}
		if (v.mesh.is_null() || v.mesh->get_surface_count() == 0) {
			UtilityFunctions::push_warning("TrafficSimulation: no car model at ", path, ", using a box");
			Ref<BoxMesh> box;
			box.instantiate();
			box->set_size(Vector3(1.8, 1.5, 4.5));
			v.mesh.instantiate();
			Array arrays = box->surface_get_arrays(0);
			PackedVector3Array verts = arrays[Mesh::ARRAY_VERTEX];
			for (int64_t k = 0; k < verts.size(); ++k) verts.set(k, verts[k] + Vector3(0, 0.75, 0));
			arrays[Mesh::ARRAY_VERTEX] = verts;
			v.mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
		}
		const AABB box = v.mesh->get_aabb();
		v.width = std::max(1.0, double(box.size.x));
		v.height = std::max(1.0, double(box.size.y));
		v.length = std::max(2.0, double(box.size.z));
		v.multimesh.instantiate();
		v.multimesh->set_transform_format(MultiMesh::TRANSFORM_3D);
		v.multimesh->set_mesh(v.mesh);
		v.instance = memnew(MultiMeshInstance3D);
		v.instance->set_name("Cars_" + name);
		v.instance->set_multimesh(v.multimesh);
		v.instance->set_as_top_level(true);
		add_child(v.instance, false, INTERNAL_MODE_FRONT);
		v.instance->set_global_transform(Transform3D());
		cars_.push_back(v);
	}
	Ref<CapsuleMesh> capsule;
	capsule.instantiate();
	capsule->set_radius(0.24f);
	capsule->set_height(1.75f);
	Ref<StandardMaterial3D> mat;
	mat.instantiate();
	mat->set_flag(BaseMaterial3D::FLAG_ALBEDO_FROM_VERTEX_COLOR, true);
	mat->set_roughness(0.9f);
	capsule->set_material(mat);
	ped_multimesh_.instantiate();
	ped_multimesh_->set_transform_format(MultiMesh::TRANSFORM_3D);
	ped_multimesh_->set_use_colors(true);
	ped_multimesh_->set_mesh(capsule);
	ped_instance_ = memnew(MultiMeshInstance3D);
	ped_instance_->set_name("Pedestrians");
	ped_instance_->set_multimesh(ped_multimesh_);
	ped_instance_->set_as_top_level(true);
	add_child(ped_instance_, false, INTERNAL_MODE_FRONT);
	ped_instance_->set_global_transform(Transform3D());
}

Object *TrafficSimulation::find_georeference() const {
	if (!georeference_.is_empty()) {
		if (Node *n = get_node_or_null(georeference_)) return n;
	}
	if (!is_inside_tree()) return nullptr;
	TypedArray<Node> found = get_tree()->get_root()->find_children("*", "CesiumGeoreference", true, false);
	return found.is_empty() ? nullptr : Object::cast_to<Object>(found[0]);
}

String TrafficSimulation::resolve_netconvert() const {
	if (!netconvert_.is_empty()) return globalize(netconvert_);
#ifdef _WIN32
	const String exe = "netconvert.exe";
#else
	const String exe = "netconvert";
#endif
	// exports: next to the executable (the extension's [dependencies]); editor: in the addon
	const String next_to_exe = OS::get_singleton()->get_executable_path().get_base_dir().path_join(exe);
	if (FileAccess::file_exists(next_to_exe)) return next_to_exe;
	return globalize(String("res://addons/twin_traffic/lib").path_join(exe));
}

// ------------------------------------------------------------------------------------------------ drawing
void TrafficSimulation::place_on_origin() {
	placed_frame_ = Engine::get_singleton()->get_process_frames();
	if (state_ != State::Running || !engine_ || !visuals_ready_) return;
	Object *geo = find_georeference();
	if (!geo) return;
	const Transform3D tx = geo->call("get_tx_ecef_to_engine");
	const Basis B = tx.basis;
	const double ox = geo->call("get_ecef_x"), oy = geo->call("get_ecef_y"), oz = geo->call("get_ecef_z");

	// Every camera that renders this frame (N views): agents near any of them are drawn.
	std::vector<Vector3> cams;
	TypedArray<Node> group = get_tree()->get_nodes_in_group("geo_cameras");
	for (int i = 0; i < group.size(); ++i) {
		Camera3D *c = Object::cast_to<Camera3D>(group[i]);
		if (!c || !c->is_inside_tree() || !c->is_current()) continue;
		if (SubViewport *sv = Object::cast_to<SubViewport>(c->get_viewport());
				sv && sv->get_update_mode() == SubViewport::UPDATE_DISABLED)
			continue;
		cams.push_back(c->get_global_position());
	}
	if (cams.empty()) {
		if (Camera3D *c = get_viewport()->get_camera_3d()) cams.push_back(c->get_global_position());
	}

	std::shared_ptr<const twin_traffic::Snapshot> s0, s1;
	engine_->snapshots(s0, s1);
	if (!s1) return;
	double alpha = 1.0;
	if (s0 && s1->sim_time > s0->sim_time)
		alpha = std::clamp((engine_->render_time() - s0->sim_time) / (s1->sim_time - s0->sim_time), 0.0, 1.0);

	const float dc2 = float(draw_cars_ * draw_cars_), dp2 = float(draw_peds_ * draw_peds_);
	std::vector<std::vector<float>> &car_buf = car_buf_;
	std::vector<float> &ped_buf = ped_buf_;
	car_buf.resize(cars_.size());
	for (auto &b : car_buf) b.clear();
	ped_buf.clear();
	size_t i0 = 0;
	const std::vector<twin_traffic::Agent> empty;
	const std::vector<twin_traffic::Agent> &A = s0 ? s0->agents : empty;
	for (const twin_traffic::Agent &b : s1->agents) {
		while (i0 < A.size() && A[i0].key < b.key) ++i0;
		const twin_traffic::Agent *a = (i0 < A.size() && A[i0].key == b.key) ? &A[i0] : nullptr;
		double e[3];
		Vector3 f, u;
		for (int k = 0; k < 3; ++k) {
			e[k] = a ? a->ecef[k] + (b.ecef[k] - a->ecef[k]) * alpha : b.ecef[k];
		}
		const Vector3 local = B.xform(Vector3(real_t(e[0] - ox), real_t(e[1] - oy), real_t(e[2] - oz)));
		const float limit = b.kind ? dp2 : dc2;
		bool near = cams.empty();
		for (const Vector3 &c : cams)
			if (c.distance_squared_to(local) <= limit) {
				near = true;
				break;
			}
		if (!near) continue;
		const Vector3 fb(b.forward[0], b.forward[1], b.forward[2]), ub(b.up[0], b.up[1], b.up[2]);
		if (a) {
			f = Vector3(a->forward[0], a->forward[1], a->forward[2]).lerp(fb, real_t(alpha));
			u = Vector3(a->up[0], a->up[1], a->up[2]).lerp(ub, real_t(alpha));
		} else {
			f = fb;
			u = ub;
		}
		f = B.xform(f).normalized();
		u = B.xform(u).normalized();
		const Vector3 left = u.cross(f).normalized();
		u = f.cross(left);
		Vector3 o = local;
		std::vector<float> *buf;
		if (b.kind == 0) {
			if (cars_.empty()) continue;
			buf = &car_buf[std::min<size_t>(b.type, cars_.size() - 1)];
		} else {
			buf = &ped_buf;
			o += u * 0.875f;  // the capsule is centred
		}
		const float m[12] = {left.x, u.x, f.x, o.x, left.y, u.y, f.y, o.y, left.z, u.z, f.z, o.z};
		buf->insert(buf->end(), m, m + 12);
		if (b.kind == 1) {
			const Color &c = kPeopleColours[b.type % 8];
			buf->insert(buf->end(), {c.r, c.g, c.b, 1.0f});
		}
	}

	auto upload = [](const Ref<MultiMesh> &mm, const std::vector<float> &data, int stride) {
		const int n = int(data.size()) / stride;
		int cap = mm->get_instance_count();
		if (n > cap) {
			cap = std::max(64, cap);
			while (cap < n) cap *= 2;
			mm->set_instance_count(cap);
		}
		if (cap == 0) return;
		PackedFloat32Array arr;
		arr.resize(int64_t(cap) * stride);
		float *w = arr.ptrw();
		std::copy(data.begin(), data.end(), w);
		std::fill(w + data.size(), w + int64_t(cap) * stride, 0.0f);
		mm->set_buffer(arr);
		mm->set_visible_instance_count(n);
	};
	drawn_cars_ = 0;
	for (size_t t = 0; t < cars_.size(); ++t) {
		upload(cars_[t].multimesh, car_buf[t], 12);
		drawn_cars_ += int(car_buf[t].size() / 12);
	}
	upload(ped_multimesh_, ped_buf, 16);
	drawn_peds_ = int(ped_buf.size() / 16);
}

TypedArray<Transform3D> TrafficSimulation::get_drawn_transforms(bool pedestrians) const {
	TypedArray<Transform3D> out;
	auto add = [&out](const std::vector<float> &b, size_t stride) {
		for (size_t i = 0; i + 12 <= b.size(); i += stride) {
			const float *m = &b[i];
			out.push_back(Transform3D(m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10], m[3], m[7], m[11]));
		}
	};
	if (pedestrians) add(ped_buf_, 16);
	else
		for (const auto &b : car_buf_) add(b, 12);
	return out;
}

// ------------------------------------------------------------------------------------------------ properties
void TrafficSimulation::set_area(double latitude, double longitude, double radius) {
	lat_ = latitude;
	lon_ = longitude;
	radius_ = radius;
	extra_areas_.clear();
	rebuild();
}

void TrafficSimulation::set_areas(const Array &areas) {
	if (areas.is_empty()) return;
	const Dictionary first = areas[0];
	lat_ = first.get("latitude", lat_);
	lon_ = first.get("longitude", lon_);
	radius_ = first.get("radius", radius_);
	extra_areas_ = areas.slice(1);
	rebuild();
}

Array TrafficSimulation::get_areas() const {
	Array out;
	Dictionary d;
	d["latitude"] = lat_;
	d["longitude"] = lon_;
	d["radius"] = radius_;
	out.push_back(d);
	out.append_array(extra_areas_);
	return out;
}

void TrafficSimulation::set_enabled(bool v) {
	if (enabled_ == v) return;
	enabled_ = v;
	if (!v) stop_all();
	if (state_ == State::Failed) state_ = State::Idle;
}

void TrafficSimulation::set_tileset_path(const String &v) {
	if (tileset_path_ == v) return;
	tileset_path_ = v;
	rebuild();
}

void TrafficSimulation::set_center_latitude(double v) {
	if (lat_ == v) return;
	lat_ = v;
	rebuild();
}

void TrafficSimulation::set_center_longitude(double v) {
	if (lon_ == v) return;
	lon_ = v;
	rebuild();
}

void TrafficSimulation::set_radius(double v) {
	if (radius_ == v) return;
	radius_ = v;
	rebuild();
}

void TrafficSimulation::set_car_density(double v) {
	car_density_ = std::max(0.0, v);
	if (engine_) engine_->set_densities(car_density_, ped_density_);
}

void TrafficSimulation::set_pedestrian_density(double v) {
	ped_density_ = std::max(0.0, v);
	if (engine_) engine_->set_densities(car_density_, ped_density_);
}

Dictionary TrafficSimulation::get_status() const {
	Dictionary d;
	static const char *names[] = {"idle", "building", "running", "failed"};
	d["state"] = enabled_ ? names[int(state_)] : "disabled";
	d["error"] = error_;
	d["drawn_cars"] = drawn_cars_;
	d["drawn_pedestrians"] = drawn_peds_;
	if (engine_) {
		const twin_traffic::EngineStatus s = engine_->status();
		d["engine"] = String(s.state.c_str());
		d["cars"] = s.cars;
		d["pedestrians"] = s.pedestrians;
		d["target_cars"] = s.target_cars;
		d["target_pedestrians"] = s.target_pedestrians;
		d["sim_time"] = s.sim_time;
		d["step_ms"] = s.step_ms;
		d["lane_km"] = s.lane_km;
		d["walk_km"] = s.walk_km;
		d["outside"] = s.outside;
		d["failed_routes"] = s.failed_routes;
	}
	if (state_ == State::Running || build_result_.ok) {
		d["edges"] = build_result_.stats.edges;
		d["signals"] = build_result_.stats.signals_placed;
		d["network_km"] = build_result_.stats.km;
	}
	return d;
}

} // namespace godot
