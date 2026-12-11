#include "road_network.h"

#include "geo.h"
#include "glb.h"
#include "json.h"
#include "process.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <numeric>
#include <set>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace fs = std::filesystem;

namespace twin_traffic {

namespace {

// ---------------------------------------------------------------------------------------------- road classes
struct RoadClass {
	const char *highway;
	int priority;
	int lanes;       // per direction
	double speed;    // km/h
	bool oneway;     // implied one-way
	bool sidewalk;   // gets sidewalks when pedestrians are on
	const char *allow;     // nullptr: SUMO default (everything)
	const char *disallow;  // nullptr: nothing
};

// Urban defaults for Spain (30 km/h on single-lane streets, 50 on main streets); the tileset has no maxspeed.
const RoadClass kClasses[] = {
		{"motorway", 13, 2, 120, true, false, nullptr, "pedestrian bicycle"},
		{"motorway_link", 12, 1, 60, true, false, nullptr, "pedestrian bicycle"},
		{"trunk", 12, 2, 100, false, false, nullptr, "pedestrian"},
		{"trunk_link", 11, 1, 50, false, false, nullptr, "pedestrian"},
		{"primary", 11, 1, 50, false, true, nullptr, nullptr},
		{"primary_link", 10, 1, 40, false, true, nullptr, nullptr},
		{"secondary", 10, 1, 50, false, true, nullptr, nullptr},
		{"secondary_link", 9, 1, 40, false, true, nullptr, nullptr},
		{"tertiary", 9, 1, 40, false, true, nullptr, nullptr},
		{"tertiary_link", 8, 1, 30, false, true, nullptr, nullptr},
		{"unclassified", 7, 1, 40, false, true, nullptr, nullptr},
		{"residential", 6, 1, 30, false, true, nullptr, nullptr},
		{"living_street", 5, 1, 20, false, false, nullptr, nullptr},
		{"service", 4, 1, 20, false, false, nullptr, nullptr},
		{"busway", 8, 1, 50, false, false, "bus", nullptr},
		{"pedestrian", 2, 1, 10, false, false, "pedestrian", nullptr},
};

const RoadClass *road_class(const std::string &highway) {
	for (const RoadClass &c : kClasses)
		if (highway == c.highway) return &c;
	return nullptr;
}

bool major(const std::string &highway) {
	return highway == "motorway" || highway == "trunk" || highway == "motorway_link" || highway == "trunk_link";
}

// ---------------------------------------------------------------------------------------------- data
struct WayAttr {
	std::string osm_id, highway, oneway, name;
	double lanes = -1, width = 0, layer = 0;
	bool bridge = false;
};

struct RawWay {
	WayAttr attr;
	std::map<int64_t, Vec3d> centre;  // quantized v -> ECEF
};

struct Pt {
	double x, y, z;
};

struct Piece {
	int way = 0;        // index into ways
	std::vector<Pt> pts;
	bool fringe_start = false, fringe_end = false;
	std::vector<int> node;  // per vertex: graph node id or -1
};

struct Feature {
	std::string kind;
	double x = 0, y = 0;
};

std::string read_text(const fs::path &p) {
	std::ifstream f(p, std::ios::binary);
	std::stringstream ss;
	ss << f.rdbuf();
	return ss.str();
}

std::string to_utf8(const fs::path &p) {
	auto u8 = p.generic_u8string();
	return std::string(u8.begin(), u8.end());
}

uint64_t fnv(uint64_t h, const std::string &s) {
	for (unsigned char c : s) {
		h ^= c;
		h *= 1099511628211ull;
	}
	return h;
}

std::string xml_escape(const std::string &s) {
	std::string o;
	for (char c : s) {
		switch (c) {
			case '&': o += "&amp;"; break;
			case '<': o += "&lt;"; break;
			case '>': o += "&gt;"; break;
			case '"': o += "&quot;"; break;
			default:
				if ((unsigned char)c >= 0x20 || c == '\t') o += c;
		}
	}
	return o;
}

// ---------------------------------------------------------------------------------------------- the builder
class Builder {
public:
	Builder(const BuildOptions &o, const std::atomic<bool> *cancel) : o_(o), cancel_(cancel) {}

	BuildResult run() {
		const auto t0 = std::chrono::steady_clock::now();
		BuildResult r;
		if (o_.circles.empty() || o_.circles[0].radius_m <= 0) return fail(r, "no traffic area (circle) given");
		r.center_lat_deg = o_.circles[0].lat_deg;
		r.center_lon_deg = o_.circles[0].lon_deg;
		tm_ = TransverseMercator(r.center_lat_deg * kDeg, r.center_lon_deg * kDeg);
		for (const Circle &c : o_.circles) {
			double x, y;
			tm_.forward(c.lat_deg * kDeg, c.lon_deg * kDeg, x, y);
			circles_.push_back({x, y, std::max(c.radius_m - o_.edge_margin, c.radius_m * 0.5)});
		}

		// 1. The tiles of the roads and furniture layers that touch the area (tileset JSON only: cheap).
		std::error_code ec;
		const fs::path root = fs::u8path(o_.tileset_path);
		if (!fs::exists(root, ec)) return fail(r, "no tileset at " + o_.tileset_path);
		if (!visit_tileset(root, "")) return fail(r, error_);
		stats_.tilesets = int(tileset_files_.size());
		stats_.road_tiles = int(road_tiles_.size());
		stats_.furniture_tiles = int(furniture_tiles_.size());
		if (road_tiles_.empty()) return fail(r, "the tileset has no roads layer tiles in the traffic area");

		// 2. The cache key: builder version, options, circles and every tileset file read (path, size, time).
		uint64_t h = 1469598103934665603ull;
		h = fnv(h, "v" + std::to_string(kBuilderVersion) + (o_.pedestrians ? "p" : "n") + std::to_string(o_.snap) + "/" +
						std::to_string(o_.snap_major) + "/" + std::to_string(o_.edge_margin));
		for (const Circle &c : o_.circles) {
			char buf[128];
			std::snprintf(buf, sizeof buf, "%.5f,%.5f,%.0f;", c.lat_deg, c.lon_deg, c.radius_m);
			h = fnv(h, buf);
		}
		for (const fs::path &p : tileset_files_) {
			h = fnv(h, to_utf8(fs::absolute(p, ec)));
			h = fnv(h, std::to_string(fs::file_size(p, ec)));
			h = fnv(h, std::to_string(fs::last_write_time(p, ec).time_since_epoch().count()));
		}
		char key[32];
		std::snprintf(key, sizeof key, "%016llx", (unsigned long long)h);
		const fs::path dir = fs::u8path(o_.cache_dir) / key;
		r.dir = to_utf8(dir);
		r.net_path = to_utf8(dir / "net.net.xml");
		if (fs::exists(dir / "net.net.xml", ec) && fs::exists(dir / "network.json", ec)) {
			r.ok = true;
			r.cached = true;
			read_stats(dir / "network.json", r.stats);
			return r;
		}
		fs::create_directories(dir, ec);
		if (ec) return fail(r, "cannot create " + to_utf8(dir) + ": " + ec.message());

		// 3. Centrelines and furniture from the tiles.
		for (const fs::path &p : road_tiles_) {
			if (cancelled()) return fail(r, "cancelled");
			read_road_tile(p);
		}
		for (const fs::path &p : furniture_tiles_) {
			if (cancelled()) return fail(r, "cancelled");
			read_furniture_tile(p);
		}
		stats_.ways = int(ways_.size());

		// 4. Ways -> pieces inside the area -> graph -> edges.
		make_pieces();
		cluster();
		if (snap_ends() > 0) cluster();
		make_edges();
		place_signals();
		if (edges_.empty()) return fail(r, "no drivable road inside the traffic area");

		// 5. SUMO plain XML and netconvert.
		if (!write_plain(dir)) return fail(r, error_);
		if (cancelled()) return fail(r, "cancelled");
		std::vector<std::string> args = {
				"--node-files", to_utf8(dir / "nodes.nod.xml"),
				"--edge-files", to_utf8(dir / "edges.edg.xml"),
				"--type-files", to_utf8(dir / "types.typ.xml"),
				"--output-file", to_utf8(dir / "net.net.xml.part"),
				"--xml-validation", "never",  // never fetch schemas (offline)
				"--offset.disable-normalization", "true",
				"--junctions.join", "true",
				"--tls.join", "true",
				"--tls.guess-signals", "false",
				"--roundabouts.guess", "true",
				"--ramps.guess", "true",
				"--no-turnarounds.except-deadend", "true",
				"--keep-edges.components", "1",
				"--geometry.remove", "true",
				"--output.street-names", "true",
				"--output.original-names", "true",
				"--ignore-errors", "true",
		};
		if (o_.pedestrians) {
			args.insert(args.end(), {"--crossings.guess", "true", "--walkingareas", "true"});
		}
		std::string err;
		const int code = run_process(o_.netconvert, args, to_utf8(dir / "netconvert.log"), err);
		if (code != 0 || !fs::exists(dir / "net.net.xml.part", ec)) {
			return fail(r, code < 0 ? err : "netconvert failed (exit " + std::to_string(code) + "), see " +
							to_utf8(dir / "netconvert.log"));
		}
		fs::rename(dir / "net.net.xml.part", dir / "net.net.xml", ec);
		if (ec) return fail(r, "cannot rename the network: " + ec.message());

		stats_.seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
		write_stats(dir / "network.json", r);
		r.stats = stats_;
		r.ok = true;
		return r;
	}

private:
	const BuildOptions &o_;
	const std::atomic<bool> *cancel_;
	std::string error_;
	TransverseMercator tm_;
	struct C {
		double x, y, r;
	};
	std::vector<C> circles_;
	BuildStats stats_;

	std::vector<fs::path> tileset_files_, road_tiles_, furniture_tiles_;
	std::vector<RawWay> ways_;
	std::unordered_map<std::string, int> way_index_;
	std::vector<Feature> features_;
	std::set<std::string> feature_ids_;
	std::vector<Piece> pieces_;

	struct Node {
		double x = 0, y = 0, z = 0;
		int n = 0;  // members averaged
		bool boundary = false;
		bool signal = false;
		int degree = 0;
	};
	std::vector<Node> nodes_;

	struct Edge {
		std::string id;
		int from, to;
		int way;
		std::vector<Pt> shape;
	};
	std::vector<Edge> edges_;

	bool cancelled() const { return cancel_ && cancel_->load(); }

	BuildResult &fail(BuildResult &r, const std::string &why) {
		r.ok = false;
		r.error = why;
		return r;
	}

	// ------------------------------------------------------------------------------------------ tileset traversal
	bool region_touches(const json::Value &bv) const {
		const json::Value &reg = bv["region"];
		if (reg.size() != 6) return true;  // box / sphere: not pruned
		const double w = reg[0].num(), s = reg[1].num(), e = reg[2].num(), n = reg[3].num();
		for (const Circle &c : o_.circles) {
			const double lat = c.lat_deg * kDeg, lon = c.lon_deg * kDeg;
			const double clat = std::clamp(lat, s, n), clon = std::clamp(lon, w, e);
			const double dy = (lat - clat) * 6378137.0, dx = (lon - clon) * 6378137.0 * std::cos(lat);
			if (std::hypot(dx, dy) <= c.radius_m + 100.0) return true;
		}
		return false;
	}

	bool visit_tileset(const fs::path &path, std::string layer) {
		if (tileset_files_.size() > 10000) {
			error_ = "too many nested tilesets";
			return false;
		}
		json::Value doc;
		try {
			doc = json::parse(read_text(path));
		} catch (const std::exception &e) {
			error_ = to_utf8(path) + ": " + e.what();
			return false;
		}
		tileset_files_.push_back(path);
		const std::string own = doc["asset"]["extras"]["layer"].str();
		if (!own.empty()) layer = own;
		if (!layer.empty() && layer != "roads" && layer != "furniture") return true;  // terrain, buildings...
		const fs::path dir = path.parent_path();
		std::function<bool(const json::Value &)> walk = [&](const json::Value &tile) -> bool {
			if (!region_touches(tile["boundingVolume"])) return true;
			auto content = [&](const json::Value &c) -> bool {
				std::string uri = c["uri"].str();
				if (uri.empty()) uri = c["url"].str();
				if (uri.empty()) return true;
				const fs::path p = (dir / fs::u8path(uri)).lexically_normal();
				std::string ext = to_utf8(p.extension());
				std::transform(ext.begin(), ext.end(), ext.begin(), ::tolower);
				if (ext == ".json") {
					if (c.find("boundingVolume") && !region_touches(c["boundingVolume"])) return true;
					return visit_tileset(p, layer);
				}
				if (ext == ".glb") {
					if (layer == "roads") road_tiles_.push_back(p);
					else if (layer == "furniture") furniture_tiles_.push_back(p);
				}
				return true;
			};
			if (!content(tile["content"])) return false;
			for (const json::Value &c : tile["contents"].array)
				if (!content(c)) return false;
			for (const json::Value &child : tile["children"].array)
				if (!walk(child)) return false;
			return true;
		};
		return walk(doc["root"]);
	}

	// ------------------------------------------------------------------------------------------ tiles
	// glTF y-up -> ECEF (3D Tiles): X = x, Y = -z, Z = y.
	static Vec3d ecef_of(const std::array<double, 3> &p) { return {p[0], -p[2], p[1]}; }

	template <typename F>
	static void for_each_node(const json::Value &doc, F &&f) {
		std::function<void(int, const std::array<double, 16> &)> rec = [&](int i, const std::array<double, 16> &parent) {
			const json::Value &n = doc["nodes"][size_t(i)];
			const std::array<double, 16> local = node_matrix(n);
			std::array<double, 16> m{};
			for (int c = 0; c < 4; ++c)
				for (int r = 0; r < 4; ++r) {
					double s = 0;
					for (int k = 0; k < 4; ++k) s += parent[size_t(k * 4 + r)] * local[size_t(c * 4 + k)];
					m[size_t(c * 4 + r)] = s;
				}
			f(n, m);
			for (const json::Value &ch : n["children"].array) rec(int(ch.integer()), m);
		};
		const std::array<double, 16> id{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
		const json::Value &scenes = doc["scenes"];
		const json::Value &scene = scenes[size_t(doc["scene"].integer(0))];
		if (scene.is_object()) {
			for (const json::Value &n : scene["nodes"].array) rec(int(n.integer()), id);
		} else {
			for (size_t i = 0; i < doc["nodes"].size(); ++i) rec(int(i), id);
		}
	}

	void read_road_tile(const fs::path &path) {
		Glb glb;
		std::string err;
		if (!load_glb(to_utf8(path), glb, err)) return;
		const json::Value &doc = glb.doc;
		std::map<int, std::vector<int>> table_ways;  // property table -> way index per feature
		auto ways_of = [&](int table) -> const std::vector<int> & {
			auto it = table_ways.find(table);
			if (it != table_ways.end()) return it->second;
			PropertyTable t(glb, table);
			const auto ids = t.strings("osm_id");
			const auto hw = t.strings("highway");
			const auto ow = t.strings("oneway");
			const auto nm = t.strings("name");
			const auto lanes = t.numbers("lanes", -1);
			const auto width = t.numbers("width", 0);
			const auto layer = t.numbers("layer", 0);
			const auto bridge = t.numbers("bridge", 0);
			std::vector<int> idx(t.count(), -1);
			for (size_t i = 0; i < t.count(); ++i) {
				if (ids[i].empty()) continue;
				auto [w, fresh] = way_index_.try_emplace(ids[i], int(ways_.size()));
				if (fresh) {
					RawWay rw;
					rw.attr = {ids[i], hw[i], ow[i], nm[i], lanes[i], width[i], layer[i], bridge[i] != 0};
					ways_.push_back(std::move(rw));
				}
				idx[i] = w->second;
			}
			return table_ways.emplace(table, std::move(idx)).first->second;
		};
		for_each_node(doc, [&](const json::Value &node, const std::array<double, 16> &m) {
			if (!node.find("mesh")) return;
			const json::Value &mesh = doc["meshes"][size_t(node["mesh"].integer())];
			for (const json::Value &prim : mesh["primitives"].array) {
				const json::Value &mat = doc["materials"][size_t(prim["material"].integer(-1))];
				if (mat["name"].str() == "road_marking") continue;
				const json::Value &attrs = prim["attributes"];
				const json::Value &fids = prim["extensions"]["EXT_mesh_features"]["featureIds"][0];
				if (!attrs.find("POSITION") || !attrs.find("TEXCOORD_0") || !fids.is_object()) continue;
				const std::string fattr = "_FEATURE_ID_" + std::to_string(fids["attribute"].integer(0));
				if (!attrs.find(fattr)) continue;
				int np, nn = 0, nt, nf;
				const auto pos = accessor_floats(glb, int(attrs["POSITION"].integer()), np);
				const auto uv = accessor_floats(glb, int(attrs["TEXCOORD_0"].integer()), nt);
				const auto fid = accessor_floats(glb, int(attrs[fattr].integer()), nf);
				std::vector<float> nor;
				if (attrs.find("NORMAL")) nor = accessor_floats(glb, int(attrs["NORMAL"].integer()), nn);
				if (np != 3 || nt != 2 || nf != 1) continue;
				const size_t count = pos.size() / 3;
				if (uv.size() / 2 != count || fid.size() != count) continue;
				const std::vector<int> &wi = ways_of(int(fids["propertyTable"].integer(0)));
				for (size_t i = 0; i < count; ++i) {
					if (std::fabs(uv[2 * i]) > 1e-6f) continue;  // not the centre column
					const size_t f = size_t(fid[i]);
					if (f >= wi.size() || wi[f] < 0) continue;
					const Vec3d p = ecef_of(transform_point(m, pos[3 * i], pos[3 * i + 1], pos[3 * i + 2]));
					if (nn == 3) {  // faces up (not a bridge side or underside)
						const auto o = transform_point(m, 0, 0, 0);
						const auto q = transform_point(m, nor[3 * i], nor[3 * i + 1], nor[3 * i + 2]);
						const Vec3d nrm = ecef_of({q[0] - o[0], q[1] - o[1], q[2] - o[2]});
						if (dot(normalized(nrm), normalized(p)) < 0.5) continue;
					}
					const int64_t key = int64_t(std::llround(double(uv[2 * i + 1]) * 10000.0));
					ways_[size_t(wi[f])].centre.emplace(key, p);
				}
			}
		});
	}

	void read_furniture_tile(const fs::path &path) {
		Glb glb;
		std::string err;
		if (!load_glb(to_utf8(path), glb, err)) return;
		const json::Value &doc = glb.doc;
		std::map<int, std::pair<std::vector<std::string>, std::vector<std::string>>> tables;  // kind, osm_id
		for_each_node(doc, [&](const json::Value &node, const std::array<double, 16> &m) {
			const json::Value &inst = node["extensions"]["EXT_mesh_gpu_instancing"]["attributes"];
			const json::Value &fids = node["extensions"]["EXT_instance_features"]["featureIds"][0];
			if (!inst.find("TRANSLATION") || !fids.is_object()) return;
			const std::string fattr = "_FEATURE_ID_" + std::to_string(fids["attribute"].integer(0));
			if (!inst.find(fattr)) return;
			const int table = int(fids["propertyTable"].integer(0));
			auto it = tables.find(table);
			if (it == tables.end()) {
				PropertyTable t(glb, table);
				it = tables.emplace(table, std::make_pair(t.strings("kind"), t.strings("osm_id"))).first;
			}
			const auto &[kinds, ids] = it->second;
			int nt, nf;
			const auto tr = accessor_floats(glb, int(inst["TRANSLATION"].integer()), nt);
			const auto fid = accessor_floats(glb, int(inst[fattr].integer()), nf);
			if (nt != 3 || nf != 1 || fid.size() * 3 != tr.size()) return;
			for (size_t i = 0; i < fid.size(); ++i) {
				const size_t f = size_t(fid[i]);
				if (f >= kinds.size()) continue;
				const std::string &k = kinds[f];
				if (k != "highway=traffic_signals" && k != "highway=crossing" && k != "highway=stop" &&
						k != "highway=give_way")
					continue;
				if (!ids[f].empty() && !feature_ids_.insert(ids[f]).second) continue;
				const Vec3d p = ecef_of(transform_point(m, tr[3 * i], tr[3 * i + 1], tr[3 * i + 2]));
				const Vec3d g = ecef_to_geodetic(p);
				Feature fe;
				fe.kind = k;
				tm_.forward(g[0], g[1], fe.x, fe.y);
				if (!inside(fe.x, fe.y)) continue;
				features_.push_back(fe);
				if (k == "highway=traffic_signals") ++stats_.signals_found;
				if (k == "highway=crossing") ++stats_.crossings_found;
			}
		});
	}

	// ------------------------------------------------------------------------------------------ pieces
	bool inside(double x, double y) const {
		for (const C &c : circles_)
			if ((x - c.x) * (x - c.x) + (y - c.y) * (y - c.y) <= c.r * c.r) return true;
		return false;
	}

	bool usable(const WayAttr &a) const {
		const RoadClass *c = road_class(a.highway);
		if (!c) return false;
		if (a.highway == "pedestrian") return o_.pedestrians;
		return true;
	}

	void make_pieces() {
		for (size_t w = 0; w < ways_.size(); ++w) {
			RawWay &rw = ways_[w];
			if (!usable(rw.attr) || rw.centre.size() < 2) continue;
			// Order by v; drop the end caps' tips (u = 0 half a width beyond the ends, see sumo.md).
			std::vector<std::pair<int64_t, Vec3d>> v(rw.centre.begin(), rw.centre.end());
			int64_t tip = -1;
			if (v.front().first < 0) {
				tip = -v.front().first;
				v.erase(std::remove_if(v.begin(), v.end(), [](auto &e) { return e.first < 0; }), v.end());
			}
			if (tip > 0 && v.size() > 2 && std::llabs((v[v.size() - 1].first - v[v.size() - 2].first) - tip) <= 2)
				v.pop_back();
			if (v.size() < 2) continue;
			std::vector<Pt> line;
			line.reserve(v.size());
			for (auto &e : v) {
				const Vec3d g = ecef_to_geodetic(e.second);
				Pt p;
				tm_.forward(g[0], g[1], p.x, p.y);
				p.z = g[2];
				if (!line.empty() && std::hypot(p.x - line.back().x, p.y - line.back().y) < 0.02) continue;
				line.push_back(p);
			}
			if (line.size() < 2) continue;
			clip(int(w), line);
		}
		rw_free();
		stats_.pieces = int(pieces_.size());
	}

	void rw_free() {
		for (RawWay &rw : ways_) rw.centre.clear();
	}

	// Splits a line into the runs inside the area; ends cut at the boundary are fringe ends.
	void clip(int way, const std::vector<Pt> &line) {
		auto lerp = [](const Pt &a, const Pt &b, double t) {
			return Pt{a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t};
		};
		auto crossing = [&](const Pt &a, const Pt &b, bool a_in) {
			double lo = 0, hi = 1;
			for (int i = 0; i < 40; ++i) {
				const double mid = (lo + hi) / 2;
				const Pt m = lerp(a, b, mid);
				if (inside(m.x, m.y) == a_in) lo = mid;
				else hi = mid;
			}
			return lerp(a, b, (lo + hi) / 2);
		};
		// densify long segments so a chord through a circle is not missed
		std::vector<Pt> pts;
		for (size_t i = 0; i < line.size(); ++i) {
			if (i > 0) {
				const double d = std::hypot(line[i].x - line[i - 1].x, line[i].y - line[i - 1].y);
				const int k = int(d / 20.0);
				for (int j = 1; j <= k; ++j) pts.push_back(lerp(line[i - 1], line[i], double(j) / (k + 1)));
			}
			pts.push_back(line[i]);
		}
		Piece cur;
		cur.way = way;
		bool in = inside(pts[0].x, pts[0].y);
		if (in) cur.pts.push_back(pts[0]);
		for (size_t i = 1; i < pts.size(); ++i) {
			const bool now = inside(pts[i].x, pts[i].y);
			if (in && now) {
				cur.pts.push_back(pts[i]);
			} else if (in && !now) {
				cur.pts.push_back(crossing(pts[i - 1], pts[i], true));
				cur.fringe_end = true;
				push(cur);
				cur = Piece{};
				cur.way = way;
			} else if (!in && now) {
				cur.pts.push_back(crossing(pts[i - 1], pts[i], false));
				cur.fringe_start = true;
				cur.pts.push_back(pts[i]);
			}
			in = now;
		}
		if (in) push(cur);
	}

	void push(Piece &p) {
		double len = 0;
		for (size_t i = 1; i < p.pts.size(); ++i) len += std::hypot(p.pts[i].x - p.pts[i - 1].x, p.pts[i].y - p.pts[i - 1].y);
		if (p.pts.size() >= 2 && len >= 1.0) pieces_.push_back(std::move(p));
	}

	// ------------------------------------------------------------------------------------------ junctions
	// Vertices of different pieces at the same place (5-8 cm) are one graph node when the ways share a layer, or
	// when one of the two vertices is a way end (bridges meet their approaches at their ends).
	void cluster() {
		nodes_.clear();
		const double cell = 0.1, tol = 0.08;
		struct Member {
			int piece, vertex;
			bool end;
		};
		std::unordered_map<uint64_t, std::vector<int>> grid;  // cell -> cluster ids
		std::vector<std::pair<double, double>> rep;          // cluster position
		std::vector<std::vector<Member>> members;
		auto cell_key = [](int64_t ix, int64_t iy) { return (uint64_t(ix) << 32) ^ uint64_t(uint32_t(iy)); };
		for (size_t pi = 0; pi < pieces_.size(); ++pi) {
			Piece &p = pieces_[pi];
			p.node.assign(p.pts.size(), -1);
			for (size_t k = 0; k < p.pts.size(); ++k) {
				const int64_t ix = int64_t(std::floor(p.pts[k].x / cell)), iy = int64_t(std::floor(p.pts[k].y / cell));
				int found = -1;
				for (int dx = -1; dx <= 1 && found < 0; ++dx)
					for (int dy = -1; dy <= 1 && found < 0; ++dy) {
						auto it = grid.find(cell_key(ix + dx, iy + dy));
						if (it == grid.end()) continue;
						for (int c : it->second)
							if (std::hypot(rep[size_t(c)].first - p.pts[k].x, rep[size_t(c)].second - p.pts[k].y) <= tol) {
								found = c;
								break;
							}
					}
				if (found < 0) {
					found = int(rep.size());
					rep.emplace_back(p.pts[k].x, p.pts[k].y);
					members.emplace_back();
					grid[cell_key(ix, iy)].push_back(found);
				}
				members[size_t(found)].push_back({int(pi), int(k), k == 0 || k + 1 == p.pts.size()});
			}
		}
		// Partition each cluster (union-find on the joining rule), then make nodes.
		for (auto &ms : members) {
			const size_t n = ms.size();
			std::vector<size_t> parent(n);
			std::iota(parent.begin(), parent.end(), 0);
			std::function<size_t(size_t)> find = [&](size_t a) { return parent[a] == a ? a : parent[a] = find(parent[a]); };
			for (size_t a = 0; a < n; ++a)
				for (size_t b = a + 1; b < n; ++b) {
					if (ms[a].piece == ms[b].piece && ms[a].vertex == ms[b].vertex) continue;
					const double la = ways_[size_t(pieces_[size_t(ms[a].piece)].way)].attr.layer;
					const double lb = ways_[size_t(pieces_[size_t(ms[b].piece)].way)].attr.layer;
					if (la == lb || ms[a].end || ms[b].end) parent[find(a)] = find(b);
				}
			std::map<size_t, std::vector<size_t>> groups;
			for (size_t a = 0; a < n; ++a) groups[find(a)].push_back(a);
			for (auto &[root, g] : groups) {
				bool any_end = false;
				std::set<int> pcs;
				for (size_t a : g) {
					any_end |= ms[a].end;
					pcs.insert(ms[a].piece);
				}
				if (!any_end && g.size() < 2) continue;
				const int id = int(nodes_.size());
				Node nd;
				for (size_t a : g) {
					const Pt &pt = pieces_[size_t(ms[a].piece)].pts[size_t(ms[a].vertex)];
					nd.x += pt.x;
					nd.y += pt.y;
					nd.z += pt.z;
					++nd.n;
					pieces_[size_t(ms[a].piece)].node[size_t(ms[a].vertex)] = id;
					const Piece &pc = pieces_[size_t(ms[a].piece)];
					if ((ms[a].vertex == 0 && pc.fringe_start) || (size_t(ms[a].vertex) + 1 == pc.pts.size() && pc.fringe_end))
						nd.boundary = true;
				}
				nd.x /= nd.n;
				nd.y /= nd.n;
				nd.z /= nd.n;
				nodes_.push_back(nd);
			}
		}
	}

	// Dangling way ends (one way only, not cut by the boundary) are joined to the nearest way within `snap`
	// (motorway / trunk ends aligned with the target: within `snap_major`, for tunnel mouths). Returns the count.
	int snap_ends() {
		std::vector<int> users(nodes_.size(), 0);
		for (const Piece &p : pieces_)
			for (int nd : p.node)
				if (nd >= 0) ++users[size_t(nd)];
		struct Seg {
			int piece, i;
		};
		const double cell = 10.0;
		std::unordered_map<uint64_t, std::vector<Seg>> grid;
		auto cell_key = [](int64_t ix, int64_t iy) { return (uint64_t(ix) << 32) ^ uint64_t(uint32_t(iy)); };
		for (size_t pi = 0; pi < pieces_.size(); ++pi) {
			const Piece &p = pieces_[pi];
			for (size_t i = 0; i + 1 < p.pts.size(); ++i) {
				const double x0 = std::min(p.pts[i].x, p.pts[i + 1].x), x1 = std::max(p.pts[i].x, p.pts[i + 1].x);
				const double y0 = std::min(p.pts[i].y, p.pts[i + 1].y), y1 = std::max(p.pts[i].y, p.pts[i + 1].y);
				for (int64_t ix = int64_t(std::floor(x0 / cell)); ix <= int64_t(std::floor(x1 / cell)); ++ix)
					for (int64_t iy = int64_t(std::floor(y0 / cell)); iy <= int64_t(std::floor(y1 / cell)); ++iy)
						grid[cell_key(ix, iy)].push_back({int(pi), int(i)});
			}
		}
		struct Snap {
			int piece, end;  // dangling piece, 0 = start / 1 = end
			int target, seg;
			Pt at;
		};
		std::vector<Snap> snaps;
		for (size_t pi = 0; pi < pieces_.size(); ++pi) {
			const Piece &p = pieces_[pi];
			const WayAttr &wa = ways_[size_t(p.way)].attr;
			for (int end = 0; end < 2; ++end) {
				const size_t k = end ? p.pts.size() - 1 : 0;
				const int nd = p.node[k];
				if (nd < 0 || users[size_t(nd)] != 1 || nodes_[size_t(nd)].boundary) continue;
				const Pt &e = p.pts[k];
				const Pt &prev = end ? p.pts[k - 1] : p.pts[1];
				const double hx = e.x - prev.x, hy = e.y - prev.y, hl = std::hypot(hx, hy);
				const double reach = major(wa.highway) ? o_.snap_major : o_.snap;
				double best = 1e18;
				Snap s{int(pi), end, -1, -1, {}};
				const int64_t r = int64_t(std::ceil(reach / cell));
				const int64_t cx = int64_t(std::floor(e.x / cell)), cy = int64_t(std::floor(e.y / cell));
				for (int64_t dx = -r; dx <= r; ++dx)
					for (int64_t dy = -r; dy <= r; ++dy) {
						auto it = grid.find(cell_key(cx + dx, cy + dy));
						if (it == grid.end()) continue;
						for (const Seg &sg : it->second) {
							if (sg.piece == int(pi)) continue;
							const Piece &q = pieces_[size_t(sg.piece)];
							const Pt &a = q.pts[size_t(sg.i)], &b = q.pts[size_t(sg.i) + 1];
							const double vx = b.x - a.x, vy = b.y - a.y, vv = vx * vx + vy * vy;
							const double t = vv > 0 ? std::clamp(((e.x - a.x) * vx + (e.y - a.y) * vy) / vv, 0.0, 1.0) : 0.0;
							const Pt c{a.x + vx * t, a.y + vy * t, a.z + (b.z - a.z) * t};
							const double d = std::hypot(c.x - e.x, c.y - e.y);
							if (d < 0.08 || d >= best) continue;  // already joined, or farther
							if (std::fabs(c.z - e.z) > 3.0) continue;  // another level
							if (d > o_.snap) {  // long snaps: tunnel mouths, aligned with the gap and the target
								if (hl <= 0 || vv <= 0) continue;
								const double along = ((c.x - e.x) * hx + (c.y - e.y) * hy) / (d * hl);
								const double par = std::fabs((vx * hx + vy * hy) / (std::sqrt(vv) * hl));
								if (along < 0.9 || par < 0.9) continue;
							}
							best = d;
							s.target = sg.piece;
							s.seg = sg.i;
							s.at = c;
						}
					}
				if (s.target >= 0 && best <= reach) snaps.push_back(s);
			}
		}
		if (snaps.empty()) return 0;
		// Insert the target points into their pieces (per piece, segments from the back), extend the dangling ends.
		std::map<int, std::vector<std::pair<int, Pt>>> inserts;
		for (const Snap &s : snaps) inserts[s.target].push_back({s.seg, s.at});
		for (auto &[pi, list] : inserts) {
			std::sort(list.begin(), list.end(), [](auto &a, auto &b) { return a.first > b.first; });
			Piece &p = pieces_[size_t(pi)];
			for (auto &[seg, at] : list) {
				const Pt &a = p.pts[size_t(seg)], &b = p.pts[size_t(seg) + 1];
				if (std::hypot(at.x - a.x, at.y - a.y) < 0.05 || std::hypot(at.x - b.x, at.y - b.y) < 0.05) continue;
				p.pts.insert(p.pts.begin() + seg + 1, at);
			}
		}
		for (const Snap &s : snaps) {
			Piece &p = pieces_[size_t(s.piece)];
			if (s.end) p.pts.push_back(s.at);
			else p.pts.insert(p.pts.begin(), s.at);
		}
		stats_.snapped = int(snaps.size());
		return int(snaps.size());
	}

	// ------------------------------------------------------------------------------------------ edges
	void make_edges() {
		std::map<int, int> per_way;  // way -> edges so far (ids osm#k)
		for (Piece &p : pieces_) {
			size_t start = 0;
			for (size_t k = 1; k < p.pts.size(); ++k) {
				if (p.node[k] < 0) continue;
				std::vector<Pt> shape(p.pts.begin() + long(start), p.pts.begin() + long(k) + 1);
				int a = p.node[start], b = p.node[k];
				if (a == b) {  // a loop: split it at its middle vertex
					if (shape.size() < 3) {
						start = k;
						continue;
					}
					const size_t mid = shape.size() / 2;
					Node nd{shape[mid].x, shape[mid].y, shape[mid].z, 1};
					const int m = int(nodes_.size());
					nodes_.push_back(nd);
					add_edge(p.way, a, m, std::vector<Pt>(shape.begin(), shape.begin() + long(mid) + 1), per_way);
					add_edge(p.way, m, b, std::vector<Pt>(shape.begin() + long(mid), shape.end()), per_way);
				} else {
					add_edge(p.way, a, b, std::move(shape), per_way);
				}
				start = k;
			}
		}
		std::set<int> used;
		for (const Edge &e : edges_) {
			used.insert(e.from);
			used.insert(e.to);
			++nodes_[size_t(e.from)].degree;
			++nodes_[size_t(e.to)].degree;
			for (size_t i = 1; i < e.shape.size(); ++i)
				stats_.km += std::hypot(e.shape[i].x - e.shape[i - 1].x, e.shape[i].y - e.shape[i - 1].y) / 1000.0;
		}
		stats_.nodes = int(used.size());
		stats_.edges = int(edges_.size());
		for (int n : used) stats_.boundary_nodes += nodes_[size_t(n)].boundary;
	}

	void add_edge(int way, int a, int b, std::vector<Pt> shape, std::map<int, int> &per_way) {
		double len = 0;
		for (size_t i = 1; i < shape.size(); ++i) len += std::hypot(shape[i].x - shape[i - 1].x, shape[i].y - shape[i - 1].y);
		if (len < 0.05) return;
		const int k = per_way[way]++;
		std::string id = ways_[size_t(way)].attr.osm_id;
		if (k > 0) id += "#" + std::to_string(k);
		edges_.push_back({id, a, b, way, std::move(shape)});
	}

	// A furniture traffic signal makes the nearest junction (3+ edges) within 25 m signalled.
	void place_signals() {
		for (const Feature &f : features_) {
			if (f.kind != "highway=traffic_signals") continue;
			int best = -1;
			double bd = 25.0;
			for (size_t i = 0; i < nodes_.size(); ++i) {
				const Node &n = nodes_[i];
				if (n.degree < 3) continue;
				const double d = std::hypot(n.x - f.x, n.y - f.y);
				if (d < bd) {
					bd = d;
					best = int(i);
				}
			}
			if (best >= 0 && !nodes_[size_t(best)].signal) {
				nodes_[size_t(best)].signal = true;
				++stats_.signals_placed;
			}
		}
	}

	// ------------------------------------------------------------------------------------------ output
	bool write_plain(const fs::path &dir) {
		std::ofstream types(dir / "types.typ.xml"), nod(dir / "nodes.nod.xml"), edg(dir / "edges.edg.xml");
		if (!types || !nod || !edg) {
			error_ = "cannot write the network files in " + to_utf8(dir);
			return false;
		}
		char buf[512];
		types << "<types>\n";
		for (const RoadClass &c : kClasses) {
			std::snprintf(buf, sizeof buf, "  <type id=\"highway.%s\" priority=\"%d\" numLanes=\"%d\" speed=\"%.2f\" oneway=\"%s\"",
					c.highway, c.priority, c.lanes, c.speed / 3.6, c.oneway ? "true" : "false");
			types << buf;
			if (c.allow) types << " allow=\"" << c.allow << "\"";
			if (c.disallow) types << " disallow=\"" << c.disallow << "\"";
			if (c.sidewalk && o_.pedestrians) types << " sidewalkWidth=\"2.0\"";
			types << "/>\n";
		}
		types << "</types>\n";

		std::set<int> used;
		for (const Edge &e : edges_) {
			used.insert(e.from);
			used.insert(e.to);
		}
		nod << "<nodes>\n";
		for (int i : used) {
			const Node &n = nodes_[size_t(i)];
			std::snprintf(buf, sizeof buf, "  <node id=\"%s%d\" x=\"%.3f\" y=\"%.3f\" z=\"%.3f\"%s/>\n", n.boundary ? "b" : "n",
					i, n.x, n.y, n.z, n.signal ? " type=\"traffic_light\"" : "");
			nod << buf;
		}
		nod << "</nodes>\n";

		auto node_id = [&](int i) { return std::string(nodes_[size_t(i)].boundary ? "b" : "n") + std::to_string(i); };
		auto shape_str = [&](const std::vector<Pt> &s, bool reverse) {
			std::string out;
			for (size_t i = 0; i < s.size(); ++i) {
				const Pt &p = reverse ? s[s.size() - 1 - i] : s[i];
				std::snprintf(buf, sizeof buf, "%s%.3f,%.3f,%.3f", i ? " " : "", p.x, p.y, p.z);
				out += buf;
			}
			return out;
		};
		edg << "<edges>\n";
		for (const Edge &e : edges_) {
			const WayAttr &w = ways_[size_t(e.way)].attr;
			const RoadClass *c = road_class(w.highway);
			const bool forward_only = w.oneway == "yes" || w.oneway == "true" || w.oneway == "1" ||
					(c->oneway && w.oneway != "no" && w.oneway != "-1");
			const bool backward_only = w.oneway == "-1" || w.oneway == "reverse";
			const bool both = !forward_only && !backward_only;
			int lanes = 0;
			if (w.lanes > 0) lanes = both ? int(std::ceil(w.lanes / 2.0)) : int(std::lround(w.lanes));
			lanes = std::clamp(lanes, 0, 6);
			auto write = [&](const std::string &id, int from, int to, bool reverse) {
				edg << "  <edge id=\"" << xml_escape(id) << "\" from=\"" << node_id(from) << "\" to=\"" << node_id(to)
					<< "\" type=\"highway." << c->highway << "\"";
				if (lanes > 0) edg << " numLanes=\"" << lanes << "\"";
				if (!both) edg << " spreadType=\"center\"";
				if (!w.name.empty()) edg << " name=\"" << xml_escape(w.name) << "\"";
				edg << " shape=\"" << shape_str(e.shape, reverse) << "\">\n";
				edg << "    <param key=\"cls\" value=\"" << c->highway << "\"/>\n  </edge>\n";
			};
			if (!backward_only) write(e.id, e.from, e.to, false);
			if (!forward_only) write("-" + e.id, e.to, e.from, true);
		}
		edg << "</edges>\n";
		return true;
	}

	void write_stats(const fs::path &path, const BuildResult &r) {
		std::ofstream f(path);
		char buf[2048];
		std::snprintf(buf, sizeof buf,
				"{\n  \"builder\": %d,\n  \"center_lat_deg\": %.9f,\n  \"center_lon_deg\": %.9f,\n  \"tileset\": \"%s\",\n"
				"  \"tilesets\": %d, \"road_tiles\": %d, \"furniture_tiles\": %d,\n  \"ways\": %d, \"pieces\": %d, \"nodes\": %d,"
				" \"edges\": %d, \"boundary_nodes\": %d, \"snapped\": %d,\n  \"signals_found\": %d, \"signals_placed\": %d,"
				" \"crossings_found\": %d,\n  \"km\": %.3f,\n  \"seconds\": %.2f\n}\n",
				kBuilderVersion, r.center_lat_deg, r.center_lon_deg, xml_escape(o_.tileset_path).c_str(), stats_.tilesets,
				stats_.road_tiles, stats_.furniture_tiles, stats_.ways, stats_.pieces, stats_.nodes, stats_.edges,
				stats_.boundary_nodes, stats_.snapped, stats_.signals_found, stats_.signals_placed, stats_.crossings_found,
				stats_.km, stats_.seconds);
		f << buf;
	}

	static void read_stats(const fs::path &path, BuildStats &s) {
		try {
			const json::Value v = json::parse(read_text(path));
			s.tilesets = int(v["tilesets"].integer());
			s.road_tiles = int(v["road_tiles"].integer());
			s.furniture_tiles = int(v["furniture_tiles"].integer());
			s.ways = int(v["ways"].integer());
			s.pieces = int(v["pieces"].integer());
			s.nodes = int(v["nodes"].integer());
			s.edges = int(v["edges"].integer());
			s.boundary_nodes = int(v["boundary_nodes"].integer());
			s.snapped = int(v["snapped"].integer());
			s.signals_found = int(v["signals_found"].integer());
			s.signals_placed = int(v["signals_placed"].integer());
			s.crossings_found = int(v["crossings_found"].integer());
			s.km = v["km"].num();
			s.seconds = v["seconds"].num();
		} catch (...) {
		}
	}
};

} // namespace

BuildResult build_network(const BuildOptions &options, const std::atomic<bool> *cancel) {
	try {
		return Builder(options, cancel).run();
	} catch (const std::exception &e) {
		BuildResult r;
		r.error = std::string("network builder: ") + e.what();
		return r;
	}
}

} // namespace twin_traffic
