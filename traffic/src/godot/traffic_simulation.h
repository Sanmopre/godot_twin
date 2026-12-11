// TrafficSimulation: visual-only car and pedestrian traffic on the roads of a tileset, inside a circle (sumo.md).
// Optional module of godot_twin: it talks to the core only through Godot calls on the scene's CesiumGeoreference.
#pragma once

#include "core/road_network.h"
#include "core/traffic_engine.h"

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>

#include <atomic>
#include <memory>
#include <thread>
#include <vector>

namespace godot {

class TrafficSimulation : public Node3D {
	GDCLASS(TrafficSimulation, Node3D)

public:
	TrafficSimulation();
	~TrafficSimulation() override;

	void _ready() override;
	void _process(double delta) override;
	void _exit_tree() override;

	// Called by GeoViews (group "geo_placers") once the floating origin is final for the frame.
	void place_on_origin();

	void set_area(double latitude, double longitude, double radius);
	// Several circles (Array of Dictionary {latitude, longitude, radius}): the network is their union.
	void set_areas(const Array &areas);
	Array get_areas() const;
	void rebuild();
	Dictionary get_status() const;
	// The transforms drawn this frame (engine frame): cars, or pedestrians. Also for tests (headless renderers keep
	// no MultiMesh data).
	TypedArray<Transform3D> get_drawn_transforms(bool pedestrians) const;

	void set_enabled(bool v);
	bool is_enabled() const { return enabled_; }
	void set_tileset_path(const String &v);
	String get_tileset_path() const { return tileset_path_; }
	void set_georeference(const NodePath &v) { georeference_ = v; }
	NodePath get_georeference() const { return georeference_; }
	void set_center_latitude(double v);
	double get_center_latitude() const { return lat_; }
	void set_center_longitude(double v);
	double get_center_longitude() const { return lon_; }
	void set_radius(double v);
	double get_radius() const { return radius_; }
	void set_car_density(double v);
	double get_car_density() const { return car_density_; }
	void set_max_cars(int v) { max_cars_ = v; }
	int get_max_cars() const { return max_cars_; }
	void set_pedestrian_density(double v);
	double get_pedestrian_density() const { return ped_density_; }
	void set_max_pedestrians(int v) { max_peds_ = v; }
	int get_max_pedestrians() const { return max_peds_; }
	void set_draw_distance_cars(double v) { draw_cars_ = v; }
	double get_draw_distance_cars() const { return draw_cars_; }
	void set_draw_distance_pedestrians(double v) { draw_peds_ = v; }
	double get_draw_distance_pedestrians() const { return draw_peds_; }
	void set_cars_dir(const String &v) { cars_dir_ = v; }
	String get_cars_dir() const { return cars_dir_; }
	void set_car_models(const PackedStringArray &v) { car_models_ = v; }
	PackedStringArray get_car_models() const { return car_models_; }
	void set_seed(int v) { seed_ = v; }
	int get_seed() const { return seed_; }
	void set_step_length(double v) { step_ = v; }
	double get_step_length() const { return step_; }
	void set_through_traffic(double v) { through_ = v; }
	double get_through_traffic() const { return through_; }
	void set_cache_dir(const String &v) { cache_dir_ = v; }
	String get_cache_dir() const { return cache_dir_; }
	void set_netconvert_path(const String &v) { netconvert_ = v; }
	String get_netconvert_path() const { return netconvert_; }

protected:
	static void _bind_methods();

private:
	enum class State { Idle, Building, Running, Failed };

	void start_build();
	void stop_all();
	void start_engine();
	void ensure_visuals();
	Object *find_georeference() const;
	String resolve_netconvert() const;
	bool geo_views_drive() const;

	// properties
	bool enabled_ = false;
	String tileset_path_;
	NodePath georeference_;
	double lat_ = 0, lon_ = 0, radius_ = 1500;
	Array extra_areas_;  // circles after the first (set_areas)
	double car_density_ = 6.0, ped_density_ = 10.0;  // "mid"
	int max_cars_ = 3000, max_peds_ = 2000;
	double draw_cars_ = 1200, draw_peds_ = 300;
	String cars_dir_ = "res://addons/twin_traffic/assets/cars";
	PackedStringArray car_models_;
	int seed_ = 1;
	double step_ = 0.5, through_ = 0.3;
	String cache_dir_ = "user://twin_traffic";
	String netconvert_;

	// runtime
	State state_ = State::Idle;
	String error_;
	std::thread build_thread_;
	std::atomic<bool> build_done_{false};
	std::atomic<bool> build_cancel_{false};
	twin_traffic::BuildResult build_result_;
	twin_traffic::BuildOptions build_options_;
	std::unique_ptr<twin_traffic::TrafficEngine> engine_;
	uint64_t placed_frame_ = 0;
	int drawn_cars_ = 0, drawn_peds_ = 0;

	struct CarVisual {
		String name;
		Ref<ArrayMesh> mesh;
		Ref<MultiMesh> multimesh;
		MultiMeshInstance3D *instance = nullptr;
		double length = 4.5, width = 1.8, height = 1.5;
	};
	std::vector<CarVisual> cars_;
	Ref<MultiMesh> ped_multimesh_;
	MultiMeshInstance3D *ped_instance_ = nullptr;
	bool visuals_ready_ = false;
	std::vector<std::vector<float>> car_buf_;  // last frame, 12 floats per car (per car type)
	std::vector<float> ped_buf_;               // 16 per pedestrian (transform + colour)
};

} // namespace godot
