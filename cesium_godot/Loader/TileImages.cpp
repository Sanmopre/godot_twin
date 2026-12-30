#include "Loader/TileImages.h"

namespace tile_loader {

namespace {

/// A GPU-compressed image (KTX2, transcoded by the reader to a format this GPU has: see Cesium3DTileset's
/// ktx2TranscodeTargets) as a Godot Image. It keeps its own mipmaps: compressed ones cannot be generated here.
Ref<Image> compressed_godot_image(const ImageAsset& asset) {
	Image::Format format;
	int64_t blockBytes = 16;
	switch (asset.compressedPixelFormat) {
		case GpuCompressedPixelFormat::BC1_RGB:
			format = Image::FORMAT_DXT1;
			blockBytes = 8;
			break;
		case GpuCompressedPixelFormat::BC3_RGBA:
			format = Image::FORMAT_DXT5;
			break;
		case GpuCompressedPixelFormat::BC7_RGBA:
			format = Image::FORMAT_BPTC_RGBA;
			break;
		case GpuCompressedPixelFormat::ETC2_RGBA:
			format = Image::FORMAT_ETC2_RGBA8;
			break;
		case GpuCompressedPixelFormat::ASTC_4x4_RGBA:
			format = Image::FORMAT_ASTC_4x4;
			break;
		default:
			ERR_PRINT("[3D Tiles] unsupported GPU-compressed tile texture format");
			return Ref<Image>();
	}
	auto mipBytes = [&](int32_t level) {
		const int64_t w = std::max(1, asset.width >> level);
		const int64_t h = std::max(1, asset.height >> level);
		return ((w + 3) / 4) * ((h + 3) / 4) * blockBytes;
	};
	// Godot wants the whole chain down to 1 x 1, or no mipmaps at all
	int32_t levels = 1;
	while ((asset.width >> levels) > 0 || (asset.height >> levels) > 0) {
		++levels;
	}
	const bool chain = levels > 1 && static_cast<int32_t>(asset.mipPositions.size()) >= levels;
	const int32_t used = chain ? levels : 1;
	int64_t total = 0;
	for (int32_t i = 0; i < used; ++i) {
		total += mipBytes(i);
	}
	PackedByteArray bytes;
	bytes.resize(total);
	uint8_t* out = bytes.ptrw();
	for (int32_t i = 0; i < used; ++i) {
		const size_t offset = asset.mipPositions.empty() ? 0 : asset.mipPositions[i].byteOffset;
		const size_t size = static_cast<size_t>(mipBytes(i));
		if (offset + size > asset.pixelData.size()) {
			return Ref<Image>();
		}
		memcpy(out, asset.pixelData.data() + offset, size);
		out += size;
	}
	return Image::create_from_data(asset.width, asset.height, chain, format, bytes);
}

} // namespace

Ref<Image> to_godot_image(const ImageAsset& asset) {
	if (asset.width <= 0 || asset.height <= 0 || asset.pixelData.empty()) {
		return Ref<Image>();
	}
	if (asset.compressedPixelFormat != GpuCompressedPixelFormat::NONE) {
		return compressed_godot_image(asset);
	}
	Image::Format format;
	if (asset.bytesPerChannel != 1) {
		return Ref<Image>();
	}
	switch (asset.channels) {
		case 1:
			format = Image::FORMAT_L8;
			break;
		case 2:
			format = Image::FORMAT_LA8;
			break;
		case 3:
			format = Image::FORMAT_RGB8;
			break;
		case 4:
			format = Image::FORMAT_RGBA8;
			break;
		default:
			return Ref<Image>();
	}
	const size_t baseSize = static_cast<size_t>(asset.width) * asset.height * asset.channels;
	if (asset.pixelData.size() < baseSize) {
		return Ref<Image>();
	}
	PackedByteArray bytes;
	bytes.resize(static_cast<int64_t>(baseSize));
	memcpy(bytes.ptrw(), asset.pixelData.data(), baseSize);
	Ref<Image> image = Image::create_from_data(asset.width, asset.height, false, format, bytes);
	if (image.is_valid()) {
		image->generate_mipmaps();
	}
	return image;
}

Ref<Image> to_class_image(const ImageAsset& asset) {
	Ref<Image> image = to_godot_image(asset);
	if (image.is_null() || (image->is_compressed() && image->decompress() != OK)) {
		return Ref<Image>();
	}
	image->clear_mipmaps();
	image->convert(Image::FORMAT_R8);
	return image;
}

} // namespace tile_loader
