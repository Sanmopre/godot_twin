#ifndef TILE_PLANTS_H
#define TILE_PLANTS_H

#include "CesiumGDModelLoader.h"

#include <string>
#include <vector>

/// Which parts of a tile are plants that move in the wind (PlantWind), and where each of them stands: the shader bends a
/// plant from its foot. Made on the load worker.
struct TilePlants {
	/// By the name of its glTF material: trees, crops, grass. Not the pictures of far trees, not hedges and pots, which have
	/// no foot to bend from.
	static TileMaterialData::Plant kind_of(const std::string& materialName);

	/// The surfaces of an instanced model: it stands at its origin, y up.
	static void mark_prototype(std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials);

	/// Trees merged into the tile mesh: their trunks are found in the bark, and each piece of bark or spray of leaves goes
	/// to the tree it touches. Without a trunk nothing is marked. `up`: away from the Earth, in the axes of the vertices.
	static void mark_merged(std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials, const Vector3& up);
};

#endif // !TILE_PLANTS_H
