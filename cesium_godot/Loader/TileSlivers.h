#pragma once
// Triangles without width in the meshes of a tile. Any thread.

#include <cstddef>
#include <cstdint>
#include <vector>

#include "godot_cpp/variant/vector3.hpp"

namespace tile_loader {

/// Takes the triangles without width out of a triangle list and returns how many there were.
///
/// A face with a point in the middle of an edge, cut into triangles, often gives one whose three corners lie in one line.
/// Seen from both sides it is not culled, and a pixel it covers has no valid position, normal or texture coordinate
/// (0 / 0): it comes out as NaN, which the glow spreads into a white flash. Leaving such a triangle out would open a gap
/// between its two short sides and its long one, so the triangle on the long side is cut in two at the corner in the
/// middle instead: the same surface, without the sliver. One without a neighbour there just goes.
///
/// What is thinner than `width` (in the units of `vertices`), or than the rounding of the coordinates, counts as a sliver.
/// The vertices do not change.
size_t remove_slivers(const godot::Vector3* vertices, size_t vertexCount, std::vector<uint32_t>& indices, double width = 1.0e-5);

} // namespace tile_loader
