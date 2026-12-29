#ifndef TERRAIN_QUERY_LAYER_H
#define TERRAIN_QUERY_LAYER_H

#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
using namespace godot;
#elif defined(CESIUM_GD_MODULE)
#include "core/object/ref_counted.h"
#endif

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

/// Heights and lines of sight anywhere in a tileset, whatever its cameras have loaded: answers rays from the tileset's
/// query layer (the folder query/ that `tiler query` of spain_tileset_generator writes: the ground, buildings and
/// tree crowns without pictures, one small file per ~500 m). Files are read when a ray first touches them, or ahead
/// of that by preload(). Points and directions are ECEF in double precision, so nothing depends on the origin.
class TerrainQueryLayer : public RefCounted {
	GDCLASS(TerrainQueryLayer, RefCounted)

public:
	/// What a ray may hit (bits).
	enum Mask {
		MASK_GROUND = 1,
		MASK_WATER = 2,
		MASK_BUILDING = 4,
		MASK_OBJECT = 8,
		MASK_TREE = 16,
		MASK_BUSH = 32,
		MASK_SURFACES = 15,
		MASK_ALL = 63,
	};

	~TerrainQueryLayer();

	/// Opens `<folder>/index.json` (a path of this computer, res:// or user://). False when there is none or its version is unknown.
	bool open(const String& folder);
	void close();
	bool is_open() const { return !m_tiles.empty(); }

	/// Whether the layer has the ground at a point: rays there need nothing else.
	bool covers(double latitude, double longitude) const;

	/// The first thing hit from `start` to `end` metres along a ray. `origin`: ECEF; `direction`: ECEF components, any
	/// length. Leaves let a ray pass until it has gone through `foliage_depth` metres of them (0: the first leaf stops
	/// it); a trunk always stops it. Returns {} or {range, position, normal, surface_material, class, name, color,
	/// landcover}: metres, ECEF, ECEF, the tiles' extras.surface_material, a Mask bit, the building's reference or "",
	/// the material's colour, and the land-cover class of terrain (-1: none).
	Dictionary raycast(const PackedFloat64Array& origin, const PackedFloat64Array& direction, double start, double end, int64_t mask, double foliage_depth);

	/// The height (ellipsoid, metres) of the highest surface at a point, from `top` down: raycast's keys and `height`.
	Dictionary height(double latitude, double longitude, double top, int64_t mask);

	/// A building that lost its upper part: what lies above `ellipsoid_height` no longer stops rays (-INF: nothing is
	/// left of it). `name` is the reference raycast gives.
	void set_building_top(const String& name, double ellipsoid_height);
	void clear_building_top(const String& name);
	void clear_building_tops();

	/// Reads all files on a thread, nearest to the point first, up to `megabytes` in memory.
	void preload(double latitude, double longitude, double megabytes);
	/// Memory the files may take (the least recently used go first).
	void set_memory_limit(double megabytes);
	double get_memory_limit() const;
	/// {tiles, loaded, memory_mb, loads, load_ms, missing}
	Dictionary get_stats() const;
	/// Files of the index that could not be read (relative to the folder), e.g. to fetch them from the web.
	PackedStringArray get_missing_files() const;
	/// Tries the missing files again.
	void retry_missing();

protected:
	static void _bind_methods();

private:
	struct Vec {
		double x = 0, y = 0, z = 0;
	};
	struct Node {
		uint16_t lo[3], hi[3];
		uint32_t link; // first << 4 | count; count 0: inner node, children first and first + 1
	};
	struct Foliage {
		float x, y, base, bottom, top, radius, trunk;
		uint32_t shape;
	};
	struct Data {
		float lo[3], step[3];
		std::vector<uint16_t> vertices;
		std::vector<uint32_t> indices;
		std::vector<uint8_t> surfaces;
		std::vector<uint16_t> objects;
		std::vector<Node> nodes, treeNodes;
		std::vector<Foliage> foliage;
		std::vector<uint8_t> classes;
		uint32_t classGrid = 0;
		std::vector<std::string> names;
		std::vector<double> tops; // per name: height above the frame's origin that is left; empty: all whole
		uint64_t topsRevision = ~0ull;
		size_t bytes = 0;
	};
	struct Tile {
		int32_t x = 0, y = 0, level = 0;
		int32_t area = 0;
		double height = 0;       // of the frame, above the ellipsoid
		Vec origin, east, north, up; // frame at the middle of the tile
		Vec center;              // sphere around the box, ECEF
		double radius = 0;
		float lo[3], hi[3];
		std::shared_ptr<Data> data;
		uint64_t used = 0;
		bool missing = false;
	};
	struct Surface {
		String material;
		int32_t cls = 0;
		Color color;
	};
	struct Area {
		String folder;
		std::vector<Surface> surfaces;
	};
	struct Group {
		Vec center;
		double radius = 0;
		std::vector<uint32_t> tiles;
	};
	struct Hit {
		double t = 0;
		const Tile* tile = nullptr;
		std::shared_ptr<Data> data;
		int64_t triangle = -1; // -1: foliage
		bool bush = false;
		Vec normal;
	};
	struct Leaves {
		double a, b;
		bool bush;
		const Tile* tile;
	};

	bool read_index(const String& folder);
	std::shared_ptr<Data> data_of(Tile& tile);
	std::shared_ptr<Data> read_file(const Tile& tile) const;
	void trim(); // (m_mutex held)
	void update_tops(const Tile& tile, Data& data) const;
	String file_of(const Tile& tile) const;
	void stop_preload();
	Dictionary cast(const Vec& origin, const Vec& direction, double start, double end, int64_t mask, double foliageDepth);
	void cast_surfaces(const Data& data, const double o[3], const double d[3], double t0, double& best, int64_t mask, const Area& area, const Tile& tile, std::shared_ptr<Data> keep, Hit& hit) const;
	void cast_foliage(const Data& data, const double o[3], const double d[3], double t0, double t1, int64_t mask, const Tile& tile, std::shared_ptr<Data> keep, Hit& trunk, double& trunkT, std::vector<Leaves>& leaves) const;

	std::vector<Area> m_areas;
	std::vector<Tile> m_tiles;
	std::vector<Group> m_groups;
	std::unordered_set<uint64_t> m_at;              // the places that have a file
	std::unordered_set<int32_t> m_levels;
	std::unordered_map<std::string, double> m_tops;           // ellipsoid heights
	uint64_t m_topsRevision = 0;

	mutable std::mutex m_mutex; // the tiles' data, used and missing, and the numbers below
	size_t m_memory = 0;
	size_t m_limit = size_t(1024) << 20;
	uint64_t m_clock = 0;
	int64_t m_loads = 0;
	double m_loadMs = 0;
	std::thread m_worker;
	std::atomic<bool> m_stop{ false };
};

VARIANT_ENUM_CAST(TerrainQueryLayer::Mask);

#endif
