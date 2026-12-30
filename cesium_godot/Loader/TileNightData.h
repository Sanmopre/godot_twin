#pragma once
// What night lights need to know of a tile (NightLights in the addon), found on the load worker: reading the pictures and
// meshes back from the graphics card stops the frame.

#include "Loader/TileGltf.h"

namespace tile_loader {

/// The surface materials of facades that may have windows, and of lamps. NightLights can be told to look for others, which it
/// then reads back itself.
bool is_facade(const TileMaterialData& material);
bool is_lamp(const std::string& surfaceMaterial);

/// The glass of a facade picture (window panes: dark, bluish texels) as a smooth 128 x 128 mask with mipmaps, and its share of
/// the picture. The picture is box-filtered down first, so curtains and reflections painted on the glass average out instead
/// of speckling. A wall without windows can have dark, bluish texels too (single bricks, joints of old stone): unless some
/// square of 8 x 8 texels is mostly glass, there are no windows in it. Then, or below 1 %, there is no mask.
TileGlass find_glass(const Ref<Image>& picture);

/// The lamps in a mesh of triangles.
struct TileLamps {
	AABB bounds;
	PackedFloat32Array pieces; // of each: its middle, and its size in upright axes (x, up, z)
};

/// The boxes of the pieces of a mesh, which are at least 35 cm apart. `up`: away from the Earth, in the axes of the vertices.
/// Without indices, every three vertices are a triangle.
TileLamps find_lamps(const PackedVector3Array& vertices, const PackedInt32Array& indices, const Vector3& up);

/// Fills TileSurfaceData::lampBounds and lampPieces of the surfaces made of lamps. `up`: away from the Earth, in the axes of
/// the vertices.
void measure_lamps(std::vector<TileSurfaceData>& surfaces, const Vector3& up);

} // namespace tile_loader
