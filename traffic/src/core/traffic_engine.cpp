#include "traffic_engine.h"

#include <libsumo/libsumo.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <map>
#include <random>
#include <string>
#include <unordered_map>
#include <vector>

namespace fs = std::filesystem;

namespace twin_traffic {

namespace {

std::atomic<bool> g_libsumo_busy{false};  // libsumo is one simulation per process

double now_s() {
	return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

// Where trips start and end inside the area, by road class (0: never; through traffic uses the fringe instead).
double trip_weight(const std::string &cls) {
	if (cls == "residential" || cls == "tertiary") return 1.0;
	if (cls == "unclassified" || cls == "secondary") return 0.8;
	if (cls == "living_street" || cls == "primary") return 0.6;
	if (cls == "primary_link" || cls == "secondary_link" || cls == "tertiary_link") return 0.2;
	return 0.0;
}

struct Pool {
	std::vector<std::string> edges;
	std::vector<double> cumulative;
	std::vector<double> length;
	std::vector<std::array<double, 2>> centre;
	void add(const std::string &e, double w, double len, std::array<double, 2> c) {
		if (w <= 0) return;
		edges.push_back(e);
		cumulative.push_back((cumulative.empty() ? 0.0 : cumulative.back()) + w);
		length.push_back(len);
		centre.push_back(c);
	}
	bool empty() const { return edges.empty(); }
	size_t pick(std::mt19937 &rng) const {
		std::uniform_real_distribution<double> u(0.0, cumulative.back());
		return size_t(std::upper_bound(cumulative.begin(), cumulative.end(), u(rng)) - cumulative.begin()) %
				edges.size();
	}
};

bool allows(const std::string &lane, const char *vclass) {
	const std::vector<std::string> a = libsumo::Lane::getAllowed(lane);
	return a.empty() || std::find(a.begin(), a.end(), vclass) != a.end();
}

} // namespace

TrafficEngine::TrafficEngine() = default;

TrafficEngine::~TrafficEngine() { stop(); }

bool TrafficEngine::start(const EngineConfig &config) {
	if (running()) return false;
	bool expected = false;
	if (!g_libsumo_busy.compare_exchange_strong(expected, true)) return false;
	cfg_ = config;
	if (cfg_.car_types.empty()) cfg_.car_types.push_back(CarType{"car"});
	car_density_ = cfg_.car_density;
	ped_density_ = cfg_.pedestrian_density;
	tm_ = TransverseMercator(cfg_.center_lat_deg * kDeg, cfg_.center_lon_deg * kDeg);
	{
		std::lock_guard<std::mutex> lock(mutex_);
		prev_.reset();
		last_.reset();
		status_ = EngineStatus{};
		status_.state = "loading";
	}
	stop_ = false;
	start_wall_ = now_s();
	thread_ = std::thread([this] { run(); });
	return true;
}

void TrafficEngine::stop() {
	stop_ = true;
	if (thread_.joinable()) thread_.join();
}

void TrafficEngine::set_densities(double cars, double pedestrians) {
	car_density_ = std::max(0.0, cars);
	ped_density_ = std::max(0.0, pedestrians);
}

void TrafficEngine::snapshots(std::shared_ptr<const Snapshot> &previous, std::shared_ptr<const Snapshot> &latest) const {
	std::lock_guard<std::mutex> lock(mutex_);
	previous = prev_;
	latest = last_;
}

double TrafficEngine::render_time() const { return (now_s() - start_wall_) * cfg_.time_scale - cfg_.step; }

EngineStatus TrafficEngine::status() const {
	std::lock_guard<std::mutex> lock(mutex_);
	return status_;
}

void TrafficEngine::run() {
	auto set_state = [this](const std::string &state, const std::string &error = "") {
		std::lock_guard<std::mutex> lock(mutex_);
		status_.state = state;
		if (!error.empty()) status_.error = error;
	};
	std::error_code ec;
	fs::create_directories(fs::u8path(cfg_.work_dir), ec);
	const fs::path work = fs::u8path(cfg_.work_dir);
	auto u8 = [](const fs::path &p) {
		auto s = p.generic_u8string();
		return std::string(s.begin(), s.end());
	};

	// Vehicle and pedestrian types.
	{
		std::ofstream f(work / "vtypes.add.xml");
		f << "<additional>\n";
		char buf[512];
		for (size_t i = 0; i < cfg_.car_types.size(); ++i) {
			const CarType &t = cfg_.car_types[i];
			std::snprintf(buf, sizeof buf,
					"  <vType id=\"car%zu\" vClass=\"passenger\" length=\"%.2f\" width=\"%.2f\" height=\"%.2f\" minGap=\"2.0\""
					" speedFactor=\"normc(1,0.1,0.6,1.3)\" sigma=\"0.5\"/>\n",
					i, t.length, t.width, t.height);
			f << buf;
		}
		f << "  <vType id=\"ped\" vClass=\"pedestrian\" speedFactor=\"normc(1,0.15,0.6,1.4)\"/>\n";
		f << "</additional>\n";
	}

	bool loaded = false;
	try {
		std::vector<std::string> args = {
				"-n", cfg_.net_path,
				"-a", u8(work / "vtypes.add.xml"),
				"--step-length", std::to_string(cfg_.step),
				"--seed", std::to_string(cfg_.seed),
				"--xml-validation", "never",  // never fetch schemas (offline)
				"--xml-validation.net", "never",
				"--xml-validation.routes", "never",
				"--no-step-log", "true",
				"--no-warnings", "true",
				"--duration-log.disable", "true",
				"--log", u8(work / "sumo.log"),
				"--time-to-teleport", "60",
				"--max-depart-delay", "20",
				"--ignore-route-errors", "true",
				"--collision.action", "warn",
				"--pedestrian.model", "striping",
				"--routing-algorithm", "astar",
		};
		libsumo::Simulation::load(args);
		loaded = true;

		// Edges: where cars and people may start and end.
		Pool trips, fringe_in, fringe_out, walks;
		double lane_km = 0, walk_km = 0;
		int car_edges = 0, walk_edges = 0;
		for (const std::string &e : libsumo::Edge::getIDList()) {
			if (e.empty() || e[0] == ':') continue;
			const int lanes = libsumo::Edge::getLaneNumber(e);
			int car_lanes = 0;
			bool walk = false;
			double len = 0;
			for (int i = 0; i < lanes; ++i) {
				const std::string lane = e + "_" + std::to_string(i);
				len = libsumo::Lane::getLength(lane);
				if (allows(lane, "passenger")) ++car_lanes;
				if (allows(lane, "pedestrian")) walk = true;
			}
			const libsumo::TraCIPositionVector shape = libsumo::Lane::getShape(e + "_0");
			std::array<double, 2> c{0, 0};
			if (!shape.value.empty()) c = {shape.value[shape.value.size() / 2].x, shape.value[shape.value.size() / 2].y};
			const std::string cls = libsumo::Edge::getParameter(e, "cls");
			if (car_lanes > 0) {
				++car_edges;
				lane_km += len * car_lanes / 1000.0;
				if (len > 15.0) trips.add(e, trip_weight(cls) * len * car_lanes, len, c);
				const std::string from = libsumo::Edge::getFromJunction(e), to = libsumo::Edge::getToJunction(e);
				if (!from.empty() && from[0] == 'b' && cls != "service") fringe_in.add(e, car_lanes, len, c);
				if (!to.empty() && to[0] == 'b' && cls != "service") fringe_out.add(e, car_lanes, len, c);
			}
			if (walk && cls != "motorway" && cls != "trunk" && len > 5.0) {
				++walk_edges;
				walk_km += len / 1000.0;
				walks.add(e, len, len, c);
			}
		}
		{
			std::lock_guard<std::mutex> lock(mutex_);
			status_.lane_km = lane_km;
			status_.walk_km = walk_km;
			status_.car_edges = car_edges;
			status_.walk_edges = walk_edges;
			status_.fringe_in = int(fringe_in.edges.size());
			status_.fringe_out = int(fringe_out.edges.size());
			status_.state = "running";
		}

		std::mt19937 rng(uint32_t(cfg_.seed));
		std::uniform_real_distribution<double> u01(0.0, 1.0);
		uint32_t next_car = 1, next_ped = 0x80000000u;
		std::unordered_map<std::string, uint8_t> car_type_of;  // vehicle id -> type index
		std::vector<double> type_cum;
		for (const CarType &t : cfg_.car_types) type_cum.push_back((type_cum.empty() ? 0 : type_cum.back()) + std::max(0.0, t.weight));
		if (type_cum.back() <= 0) type_cum.assign(type_cum.size(), 1.0);
		auto pick_type = [&]() -> uint8_t {
			const double r = u01(rng) * type_cum.back();
			return uint8_t(std::min<size_t>(size_t(std::upper_bound(type_cum.begin(), type_cum.end(), r) - type_cum.begin()),
					type_cum.size() - 1));
		};
		int failed = 0;
		double t = 0, step_cost = 0;
		bool first = true, filled = false;

		auto add_car = [&](bool initial) {
			const bool through = !fringe_in.empty() && !fringe_out.empty() && u01(rng) < cfg_.through_traffic;
			const bool from_edge = through && (!initial || u01(rng) < 0.5);
			for (int attempt = 0; attempt < 4; ++attempt) {
				const Pool &op = (from_edge || trips.empty()) ? fringe_in : trips;
				const Pool &dp = (through || trips.empty()) ? fringe_out : trips;
				if (op.empty() || dp.empty()) return;
				const size_t oi = op.pick(rng), di = dp.pick(rng);
				if (&op == &dp && oi == di) continue;
				const uint8_t type = pick_type();
				const std::string vtype = "car" + std::to_string(type);
				const libsumo::TraCIStage route = libsumo::Simulation::findRoute(op.edges[oi], dp.edges[di], vtype);
				if (route.edges.size() < 1) {
					++failed;
					continue;
				}
				const std::string id = "c" + std::to_string(next_car++);
				libsumo::Route::add("r" + id, route.edges);
				// First fill: anywhere along the first edge, so the area is not empty at the start.
				const bool spread = initial || &op == &trips;
				libsumo::Vehicle::add(id, "r" + id, vtype, "now", "best", spread ? "random_free" : "base", "max");
				car_type_of[id] = type;
				return;
			}
		};
		auto add_person = [&]() {
			if (walks.empty()) return;
			for (int attempt = 0; attempt < 4; ++attempt) {
				const size_t oi = walks.pick(rng), di = walks.pick(rng);
				if (oi == di) continue;
				const double d = std::hypot(walks.centre[oi][0] - walks.centre[di][0], walks.centre[oi][1] - walks.centre[di][1]);
				if (d < 150.0 || d > 1500.0) continue;
				const std::vector<libsumo::TraCIStage> stages =
						libsumo::Simulation::findIntermodalRoute(walks.edges[oi], walks.edges[di], "", -1., 0, -1., -1.,
								u01(rng) * walks.length[oi]);
				bool has_walk = false;
				for (const auto &s : stages) has_walk |= !s.edges.empty();
				if (!has_walk) {
					++failed;
					continue;
				}
				const std::string id = "p" + std::to_string(next_ped++ & 0x7fffffffu);
				libsumo::Person::add(id, walks.edges[oi], u01(rng) * walks.length[oi], libsumo::DEPARTFLAG_NOW, "ped");
				for (const auto &s : stages) libsumo::Person::appendStage(id, s);
				return;
			}
		};

		while (!stop_) {
			// Real time: step when the wall clock reaches the next step.
			const double target = (now_s() - start_wall_) * cfg_.time_scale;
			if (!first && t + cfg_.step > target) {
				const double wait = std::min(cfg_.step, (t + cfg_.step - target) / cfg_.time_scale);
				std::this_thread::sleep_for(std::chrono::duration<double>(std::max(0.001, wait)));
				continue;
			}
			if (target - t > 5.0) start_wall_ += (target - t - cfg_.step) / cfg_.time_scale;  // too slow: drop time
			const double c0 = now_s();

			// Demand: towards the target counts, a slice per step; trim when the density was lowered.
			const int target_cars = std::min(cfg_.max_cars, int(std::lround(car_density_.load() * lane_km)));
			const int target_peds = std::min(cfg_.max_pedestrians, int(std::lround(ped_density_.load() * walk_km)));
			const int cars = libsumo::Vehicle::getIDCount() + int(libsumo::Simulation::getPendingVehicles().size());
			const int peds = libsumo::Person::getIDCount();
			const int car_slice = first ? target_cars : std::max(2, target_cars / 40);
			for (int i = 0; i < std::min(target_cars - cars, car_slice); ++i) add_car(first);
			const int ped_slice = first ? target_peds : std::max(2, target_peds / 40);
			for (int i = 0; i < std::min(target_peds - peds, ped_slice); ++i) add_person();
			if (cars > target_cars + target_cars / 10 + 2) {
				std::vector<std::string> ids = libsumo::Vehicle::getIDList();
				std::shuffle(ids.begin(), ids.end(), rng);
				for (int i = 0; i < cars - target_cars && i < int(ids.size()); ++i) libsumo::Vehicle::remove(ids[size_t(i)]);
			}
			if (peds > target_peds + target_peds / 10 + 2) {
				std::vector<std::string> ids = libsumo::Person::getIDList();
				std::shuffle(ids.begin(), ids.end(), rng);
				for (int i = 0; i < peds - target_peds && i < int(ids.size()); ++i) libsumo::Person::remove(ids[size_t(i)]);
			}
			first = false;

			libsumo::Simulation::step();
			t = libsumo::Simulation::getTime();
			for (const std::string &id : libsumo::Simulation::getArrivedIDList()) car_type_of.erase(id);

			// Snapshot, in ECEF.
			auto snap = std::make_shared<Snapshot>();
			snap->sim_time = t;
			int outside = 0, outside_cars = 0, outside_peds = 0;
			double outside_max = 0;
			int invalid = 0;
			// false for agents with no position this step (teleporting, between stages): not drawn
			auto place = [&](Agent &a, const libsumo::TraCIPosition &p, double angle_deg, double slope_deg) -> bool {
				if (!std::isfinite(p.x) || !std::isfinite(p.y) || std::fabs(p.x) > 1e7 || std::fabs(p.y) > 1e7) {
					++invalid;
					return false;
				}
				if (!std::isfinite(angle_deg)) angle_deg = 0;
				if (!std::isfinite(slope_deg)) slope_deg = 0;
				double lat, lon;
				tm_.inverse(p.x, p.y, lat, lon);
				const double z = p.z == libsumo::INVALID_DOUBLE_VALUE ? 0.0 : p.z;
				const Vec3d e = geodetic_to_ecef(lat, lon, z);
				const double ang = angle_deg * kDeg;
				double lat1, lon1;
				tm_.inverse(p.x + std::sin(ang), p.y + std::cos(ang), lat1, lon1);
				const Vec3d e1 = geodetic_to_ecef(lat1, lon1, z + std::tan(std::clamp(slope_deg, -45.0, 45.0) * kDeg));
				const Vec3d up0 = ellipsoid_up(lat, lon);
				Vec3d fwd = normalized(sub(e1, e));
				if (a.kind == 1) fwd = normalized(sub(fwd, scale(up0, dot(fwd, up0))));
				const Vec3d left = normalized(cross(up0, fwd));
				const Vec3d up = cross(fwd, left);
				for (int k = 0; k < 3; ++k) {
					a.ecef[k] = e[size_t(k)];
					a.forward[k] = float(fwd[size_t(k)]);
					a.up[k] = float(up[size_t(k)]);
				}
				double beyond = 1e18;
				for (const Circle &c : cfg_.circles) {
					double cx, cy;
					tm_.forward(c.lat_deg * kDeg, c.lon_deg * kDeg, cx, cy);
					beyond = std::min(beyond, std::hypot(p.x - cx, p.y - cy) - c.radius_m);
				}
				if (beyond > 0.0) {
					++outside;
					outside_max = std::max(outside_max, beyond);
					(a.kind ? outside_peds : outside_cars)++;
				}
				return true;
			};
			const std::vector<std::string> vids = libsumo::Vehicle::getIDList();
			const std::vector<std::string> pids = libsumo::Person::getIDList();
			snap->agents.reserve(vids.size() + pids.size());
			for (const std::string &id : vids) {
				Agent a{};
				a.key = uint32_t(std::strtoul(id.c_str() + 1, nullptr, 10));
				a.kind = 0;
				auto it = car_type_of.find(id);
				a.type = it != car_type_of.end() ? it->second : 0;
				a.signals = uint16_t(libsumo::Vehicle::getSignals(id));
				a.speed = float(libsumo::Vehicle::getSpeed(id));
				a.distance = float(libsumo::Vehicle::getDistance(id));
				if (place(a, libsumo::Vehicle::getPosition3D(id), libsumo::Vehicle::getAngle(id), libsumo::Vehicle::getSlope(id)))
					snap->agents.push_back(a);
			}
			for (const std::string &id : pids) {
				Agent a{};
				a.key = uint32_t(std::strtoul(id.c_str() + 1, nullptr, 10)) | 0x80000000u;
				a.kind = 1;
				a.type = uint8_t(a.key % 8);
				a.speed = float(libsumo::Person::getSpeed(id));
				if (place(a, libsumo::Person::getPosition3D(id), libsumo::Person::getAngle(id), 0.0)) snap->agents.push_back(a);
			}
			std::sort(snap->agents.begin(), snap->agents.end(), [](const Agent &x, const Agent &y) { return x.key < y.key; });
			// (the first step, which fills the area with every trip at once, is left out)
			const double cost = (now_s() - c0) * 1000.0;
			if (!filled) filled = true;
			else step_cost = step_cost == 0 ? cost : step_cost * 0.95 + cost * 0.05;
			{
				std::lock_guard<std::mutex> lock(mutex_);
				prev_ = last_;
				last_ = snap;
				status_.cars = int(vids.size());
				status_.pedestrians = int(pids.size());
				status_.target_cars = target_cars;
				status_.target_pedestrians = target_peds;
				status_.sim_time = t;
				status_.step_ms = step_cost;
				status_.outside += outside;
				status_.outside_cars += outside_cars;
				status_.outside_peds += outside_peds;
				status_.outside_max_m = std::max(status_.outside_max_m, outside_max);
				status_.failed_routes = failed;
			}
		}
	} catch (const std::exception &e) {
		set_state("failed", std::string("SUMO: ") + e.what());
	}
	if (loaded) {
		try {
			libsumo::Simulation::close();
		} catch (...) {
		}
	}
	{
		std::lock_guard<std::mutex> lock(mutex_);
		if (status_.state != "failed") status_.state = "stopped";
	}
	g_libsumo_busy = false;
}

} // namespace twin_traffic
