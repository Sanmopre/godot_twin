// Builds a SUMO road network for the traffic area from a 3D Tiles tileset (spain-tiler layout): the centrelines of
// the roads layer's ribbons (EXT_mesh_features / EXT_structural_metadata), clipped to the area, joined at shared
// vertices, and the furniture layer's traffic signals. Writes SUMO plain XML and runs netconvert. See sumo.md.
#pragma once

#include <atomic>
#include <string>
#include <vector>

namespace twin_traffic {

// A traffic area: the network is the union of the circles (one today; several when the area follows N cameras).
struct Circle {
	double lat_deg = 0, lon_deg = 0, radius_m = 0;
};

struct BuildOptions {
	std::string tileset_path;  // a world, area or layer tileset.json
	std::vector<Circle> circles;
	std::string cache_dir;   // the network goes to <cache_dir>/<key>/
	std::string netconvert;  // netconvert executable
	bool pedestrians = true;  // sidewalks on streets, pedestrian streets, crossings
	double snap = 6.0;        // join a dangling way end to a way within this distance (m)
	double snap_major = 30.0; // same for motorway / trunk ends aligned with the target (tunnel mouths)
	double edge_margin = 10.0; // roads are cut this far inside the circle: junction shapes and turnarounds at the
	                           // cut ends stay inside it (every agent position is inside the radius)
};

struct BuildStats {
	int tilesets = 0, road_tiles = 0, furniture_tiles = 0;
	int ways = 0, pieces = 0, nodes = 0, edges = 0, boundary_nodes = 0, snapped = 0;
	int signals_found = 0, signals_placed = 0, crossings_found = 0;
	double km = 0;  // centreline km of the edges written (one direction)
	double seconds = 0;
};

struct BuildResult {
	bool ok = false;
	bool cached = false;
	std::string error;
	std::string dir;       // folder of the network files
	std::string net_path;  // <dir>/net.net.xml
	double center_lat_deg = 0, center_lon_deg = 0;  // projection centre (transverse Mercator)
	BuildStats stats;
};

// Builds (or finds in the cache) the network. `cancel` may be set from another thread to stop early.
BuildResult build_network(const BuildOptions &options, const std::atomic<bool> *cancel = nullptr);

// Version of the builder's output: part of the cache key.
constexpr int kBuilderVersion = 2;

} // namespace twin_traffic
