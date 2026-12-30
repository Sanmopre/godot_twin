#pragma once
// Reads the materials of a glTF. Any thread.

#include "Loader/TileGltf.h"

namespace tile_loader {

/// The parameters of a material; marks the images it uses.
TileMaterialData extract_material(const Model& model, const CesiumGltf::Material& material, std::vector<bool>& usedImages);

} // namespace tile_loader
