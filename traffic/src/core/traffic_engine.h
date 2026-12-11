// Runs SUMO (libsumo) on a worker thread over a network made by build_network(): keeps the configured number of
// cars and pedestrians moving between random places inside the area, in real time, and publishes snapshots of their
// positions in ECEF. libsumo is a process-wide singleton: only one TrafficEngine may run at a time.
#pragma once

#include "geo.h"
#include "road_network.h"

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace twin_traffic {

struct CarType {
	std::string name;
	double weight = 1.0;
	double length = 4.5, width = 1.8, height = 1.5;
};

struct EngineConfig {
	std::string net_path;   // from BuildResult
	std::string work_dir;   // vehicle types, log
	double center_lat_deg = 0, center_lon_deg = 0;  // the network's projection centre (BuildResult)
	std::vector<Circle> circles;  // the traffic area (agents outside it are a bug: counted in Status)
	double step = 0.5;           // simulation step, s
	int seed = 1;
	double car_density = 6.0;         // cars per km of drivable lane
	double pedestrian_density = 10.0; // people per km of walkable lane
	int max_cars = 3000;
	int max_pedestrians = 2000;
	double through_traffic = 0.3;     // share of cars entering / leaving at the area's edge
	double time_scale = 1.0;
	std::vector<CarType> car_types;   // at least one
};

struct Agent {
	uint32_t key;      // stable per agent
	uint8_t kind;      // 0 car, 1 pedestrian
	uint8_t type;      // car type index / pedestrian colour index
	uint16_t signals;  // SUMO signal bits (brake light 0x8, blinkers...)
	double ecef[3];
	float forward[3];  // unit vectors, ECEF
	float up[3];
	float speed;
	float distance;    // odometer, m (wheel rotation)
};

struct Snapshot {
	double sim_time = 0;
	std::vector<Agent> agents;  // sorted by key
};

struct EngineStatus {
	std::string state = "stopped";  // stopped, loading, running, failed
	std::string error;
	int cars = 0, pedestrians = 0;
	int target_cars = 0, target_pedestrians = 0;
	double sim_time = 0;
	double step_ms = 0;          // average wall time of a step (simulation + snapshot)
	double lane_km = 0, walk_km = 0;
	int car_edges = 0, walk_edges = 0, fringe_in = 0, fringe_out = 0;
	int outside = 0;             // agent-steps seen outside the area (should stay 0)
	double outside_max_m = 0;    // farthest beyond the edge
	int outside_cars = 0, outside_peds = 0;
	int failed_routes = 0;
};

class TrafficEngine {
public:
	TrafficEngine();
	~TrafficEngine();

	bool start(const EngineConfig &config);  // false if one is already running in this process
	void stop();
	bool running() const { return thread_.joinable(); }

	void set_densities(double cars, double pedestrians);
	// The latest snapshots: `previous` may be null. Snapshots are immutable once published.
	void snapshots(std::shared_ptr<const Snapshot> &previous, std::shared_ptr<const Snapshot> &latest) const;
	// Simulation time the renderer should show now (real time since the start, one step behind).
	double render_time() const;
	EngineStatus status() const;

private:
	void run();

	EngineConfig cfg_;
	std::thread thread_;
	std::atomic<bool> stop_{false};
	std::atomic<double> car_density_{0}, ped_density_{0};
	mutable std::mutex mutex_;
	std::shared_ptr<const Snapshot> prev_, last_;
	EngineStatus status_;
	double start_wall_ = 0;
	TransverseMercator tm_;
};

} // namespace twin_traffic
