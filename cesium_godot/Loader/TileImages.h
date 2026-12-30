#pragma once
// Pictures of glTF files as Godot images. Any thread.

#include "Loader/TileGltf.h"

namespace tile_loader {

/// Converts a decoded glTF image into a Godot Image with mipmaps; one that is compressed for the GPU keeps its own. Null for
/// what Godot has no format for.
Ref<Image> to_godot_image(const ImageAsset& asset);

/// A map of classes (the red channel is the class) as an uncompressed image of one byte a texel, without mipmaps, to be read
/// on the processor. Null if it cannot be read.
Ref<Image> to_class_image(const ImageAsset& asset);

} // namespace tile_loader
