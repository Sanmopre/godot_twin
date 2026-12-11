// traffic_cli: builds the traffic network of an area from a tileset and, optionally, runs SUMO on it headless.
// For building caches ahead of time, and for tests (no Godot needed).
//
//   traffic_cli --tileset <tileset.json> --lat <deg> --lon <deg> --radius <m> [--cache <dir>] [--netconvert <exe>]
//               [--no-pedestrians] [--run <seconds> [--cars <per km>] [--peds <per km>] [--time-scale <x>]]
//
// Exit code 0 when the network is built (and, with --run, the simulation ran with agents and none left the area).
#include "core/road_network.h"
#include "core/traffic_engine.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <thread>

using namespace twin_traffic;
namespace fs = std::filesystem;

static std::string self_dir(const char *argv0) {
	std::error_code ec;
	fs::path p = fs::absolute(fs::u8path(argv0), ec).parent_path();
	auto s = p.generic_u8string();
	return std::string(s.begin(), s.end());
}

int main(int argc, char **argv) {
	BuildOptions o;
	o.cache_dir = "traffic_cache";
	double run_seconds = 0, cars = 6, peds = 10, time_scale = 20;
	double lat = 0, lon = 0, radius = 0;
	for (int i = 1; i < argc; ++i) {
		auto next = [&](const char *name) -> const char * {
			if (i + 1 >= argc) {
				std::fprintf(stderr, "%s needs a value\n", name);
				std::exit(2);
			}
			return argv[++i];
		};
		const char *a = argv[i];
		if (!std::strcmp(a, "--tileset")) o.tileset_path = next(a);
		else if (!std::strcmp(a, "--lat")) lat = std::atof(next(a));
		else if (!std::strcmp(a, "--lon")) lon = std::atof(next(a));
		else if (!std::strcmp(a, "--radius")) radius = std::atof(next(a));
		else if (!std::strcmp(a, "--cache")) o.cache_dir = next(a);
		else if (!std::strcmp(a, "--netconvert")) o.netconvert = next(a);
		else if (!std::strcmp(a, "--no-pedestrians")) o.pedestrians = false;
		else if (!std::strcmp(a, "--run")) run_seconds = std::atof(next(a));
		else if (!std::strcmp(a, "--cars")) cars = std::atof(next(a));
		else if (!std::strcmp(a, "--peds")) peds = std::atof(next(a));
		else if (!std::strcmp(a, "--time-scale")) time_scale = std::atof(next(a));
		else {
			std::fprintf(stderr, "unknown argument %s\n", a);
			return 2;
		}
	}
	if (o.tileset_path.empty() || radius <= 0) {
		std::fprintf(stderr, "usage: traffic_cli --tileset <tileset.json> --lat <deg> --lon <deg> --radius <m> [...]\n");
		return 2;
	}
	if (o.netconvert.empty()) {
#ifdef _WIN32
		o.netconvert = self_dir(argv[0]) + "/netconvert.exe";
#else
		o.netconvert = self_dir(argv[0]) + "/netconvert";
#endif
	}
	o.circles.push_back({lat, lon, radius});
	const BuildResult r = build_network(o);
	if (!r.ok) {
		std::fprintf(stderr, "network: %s\n", r.error.c_str());
		return 1;
	}
	const BuildStats &s = r.stats;
	std::printf("network %s%s\n", r.net_path.c_str(), r.cached ? " (cached)" : "");
	std::printf("  tilesets %d, road tiles %d, furniture tiles %d\n", s.tilesets, s.road_tiles, s.furniture_tiles);
	std::printf("  ways %d, pieces %d, nodes %d (boundary %d), edges %d, %.1f km, snapped %d\n", s.ways, s.pieces, s.nodes,
			s.boundary_nodes, s.edges, s.km, s.snapped);
	std::printf("  signals %d found, %d placed; crossings %d; built in %.1f s\n", s.signals_found, s.signals_placed,
			s.crossings_found, s.seconds);
	if (run_seconds <= 0) return 0;

	EngineConfig c;
	c.net_path = r.net_path;
	c.work_dir = r.dir + "/run";
	c.center_lat_deg = r.center_lat_deg;
	c.center_lon_deg = r.center_lon_deg;
	c.circles = o.circles;
	c.car_density = cars;
	c.pedestrian_density = o.pedestrians ? peds : 0;
	c.time_scale = time_scale;
	c.car_types = {{"compact", 1, 3.26, 1.61, 1.32}, {"sedan", 1, 4.36, 1.94, 1.34}, {"suv", 1, 4.61, 2.07, 1.73}};
	TrafficEngine engine;
	if (!engine.start(c)) {
		std::fprintf(stderr, "engine: could not start\n");
		return 1;
	}
	double last_report = -60;
	EngineStatus st;
	int max_cars = 0, max_peds = 0;
	for (;;) {
		std::this_thread::sleep_for(std::chrono::milliseconds(50));
		st = engine.status();
		if (st.state == "failed" || st.state == "stopped") break;
		max_cars = std::max(max_cars, st.cars);
		max_peds = std::max(max_peds, st.pedestrians);
		if (st.state == "running" && st.sim_time - last_report >= 60) {
			last_report = st.sim_time;
			std::printf("  t=%5.0f s  cars %4d/%4d  pedestrians %4d/%4d  step %.1f ms  outside %d  failed routes %d\n",
					st.sim_time, st.cars, st.target_cars, st.pedestrians, st.target_pedestrians, st.step_ms, st.outside,
					st.failed_routes);
			std::fflush(stdout);
		}
		if (st.sim_time >= run_seconds) break;
	}
	engine.stop();
	if (st.state == "failed") {
		std::fprintf(stderr, "engine: %s\n", st.error.c_str());
		return 1;
	}
	std::printf("lanes %.1f km (%d edges), walkways %.1f km (%d edges), fringe %d in / %d out\n", st.lane_km, st.car_edges,
			st.walk_km, st.walk_edges, st.fringe_in, st.fringe_out);
	std::printf("max cars %d, max pedestrians %d, outside the area %d (cars %d, pedestrians %d, up to %.1f m)\n", max_cars,
			max_peds, st.outside, st.outside_cars, st.outside_peds, st.outside_max_m);
	return (max_cars > 0 && st.outside == 0) ? 0 : 1;
}
