#pragma once
// The search tree above the tiles: finds the tiles a ray can hit without looking at each of them. Its boxes are in ECEF, in
// double precision, so it stays right when the origin moves and is only built again when other tiles are shown.

#include "Utils/TileRayData.h"

#include <glm/ext/vector_double3.hpp>
#include <cstdint>
#include <functional>
#include <memory>
#include <vector>

class TileRayTree {
public:
	struct Tile {
		uint64_t id = 0; // of its node
		std::shared_ptr<const TileRayData> data;
		glm::dvec3 anchor{ 0.0 }; // ECEF position its vertices are relative to
	};
	struct Hit {
		const Tile* tile = nullptr;
		TileRayHit hit;
	};

	void build(std::vector<Tile> tiles);
	void clear();
	size_t size() const { return m_tiles.size(); }

	/// Nearest hit of the segment from (ECEF) + t * direction, t in [0, 1], with the tiles that `accept` takes. `accept` is
	/// asked only for the tiles whose box the segment enters before the nearest hit so far.
	bool intersect(const glm::dvec3& from, const glm::dvec3& direction, const std::function<bool(const Tile&)>& accept, Hit& hit) const;

private:
	struct Node {
		glm::dvec3 min;
		glm::dvec3 max;
		uint32_t first; // inner: left child (right = first + 1); leaf: the tile
		bool leaf;
	};
	std::vector<Tile> m_tiles;
	std::vector<Node> m_nodes;
};
