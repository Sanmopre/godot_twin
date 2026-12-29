#ifndef TILE_DETAIL_H
#define TILE_DETAIL_H

#include "CesiumGDModelLoader.h"

#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

/// Cheaper geometry for what is drawn small, made on the load worker: the shapes that cast the shadows, and coarser index
/// lists (Godot's mesh LODs) of detailed models.
struct TileDetail {
	/// The opaque casters of a mesh merged into a single-sided and a double-sided surface (either may be empty): positions
	/// only, simplified by less than a shadow map can show, with coarser levels for the distance.
	struct ShadowShapes {
		TileSurfaceData sides[2];
		/// False: the mesh is so simple that it had better cast its own shadow.
		bool used = false;
	};
	ShadowShapes shapes;
	/// The coarser levels of each surface of an instanced model (empty: not made).
	std::vector<std::vector<TileSurfaceData::Level>> levels;

	static ShadowShapes make_shapes(const std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials);
	/// Adds the shapes, as shadow-only surfaces, and their materials. Cut-out casters (leaves) get a copy there too, with
	/// their material and without what only shading needs. Returns whether the drawn surfaces must not cast shadows any more.
	static bool add_shapes(const ShadowShapes& shapes, std::vector<TileSurfaceData>& surfaces, std::vector<TileMaterialData>& materials);
	/// Coarser levels for each detailed opaque surface of an instanced model.
	static std::vector<std::vector<TileSurfaceData::Level>> make_levels(const std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials);
};

/// The detail of the instanced models: a model is in many tiles, and its detail is made once.
class TileDetailCache {
public:
	/// Any thread. `make` runs once per key while the entry is kept.
	std::shared_ptr<const TileDetail> get(const std::string& key, const std::function<TileDetail()>& make);

private:
	struct Entry {
		std::once_flag once;
		std::shared_ptr<const TileDetail> detail;
	};
	std::mutex m_mutex;
	std::unordered_map<std::string, std::shared_ptr<Entry>> m_entries;
};

#endif // !TILE_DETAIL_H
