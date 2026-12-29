#include "Models/TerrainQueryLayer.h"

#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#elif defined(CESIUM_GD_MODULE)
#include "core/io/file_access.h"
#include "core/io/json.h"
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>

namespace {

constexpr int64_t QUERY_VERSION = 1; // of the files, see contract/query.md of spain_tileset_generator
constexpr double PI = 3.14159265358979323846;
constexpr double DEG = PI / 180.0;
constexpr double WGS84_A = 6378137.0;
constexpr double WGS84_F = 1.0 / 298.257223563;
constexpr double WGS84_E2 = WGS84_F * (2.0 - WGS84_F);
constexpr int32_t GROUP_LEVELS = 4; // tiles are grouped by their ancestor this many levels up
constexpr uint32_t SHAPE_CONE = 1, SHAPE_COLUMN = 2, SHAPE_BUSH = 16;
constexpr double NONE = std::numeric_limits<double>::infinity();

uint64_t tile_key(int32_t level, int32_t x, int32_t y) {
	return (static_cast<uint64_t>(level) << 58) | (static_cast<uint64_t>(static_cast<uint32_t>(x)) << 29) | static_cast<uint32_t>(y);
}

/// Where a line crosses a box, within [t0, t1]; false when it does not.
bool box_span(const double o[3], const double inv[3], const double lo[3], const double hi[3], double& t0, double& t1) {
	for (int a = 0; a < 3; ++a) {
		double n0 = (lo[a] - o[a]) * inv[a];
		double n1 = (hi[a] - o[a]) * inv[a];
		if (n0 > n1) {
			std::swap(n0, n1);
		}
		// NaN (a ray in the plane of the side) compares false: the bounds stay
		t0 = n0 > t0 ? n0 : t0;
		t1 = n1 < t1 ? n1 : t1;
		if (t0 > t1) {
			return false;
		}
	}
	return true;
}

/// Reads blocks that start at multiples of 8 bytes; `ok` turns false when the data is too short.
struct Reader {
	const uint8_t* data;
	size_t size;
	size_t at = 0;
	bool ok = true;

	template <class T>
	void read(T* out, size_t count) {
		const size_t bytes = count * sizeof(T);
		if (!ok || bytes > size - at) {
			ok = false;
			return;
		}
		if (bytes > 0) {
			std::memcpy(out, data + at, bytes);
		}
		at = std::min(size, at + (bytes + 7) / 8 * 8);
	}
	template <class T>
	void read(std::vector<T>& out, size_t count) {
		if (!ok || count > (size - at) / sizeof(T)) {
			ok = false;
			return;
		}
		out.resize(count);
		read(out.data(), count);
	}
};

} // namespace

TerrainQueryLayer::~TerrainQueryLayer() {
	stop_preload();
}

void TerrainQueryLayer::stop_preload() {
	m_stop = true;
	if (m_worker.joinable()) {
		m_worker.join();
	}
	m_stop = false;
}

void TerrainQueryLayer::close() {
	stop_preload();
	m_areas.clear();
	m_tiles.clear();
	m_groups.clear();
	m_at.clear();
	m_levels.clear();
	m_memory = 0;
	m_loads = 0;
	m_loadMs = 0;
}

bool TerrainQueryLayer::open(const String& folder) {
	close();
	if (!read_index(folder) || m_tiles.empty()) {
		close();
		return false;
	}
	std::unordered_map<uint64_t, uint32_t> groups;
	for (uint32_t i = 0; i < m_tiles.size(); ++i) {
		const Tile& t = m_tiles[i];
		m_at.insert(tile_key(t.level, t.x, t.y));
		m_levels.insert(t.level);
		const uint64_t key = tile_key(t.level - GROUP_LEVELS, t.x >> GROUP_LEVELS, t.y >> GROUP_LEVELS);
		const auto [it, fresh] = groups.try_emplace(key, static_cast<uint32_t>(m_groups.size()));
		if (fresh) {
			m_groups.push_back({});
		}
		m_groups[it->second].tiles.push_back(i);
	}
	for (Group& g : m_groups) {
		for (uint32_t i : g.tiles) {
			g.center.x += m_tiles[i].center.x / g.tiles.size();
			g.center.y += m_tiles[i].center.y / g.tiles.size();
			g.center.z += m_tiles[i].center.z / g.tiles.size();
		}
		for (uint32_t i : g.tiles) {
			const Vec& c = m_tiles[i].center;
			g.radius = std::max(g.radius, std::sqrt((c.x - g.center.x) * (c.x - g.center.x) + (c.y - g.center.y) * (c.y - g.center.y) + (c.z - g.center.z) * (c.z - g.center.z)) + m_tiles[i].radius);
		}
	}
	return true;
}

bool TerrainQueryLayer::read_index(const String& folder) {
	const String path = folder.path_join("index.json");
	if (!FileAccess::file_exists(path)) {
		return false;
	}
	const Variant parsed = JSON::parse_string(FileAccess::get_file_as_string(path));
	if (parsed.get_type() != Variant::DICTIONARY) {
		ERR_PRINT(String("TerrainQueryLayer: cannot read ") + path);
		return false;
	}
	const Dictionary doc = parsed;
	if (static_cast<int64_t>(doc.get("version", 0)) != QUERY_VERSION) {
		ERR_PRINT(String("TerrainQueryLayer: ") + path + " has version " + String::num_int64(doc.get("version", 0)) + ", this loader reads " + String::num_int64(QUERY_VERSION));
		return false;
	}
	bool any = false;
	const Array areas = doc.get("areas", Array()); // the index of a world: those of its areas
	for (int64_t i = 0; i < areas.size(); ++i) {
		any = read_index(folder.path_join(String(areas[i]).get_base_dir()).simplify_path()) || any;
	}
	if (!areas.is_empty()) {
		return any;
	}

	Area area;
	area.folder = folder;
	const Array surfaces = doc.get("surfaces", Array());
	for (int64_t i = 0; i < surfaces.size(); ++i) {
		const Dictionary s = surfaces[i];
		const Array c = s.get("color", Array());
		Surface out;
		out.material = s.get("material", "generic");
		out.cls = static_cast<int32_t>(static_cast<int64_t>(s.get("class", 0)));
		out.color = c.size() == 3 ? Color(c[0], c[1], c[2]).linear_to_srgb() : Color(0.5f, 0.5f, 0.5f);
		area.surfaces.push_back(out);
	}
	const int32_t areaIndex = static_cast<int32_t>(m_areas.size());
	m_areas.push_back(std::move(area));
	const int32_t level = static_cast<int32_t>(static_cast<int64_t>(doc.get("level", 15)));
	const double size = 180.0 / static_cast<double>(1u << level);
	const Array rows = doc.get("tiles", Array());
	for (int64_t i = 0; i < rows.size(); ++i) {
		const Array r = rows[i];
		if (r.size() < 9) {
			continue;
		}
		Tile t;
		t.level = level;
		t.x = static_cast<int32_t>(static_cast<int64_t>(r[0]));
		t.y = static_cast<int32_t>(static_cast<int64_t>(r[1]));
		t.area = areaIndex;
		t.height = r[2];
		const double lon = (-180.0 + (t.x + 0.5) * size) * DEG, lat = (-90.0 + (t.y + 0.5) * size) * DEG;
		const double sl = std::sin(lat), cl = std::cos(lat), so = std::sin(lon), co = std::cos(lon);
		const double n = WGS84_A / std::sqrt(1.0 - WGS84_E2 * sl * sl);
		t.origin = { (n + t.height) * cl * co, (n + t.height) * cl * so, (n * (1.0 - WGS84_E2) + t.height) * sl };
		t.east = { -so, co, 0.0 };
		t.north = { -sl * co, -sl * so, cl };
		t.up = { cl * co, cl * so, sl };
		double c[3], half = 0;
		for (int k = 0; k < 3; ++k) {
			t.lo[k] = r[3 + k];
			t.hi[k] = r[6 + k];
			c[k] = 0.5 * (static_cast<double>(t.lo[k]) + t.hi[k]);
			half += 0.25 * (static_cast<double>(t.hi[k]) - t.lo[k]) * (static_cast<double>(t.hi[k]) - t.lo[k]);
		}
		t.radius = std::sqrt(half) + 0.1;
		t.center = { t.origin.x + t.east.x * c[0] + t.north.x * c[1] + t.up.x * c[2],
			t.origin.y + t.east.y * c[0] + t.north.y * c[1] + t.up.y * c[2],
			t.origin.z + t.east.z * c[0] + t.north.z * c[1] + t.up.z * c[2] };
		m_tiles.push_back(std::move(t));
		any = true;
	}
	return any;
}

String TerrainQueryLayer::file_of(const Tile& t) const {
	return String::num_int64(t.level) + "/" + String::num_int64(t.x) + "/" + String::num_int64(t.y) + ".bin";
}

std::shared_ptr<TerrainQueryLayer::Data> TerrainQueryLayer::read_file(const Tile& tile) const {
	const PackedByteArray file = FileAccess::get_file_as_bytes(m_areas[tile.area].folder.path_join(file_of(tile)));
	if (file.size() < 9 || std::memcmp(file.ptr(), "IRQ1", 4) != 0) {
		return nullptr;
	}
	uint32_t rawSize = 0;
	std::memcpy(&rawSize, file.ptr() + 4, 4);
	const PackedByteArray raw = file.slice(8).decompress(rawSize, FileAccess::COMPRESSION_DEFLATE);
	if (raw.size() != static_cast<int64_t>(rawSize)) {
		return nullptr;
	}
	Reader r{ raw.ptr(), static_cast<size_t>(raw.size()) };
	uint32_t head[10] = {};
	r.read(head, 10);
	if (!r.ok || head[0] != QUERY_VERSION) {
		return nullptr;
	}
	const size_t vertices = head[1], triangles = head[2], nodes = head[3], foliage = head[4], treeNodes = head[5];
	auto d = std::make_shared<Data>();
	double origin[3];
	float box[6];
	r.read(origin, 3);
	r.read(box, 6);
	std::copy_n(box, 3, d->lo);
	std::copy_n(box + 3, 3, d->step);
	r.read(d->vertices, vertices * 3);
	if (head[8] == 4) {
		r.read(d->indices, triangles * 3);
	} else {
		std::vector<uint16_t> small;
		r.read(small, triangles * 3);
		d->indices.assign(small.begin(), small.end());
	}
	r.read(d->surfaces, triangles);
	r.read(d->objects, triangles);
	r.read(d->nodes, nodes);
	r.read(d->foliage, foliage);
	r.read(d->treeNodes, treeNodes);
	d->classGrid = head[7];
	r.read(d->classes, static_cast<size_t>(head[7]) * head[7]);
	if (!r.ok) {
		return nullptr;
	}
	while (d->names.size() < head[6] && r.at < r.size) {
		const char* s = reinterpret_cast<const char*>(r.data + r.at);
		const size_t n = strnlen(s, r.size - r.at);
		d->names.emplace_back(s, n);
		r.at += n + 1;
	}
	// a damaged file must not lead a ray outside the arrays
	for (uint32_t i : d->indices) {
		if (i >= vertices) {
			return nullptr;
		}
	}
	for (uint8_t s : d->surfaces) {
		if (s >= m_areas[tile.area].surfaces.size()) {
			return nullptr;
		}
	}
	auto valid = [](const std::vector<Node>& list, size_t elements) {
		for (size_t i = 0; i < list.size(); ++i) {
			const size_t first = list[i].link >> 4, count = list[i].link & 15;
			if (count == 0 ? first <= i || first + 1 >= list.size() : first + count > elements) {
				return false;
			}
		}
		return true;
	};
	if (!valid(d->nodes, triangles) || !valid(d->treeNodes, foliage)) {
		return nullptr;
	}
	d->bytes = sizeof(Data) + d->vertices.size() * 2 + d->indices.size() * 4 + d->surfaces.size() + d->objects.size() * 2 +
			(d->nodes.size() + d->treeNodes.size()) * sizeof(Node) + d->foliage.size() * sizeof(Foliage) + d->classes.size() + d->names.size() * 48;
	return d;
}

std::shared_ptr<TerrainQueryLayer::Data> TerrainQueryLayer::data_of(Tile& tile) {
	{
		std::lock_guard lock(m_mutex);
		tile.used = ++m_clock;
		if (tile.data || tile.missing) {
			return tile.data;
		}
	}
	const auto begin = std::chrono::steady_clock::now();
	std::shared_ptr<Data> d = read_file(tile);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - begin).count();
	std::lock_guard lock(m_mutex);
	if (tile.data) { // the other thread was faster
		return tile.data;
	}
	if (!d) {
		tile.missing = true;
		return nullptr;
	}
	tile.data = d;
	m_memory += d->bytes;
	++m_loads;
	m_loadMs += ms;
	trim();
	return d;
}

void TerrainQueryLayer::trim() {
	while (m_memory > m_limit) {
		Tile* oldest = nullptr;
		for (Tile& t : m_tiles) {
			if (t.data && t.used != m_clock && (oldest == nullptr || t.used < oldest->used)) {
				oldest = &t;
			}
		}
		if (oldest == nullptr) {
			return;
		}
		m_memory -= oldest->data->bytes;
		oldest->data.reset(); // (a ray under way keeps its own reference)
	}
}

void TerrainQueryLayer::preload(double latitude, double longitude, double megabytes) {
	stop_preload();
	if (m_tiles.empty()) {
		return;
	}
	std::vector<std::pair<double, uint32_t>> order;
	for (uint32_t i = 0; i < m_tiles.size(); ++i) {
		const Tile& t = m_tiles[i];
		const double size = 180.0 / static_cast<double>(1u << t.level);
		const double dy = -90.0 + (t.y + 0.5) * size - latitude, dx = (-180.0 + (t.x + 0.5) * size - longitude) * std::cos(latitude * DEG);
		order.push_back({ dx * dx + dy * dy, i });
	}
	std::sort(order.begin(), order.end());
	const size_t budget = static_cast<size_t>(std::max(megabytes, 0.0) * 1048576.0);
	m_worker = std::thread([this, order = std::move(order), budget] {
		for (const auto& [distance, i] : order) {
			if (m_stop) {
				return;
			}
			{
				std::lock_guard lock(m_mutex);
				if (m_memory >= std::min(budget, m_limit)) {
					return;
				}
			}
			data_of(m_tiles[i]);
		}
	});
}

void TerrainQueryLayer::set_memory_limit(double megabytes) {
	std::lock_guard lock(m_mutex);
	m_limit = static_cast<size_t>(std::max(megabytes, 1.0) * 1048576.0);
	trim();
}

double TerrainQueryLayer::get_memory_limit() const {
	std::lock_guard lock(m_mutex);
	return static_cast<double>(m_limit) / 1048576.0;
}

Dictionary TerrainQueryLayer::get_stats() const {
	std::lock_guard lock(m_mutex);
	int64_t loaded = 0, missing = 0;
	for (const Tile& t : m_tiles) {
		loaded += t.data ? 1 : 0;
		missing += t.missing ? 1 : 0;
	}
	Dictionary d;
	d["tiles"] = static_cast<int64_t>(m_tiles.size());
	d["loaded"] = loaded;
	d["missing"] = missing;
	d["memory_mb"] = static_cast<double>(m_memory) / 1048576.0;
	d["loads"] = m_loads;
	d["load_ms"] = m_loadMs;
	return d;
}

PackedStringArray TerrainQueryLayer::get_missing_files() const {
	std::lock_guard lock(m_mutex);
	PackedStringArray out;
	for (const Tile& t : m_tiles) {
		if (t.missing) {
			out.push_back(m_areas[t.area].folder.path_join(file_of(t)));
		}
	}
	return out;
}

void TerrainQueryLayer::retry_missing() {
	std::lock_guard lock(m_mutex);
	for (Tile& t : m_tiles) {
		t.missing = false;
	}
}

void TerrainQueryLayer::set_building_top(const String& name, double ellipsoid_height) {
	m_tops[std::string(name.utf8().get_data())] = ellipsoid_height;
	++m_topsRevision;
}

void TerrainQueryLayer::clear_building_top(const String& name) {
	m_tops.erase(std::string(name.utf8().get_data()));
	++m_topsRevision;
}

void TerrainQueryLayer::clear_building_tops() {
	m_tops.clear();
	++m_topsRevision;
}

/// The tops of the buildings of this tile, in its frame (rays are cast on the main thread only).
void TerrainQueryLayer::update_tops(const Tile& tile, Data& data) const {
	if (data.topsRevision == m_topsRevision) {
		return;
	}
	data.topsRevision = m_topsRevision;
	data.tops.clear();
	if (m_tops.empty()) {
		return;
	}
	for (size_t i = 0; i < data.names.size(); ++i) {
		const auto it = m_tops.find(data.names[i]);
		if (it == m_tops.end()) {
			continue;
		}
		data.tops.resize(data.names.size(), NONE);
		data.tops[i] = it->second - tile.height;
	}
}

bool TerrainQueryLayer::covers(double latitude, double longitude) const {
	for (int32_t level : m_levels) {
		const double size = 180.0 / static_cast<double>(1u << level);
		if (m_at.count(tile_key(level, static_cast<int32_t>(std::floor((longitude + 180.0) / size)), static_cast<int32_t>(std::floor((latitude + 90.0) / size)))) > 0) {
			return true;
		}
	}
	return false;
}

/// Works in the steps of the file (the box divided in 65535 along each axis): straight lines stay straight and t stays t.
void TerrainQueryLayer::cast_surfaces(const Data& data, const double o[3], const double d[3], double t0, double& best, int64_t mask,
		const Area& area, const Tile& tile, std::shared_ptr<Data> keep, Hit& hit) const {
	if (data.nodes.empty()) {
		return;
	}
	double inv[3];
	for (int a = 0; a < 3; ++a) {
		inv[a] = 1.0 / d[a];
	}
	auto entry = [&](const Node& n) {
		const double lo[3] = { static_cast<double>(n.lo[0]), static_cast<double>(n.lo[1]), static_cast<double>(n.lo[2]) };
		const double hi[3] = { static_cast<double>(n.hi[0]), static_cast<double>(n.hi[1]), static_cast<double>(n.hi[2]) };
		double a = t0, b = best;
		return box_span(o, inv, lo, hi, a, b) ? a : NONE;
	};
	uint32_t stack[96];
	uint32_t top = 0;
	if (entry(data.nodes[0]) == NONE) {
		return;
	}
	stack[top++] = 0;
	while (top > 0) {
		const Node& n = data.nodes[stack[--top]];
		const uint32_t first = n.link >> 4, count = n.link & 15;
		if (count == 0) {
			const double l = entry(data.nodes[first]), r = entry(data.nodes[first + 1]);
			// the nearer child last, so that it is visited first
			if (l <= r) {
				if (r != NONE && top < 95) stack[top++] = first + 1;
				if (l != NONE && top < 95) stack[top++] = first;
			} else {
				if (l != NONE && top < 95) stack[top++] = first;
				if (r != NONE && top < 95) stack[top++] = first + 1;
			}
			continue;
		}
		for (uint32_t i = first; i < first + count; ++i) {
			if ((mask >> area.surfaces[data.surfaces[i]].cls & 1) == 0) {
				continue;
			}
			const uint16_t* pa = &data.vertices[3 * static_cast<size_t>(data.indices[3 * i])];
			const uint16_t* pb = &data.vertices[3 * static_cast<size_t>(data.indices[3 * i + 1])];
			const uint16_t* pc = &data.vertices[3 * static_cast<size_t>(data.indices[3 * i + 2])];
			const double e1[3] = { double(pb[0]) - pa[0], double(pb[1]) - pa[1], double(pb[2]) - pa[2] };
			const double e2[3] = { double(pc[0]) - pa[0], double(pc[1]) - pa[1], double(pc[2]) - pa[2] };
			// Moller-Trumbore, both sides
			const double p[3] = { d[1] * e2[2] - d[2] * e2[1], d[2] * e2[0] - d[0] * e2[2], d[0] * e2[1] - d[1] * e2[0] };
			const double det = e1[0] * p[0] + e1[1] * p[1] + e1[2] * p[2];
			if (det == 0.0) {
				continue;
			}
			const double s[3] = { o[0] - pa[0], o[1] - pa[1], o[2] - pa[2] };
			const double u = (s[0] * p[0] + s[1] * p[1] + s[2] * p[2]) / det;
			// (a hair of tolerance: a ray must not slip through the seam of two triangles)
			if (!(u >= -1e-9 && u <= 1.0 + 1e-9)) {
				continue;
			}
			const double q[3] = { s[1] * e1[2] - s[2] * e1[1], s[2] * e1[0] - s[0] * e1[2], s[0] * e1[1] - s[1] * e1[0] };
			const double v = (d[0] * q[0] + d[1] * q[1] + d[2] * q[2]) / det;
			if (!(v >= -1e-9 && u + v <= 1.0 + 1e-9)) {
				continue;
			}
			const double t = (e2[0] * q[0] + e2[1] * q[1] + e2[2] * q[2]) / det;
			if (t < t0 || t > best) {
				continue;
			}
			if (!data.tops.empty() && data.objects[i] < data.tops.size() && data.lo[2] + (o[2] + d[2] * t) * data.step[2] > data.tops[data.objects[i]]) {
				continue; // this part of the building is gone
			}
			best = t;
			hit.t = t;
			hit.tile = &tile;
			hit.data = keep;
			hit.triangle = i;
			const double a[3] = { e1[0] * data.step[0], e1[1] * data.step[1], e1[2] * data.step[2] };
			const double b[3] = { e2[0] * data.step[0], e2[1] * data.step[1], e2[2] * data.step[2] };
			hit.normal = { a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
		}
	}
}

/// Metres in the tile's frame; the nodes are in the steps of the file.
void TerrainQueryLayer::cast_foliage(const Data& data, const double o[3], const double d[3], double t0, double t1, int64_t mask,
		const Tile& tile, std::shared_ptr<Data> keep, Hit& trunk, double& trunkT, std::vector<Leaves>& leaves) const {
	if (data.treeNodes.empty()) {
		return;
	}
	double inv[3];
	for (int a = 0; a < 3; ++a) {
		inv[a] = 1.0 / d[a];
	}
	uint32_t stack[96];
	uint32_t top = 0;
	stack[top++] = 0;
	while (top > 0) {
		const Node& n = data.treeNodes[stack[--top]];
		double lo[3], hi[3];
		for (int a = 0; a < 3; ++a) {
			lo[a] = data.lo[a] + n.lo[a] * static_cast<double>(data.step[a]);
			hi[a] = data.lo[a] + n.hi[a] * static_cast<double>(data.step[a]);
		}
		double a = t0, b = t1;
		if (!box_span(o, inv, lo, hi, a, b)) {
			continue;
		}
		const uint32_t first = n.link >> 4, count = n.link & 15;
		if (count == 0) {
			if (top < 94) {
				stack[top++] = first;
				stack[top++] = first + 1;
			}
			continue;
		}
		for (uint32_t i = first; i < first + count; ++i) {
			const Foliage& f = data.foliage[i];
			const bool bush = (f.shape & SHAPE_BUSH) != 0;
			if ((mask & (bush ? MASK_BUSH : MASK_TREE)) == 0) {
				continue;
			}
			const double s[3] = { o[0] - f.x, o[1] - f.y, o[2] };
			// The trunk: an upright cylinder up to the middle of the crown
			if (f.trunk > 0.0f) {
				const double qa = d[0] * d[0] + d[1] * d[1], qb = s[0] * d[0] + s[1] * d[1], qc = s[0] * s[0] + s[1] * s[1] - static_cast<double>(f.trunk) * f.trunk;
				const double disc = qb * qb - qa * qc;
				if (qa > 1e-12 && disc >= 0.0) {
					const double t = (-qb - std::sqrt(disc)) / qa, z = s[2] + d[2] * t;
					if (t >= t0 && t <= t1 && t < trunkT && z >= f.base && z <= 0.5 * (static_cast<double>(f.bottom) + f.top)) {
						trunkT = t;
						trunk.t = t;
						trunk.tile = &tile;
						trunk.data = keep;
						trunk.triangle = -1;
						trunk.bush = bush;
						trunk.normal = { s[0] + d[0] * t, s[1] + d[1] * t, 0.0 };
					}
				}
			}
			double in = t0, out = t1;
			const uint32_t shape = f.shape & 15u;
			if (shape == SHAPE_COLUMN) {
				const double clo[3] = { -static_cast<double>(f.radius), -static_cast<double>(f.radius), f.bottom };
				const double chi[3] = { f.radius, f.radius, f.top };
				if (!box_span(s, inv, clo, chi, in, out)) {
					continue;
				}
			} else if (shape == SHAPE_CONE) {
				// tip at the top: x^2 + y^2 = (k (top - z))^2 between bottom and top
				const double h = std::max(static_cast<double>(f.top) - f.bottom, 0.1), k = f.radius / h, w = f.top - s[2];
				if (d[2] != 0.0) {
					double za = (f.bottom - s[2]) / d[2], zb = w / d[2];
					if (za > zb) {
						std::swap(za, zb);
					}
					in = std::max(in, za);
					out = std::min(out, zb);
				} else if (s[2] < f.bottom || s[2] > f.top) {
					continue;
				}
				const double qa = d[0] * d[0] + d[1] * d[1] - k * k * d[2] * d[2], qb = s[0] * d[0] + s[1] * d[1] + k * k * w * d[2],
							 qc = s[0] * s[0] + s[1] * s[1] - k * k * w * w;
				if (std::fabs(qa) < 1e-12) {
					if (std::fabs(qb) < 1e-12) {
						if (qc > 0.0) {
							continue;
						}
					} else if (qb > 0.0) {
						out = std::min(out, -qc / (2.0 * qb));
					} else {
						in = std::max(in, -qc / (2.0 * qb));
					}
				} else {
					const double disc = qb * qb - qa * qc;
					if (disc < 0.0) {
						if (qa > 0.0) {
							continue;
						}
					} else {
						double ra = (-qb - std::sqrt(disc)) / qa, rb = (-qb + std::sqrt(disc)) / qa;
						if (ra > rb) {
							std::swap(ra, rb);
						}
						if (qa > 0.0) {
							in = std::max(in, ra);
							out = std::min(out, rb);
						} else if (d[2] > 0.0) { // steeper than the side: inside below the tip, before the first crossing
							out = std::min(out, ra);
						} else {
							in = std::max(in, rb);
						}
					}
				}
			} else {
				const double rz = std::max(0.5 * (static_cast<double>(f.top) - f.bottom), 0.05), r = std::max(static_cast<double>(f.radius), 0.05);
				const double e[3] = { d[0] / r, d[1] / r, d[2] / rz }, g[3] = { s[0] / r, s[1] / r, (s[2] - 0.5 * (static_cast<double>(f.top) + f.bottom)) / rz };
				const double qa = e[0] * e[0] + e[1] * e[1] + e[2] * e[2], qb = e[0] * g[0] + e[1] * g[1] + e[2] * g[2], qc = g[0] * g[0] + g[1] * g[1] + g[2] * g[2] - 1.0;
				const double disc = qb * qb - qa * qc;
				if (disc <= 0.0) {
					continue;
				}
				in = std::max(in, (-qb - std::sqrt(disc)) / qa);
				out = std::min(out, (-qb + std::sqrt(disc)) / qa);
			}
			if (out > in) {
				leaves.push_back({ in, out, bush, &tile });
			}
		}
	}
}

Dictionary TerrainQueryLayer::cast(const Vec& origin, const Vec& dir, double start, double end, int64_t mask, double foliageDepth) {
	struct Candidate {
		double t0, t1;
		uint32_t tile;
		double o[3], d[3];
	};
	std::vector<Candidate> found;
	auto touches = [&](const Vec& c, double radius) {
		const double x = c.x - origin.x, y = c.y - origin.y, z = c.z - origin.z;
		const double along = std::clamp(x * dir.x + y * dir.y + z * dir.z, start, end);
		const double px = x - dir.x * along, py = y - dir.y * along, pz = z - dir.z * along;
		return px * px + py * py + pz * pz <= radius * radius;
	};
	for (const Group& g : m_groups) {
		if (!touches(g.center, g.radius)) {
			continue;
		}
		for (uint32_t i : g.tiles) {
			const Tile& t = m_tiles[i];
			if (!touches(t.center, t.radius)) {
				continue;
			}
			Candidate c;
			c.tile = i;
			const double x = origin.x - t.origin.x, y = origin.y - t.origin.y, z = origin.z - t.origin.z;
			const Vec* axes[3] = { &t.east, &t.north, &t.up };
			double inv[3], lo[3], hi[3];
			for (int a = 0; a < 3; ++a) {
				c.o[a] = x * axes[a]->x + y * axes[a]->y + z * axes[a]->z;
				c.d[a] = dir.x * axes[a]->x + dir.y * axes[a]->y + dir.z * axes[a]->z;
				inv[a] = 1.0 / c.d[a];
				lo[a] = t.lo[a] - 0.05;
				hi[a] = t.hi[a] + 0.05;
			}
			c.t0 = start;
			c.t1 = end;
			if (box_span(c.o, inv, lo, hi, c.t0, c.t1)) {
				found.push_back(c);
			}
		}
	}
	std::sort(found.begin(), found.end(), [](const Candidate& a, const Candidate& b) { return a.t0 < b.t0; });

	Hit hit, trunk;
	double best = end, trunkT = NONE;
	std::vector<Leaves> leaves;
	// Where the ray has gone through foliageDepth metres of leaves (overlapping crowns count once)
	auto leaves_stop = [&](double limit, bool& bush, const Tile*& tile) {
		std::sort(leaves.begin(), leaves.end(), [](const Leaves& a, const Leaves& b) { return a.a < b.a; });
		double through = 0.0, reached = -NONE;
		for (const Leaves& l : leaves) {
			const double a = std::max(l.a, reached);
			if (a >= limit) {
				break;
			}
			if (l.b <= a) {
				continue;
			}
			if (through + (l.b - a) >= foliageDepth) {
				bush = l.bush;
				tile = l.tile;
				return a + (foliageDepth - through);
			}
			through += l.b - a;
			reached = l.b;
		}
		return NONE;
	};
	const bool wantsLeaves = (mask & (MASK_TREE | MASK_BUSH)) != 0;
	double stop = NONE;
	bool stopBush = false;
	const Tile* stopTile = nullptr;
	for (const Candidate& c : found) {
		if (c.t0 > std::min({ best, trunkT, stop })) {
			break;
		}
		Tile& tile = m_tiles[c.tile];
		const std::shared_ptr<Data> data = data_of(tile);
		if (!data) {
			continue;
		}
		update_tops(tile, *data);
		if ((mask & (MASK_SURFACES | MASK_TREE)) != 0) { // (the trunks of a district's trees are surfaces)
			double o[3], d[3];
			for (int a = 0; a < 3; ++a) {
				o[a] = (c.o[a] - data->lo[a]) / data->step[a];
				d[a] = c.d[a] / data->step[a];
			}
			cast_surfaces(*data, o, d, start, best, mask, m_areas[tile.area], tile, data, hit);
		}
		if (wantsLeaves) {
			cast_foliage(*data, c.o, c.d, c.t0, c.t1, mask, tile, data, trunk, trunkT, leaves);
			stop = leaves_stop(std::min(best, trunkT), stopBush, stopTile);
		}
	}

	Dictionary out;
	const double t = std::min({ hit.tile != nullptr ? hit.t : NONE, trunkT, stop });
	if (t == NONE) {
		return out;
	}
	Vec n;
	String material = "vegetation", name;
	int64_t cls = MASK_TREE;
	Color color(0.2f, 0.3f, 0.12f);
	int64_t landcover = -1;
	if (hit.tile != nullptr && t == hit.t) {
		const Surface& s = m_areas[hit.tile->area].surfaces[hit.data->surfaces[hit.triangle]];
		material = s.material;
		cls = static_cast<int64_t>(1) << s.cls;
		color = s.color;
		const uint16_t object = hit.data->objects[hit.triangle];
		if (object < hit.data->names.size()) {
			name = String::utf8(hit.data->names[object].c_str());
		}
		n = hit.normal;
		const Tile& tile = *hit.tile;
		n = { tile.east.x * n.x + tile.north.x * n.y + tile.up.x * n.z, tile.east.y * n.x + tile.north.y * n.y + tile.up.y * n.z, tile.east.z * n.x + tile.north.z * n.y + tile.up.z * n.z };
	} else if (t == trunkT) {
		cls = trunk.bush ? MASK_BUSH : MASK_TREE;
		material = "wood";
		const Tile& tile = *trunk.tile;
		n = { tile.east.x * trunk.normal.x + tile.north.x * trunk.normal.y, tile.east.y * trunk.normal.x + tile.north.y * trunk.normal.y, tile.east.z * trunk.normal.x + tile.north.z * trunk.normal.y };
	} else {
		cls = stopBush ? MASK_BUSH : MASK_TREE;
		n = { -dir.x, -dir.y, -dir.z };
	}
	const double length = std::sqrt(n.x * n.x + n.y * n.y + n.z * n.z);
	if (n.x * dir.x + n.y * dir.y + n.z * dir.z > 0.0) { // towards the source
		n = { -n.x, -n.y, -n.z };
	}
	PackedFloat64Array position;
	position.push_back(origin.x + dir.x * t);
	position.push_back(origin.y + dir.y * t);
	position.push_back(origin.z + dir.z * t);
	if (material == "terrain" && hit.data->classGrid > 0) {
		// the land-cover grid covers the tile from edge to edge in longitude and latitude
		const Tile& tile = *hit.tile;
		const double lon = std::atan2(position[1], position[0]) / DEG;
		const double lat = std::atan2(position[2], std::hypot(position[0], position[1]) * (1.0 - WGS84_E2)) / DEG; // (metres above the ellipsoid shift this by millimetres)
		const double size = 180.0 / static_cast<double>(1u << tile.level), grid = hit.data->classGrid;
		const int64_t x = static_cast<int64_t>(std::floor(((lon + 180.0) / size - tile.x) * grid)), y = static_cast<int64_t>(std::floor((1.0 - ((lat + 90.0) / size - tile.y)) * grid));
		if (x >= 0 && y >= 0 && x < hit.data->classGrid && y < hit.data->classGrid) {
			landcover = hit.data->classes[static_cast<size_t>(y) * hit.data->classGrid + x];
		}
	}
	out["range"] = t;
	out["position"] = position;
	out["normal"] = length > 0.0 ? Vector3(n.x / length, n.y / length, n.z / length) : Vector3();
	out["surface_material"] = material;
	out["class"] = cls;
	out["name"] = name;
	out["color"] = color;
	out["landcover"] = landcover;
	return out;
}

Dictionary TerrainQueryLayer::raycast(const PackedFloat64Array& origin, const PackedFloat64Array& direction, double start, double end, int64_t mask, double foliage_depth) {
	ERR_FAIL_COND_V_MSG(origin.size() != 3 || direction.size() != 3, Dictionary(), "TerrainQueryLayer.raycast: origin and direction have three numbers");
	const double length = std::sqrt(direction[0] * direction[0] + direction[1] * direction[1] + direction[2] * direction[2]);
	if (!(length > 0.0) || !(end >= start) || !std::isfinite(origin[0] + origin[1] + origin[2] + start + end)) {
		return Dictionary();
	}
	return cast({ origin[0], origin[1], origin[2] }, { direction[0] / length, direction[1] / length, direction[2] / length }, start, end, mask, std::max(foliage_depth, 0.0));
}

Dictionary TerrainQueryLayer::height(double latitude, double longitude, double top, int64_t mask) {
	const double lat = latitude * DEG, lon = longitude * DEG;
	const double sl = std::sin(lat), cl = std::cos(lat), so = std::sin(lon), co = std::cos(lon);
	const double n = WGS84_A / std::sqrt(1.0 - WGS84_E2 * sl * sl);
	const Vec from{ (n + top) * cl * co, (n + top) * cl * so, (n * (1.0 - WGS84_E2) + top) * sl };
	Dictionary hit = cast(from, { -cl * co, -cl * so, -sl }, 0.0, top + 12000.0, mask, 0.0);
	// The files round their points to a centimetre, each in its own steps: a ray may fall between two of them
	for (int i = 0; i < 4 && hit.is_empty() && covers(latitude, longitude); ++i) {
		const double e = i < 2 ? (i == 0 ? 0.03 : -0.03) : 0.0, u = i < 2 ? 0.0 : (i == 2 ? 0.03 : -0.03);
		hit = cast({ from.x - so * e - sl * co * u, from.y + co * e - sl * so * u, from.z + cl * u }, { -cl * co, -cl * so, -sl }, 0.0, top + 12000.0, mask, 0.0);
	}
	if (!hit.is_empty()) {
		hit["height"] = top - static_cast<double>(hit["range"]);
	}
	return hit;
}

void TerrainQueryLayer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("open", "folder"), &TerrainQueryLayer::open);
	ClassDB::bind_method(D_METHOD("close"), &TerrainQueryLayer::close);
	ClassDB::bind_method(D_METHOD("is_open"), &TerrainQueryLayer::is_open);
	ClassDB::bind_method(D_METHOD("covers", "latitude", "longitude"), &TerrainQueryLayer::covers);
	ClassDB::bind_method(D_METHOD("raycast", "origin", "direction", "start", "end", "mask", "foliage_depth"), &TerrainQueryLayer::raycast, DEFVAL(static_cast<int64_t>(MASK_SURFACES)), DEFVAL(0.0));
	ClassDB::bind_method(D_METHOD("height", "latitude", "longitude", "top", "mask"), &TerrainQueryLayer::height, DEFVAL(9000.0), DEFVAL(static_cast<int64_t>(MASK_SURFACES)));
	ClassDB::bind_method(D_METHOD("set_building_top", "name", "ellipsoid_height"), &TerrainQueryLayer::set_building_top);
	ClassDB::bind_method(D_METHOD("clear_building_top", "name"), &TerrainQueryLayer::clear_building_top);
	ClassDB::bind_method(D_METHOD("clear_building_tops"), &TerrainQueryLayer::clear_building_tops);
	ClassDB::bind_method(D_METHOD("preload", "latitude", "longitude", "megabytes"), &TerrainQueryLayer::preload);
	ClassDB::bind_method(D_METHOD("set_memory_limit", "megabytes"), &TerrainQueryLayer::set_memory_limit);
	ClassDB::bind_method(D_METHOD("get_memory_limit"), &TerrainQueryLayer::get_memory_limit);
	ClassDB::bind_method(D_METHOD("get_stats"), &TerrainQueryLayer::get_stats);
	ClassDB::bind_method(D_METHOD("get_missing_files"), &TerrainQueryLayer::get_missing_files);
	ClassDB::bind_method(D_METHOD("retry_missing"), &TerrainQueryLayer::retry_missing);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "memory_limit"), "set_memory_limit", "get_memory_limit");

	BIND_ENUM_CONSTANT(MASK_GROUND);
	BIND_ENUM_CONSTANT(MASK_WATER);
	BIND_ENUM_CONSTANT(MASK_BUILDING);
	BIND_ENUM_CONSTANT(MASK_OBJECT);
	BIND_ENUM_CONSTANT(MASK_TREE);
	BIND_ENUM_CONSTANT(MASK_BUSH);
	BIND_ENUM_CONSTANT(MASK_SURFACES);
	BIND_ENUM_CONSTANT(MASK_ALL);
}
