#pragma once
// Bakes the primitives of a glTF into the surfaces of a tile. Any thread.

#include "Loader/TileFeatureReader.h"
#include "Loader/TileGltf.h"

namespace tile_loader {

/// Transforms of every instance of a node with EXT_mesh_gpu_instancing, in the node's local frame. Empty when the node has no
/// (valid) instancing data.
std::vector<glm::dmat4> read_gpu_instances(const Model& model, const CesiumGltf::Node& node);

/// Bakes one glTF primitive, transformed by `local`, into the matching surface of `surfaces` (same material and vertex
/// layout), creating it if needed. Hidden features (FeatureTables) are left out. `feature` is the feature of the whole
/// primitive (an instance), -1 = its vertices' own. `indices` is only memory to work in.
void bake_primitive(const Model& model, const MeshPrimitive& primitive, const glm::dmat4& local, std::vector<TileSurfaceData>& surfaces, std::vector<uint32_t>& indices, const FeatureTables& tables, int32_t feature = -1);

/// Tangents for the surfaces that have a normal map but came without them. Per vertex: the area-weighted direction of
/// +u over the triangles around it, made perpendicular to the normal; w is the sign that makes cross(normal, tangent) * w
/// point towards image up (-v), the glTF (MikkTSpace) convention for normal maps.
void add_missing_tangents(const std::vector<TileMaterialData>& materials, std::vector<TileSurfaceData>& surfaces);

/// Centre of a primitive's POSITION bounds in its own frame, if it has positions.
std::optional<glm::dvec3> primitive_local_center(const Model& model, const MeshPrimitive& primitive);

} // namespace tile_loader
