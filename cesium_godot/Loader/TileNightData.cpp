#include "Loader/TileNightData.h"

#include <godot_cpp/variant/quaternion.hpp>
#include <array>

namespace tile_loader {

namespace {

constexpr int32_t MASK_SIZE = 128;
constexpr int32_t PANE_SIZE = 8; // texels of the mask: smaller than a window, larger than a brick
constexpr real_t PIECE_GAP = 0.35f; // m between two lanterns

float smooth(float from, float to, float x) {
	const float t = std::clamp((x - from) / (to - from), 0.0f, 1.0f);
	return t * t * (3.0f - 2.0f * t);
}

/// The first mipmap that is at most twice as large as the mask, uncompressed, as RGBA8.
Ref<Image> small_picture(const Ref<Image>& picture) {
	int32_t level = 0;
	const int32_t levels = picture->has_mipmaps() ? picture->get_mipmap_count() : 0;
	while (level < levels && std::max(picture->get_width() >> level, picture->get_height() >> level) > MASK_SIZE * 2) {
		++level;
	}
	const int64_t begin = picture->get_mipmap_offset(level);
	const int64_t end = level < levels ? picture->get_mipmap_offset(level + 1) : picture->get_data_size();
	Ref<Image> small = Image::create_from_data(std::max(1, picture->get_width() >> level), std::max(1, picture->get_height() >> level), false,
			picture->get_format(), picture->get_data().slice(begin, end));
	if (small.is_null() || small->is_empty() || (small->is_compressed() && small->decompress() != OK)) {
		return Ref<Image>();
	}
	small->convert(Image::FORMAT_RGBA8);
	while (small->get_width() > MASK_SIZE * 2 || small->get_height() > MASK_SIZE * 2) {
		small->resize(std::max(small->get_width() / 2, MASK_SIZE), std::max(small->get_height() / 2, MASK_SIZE), Image::INTERPOLATE_BILINEAR);
	}
	small->resize(MASK_SIZE, MASK_SIZE, Image::INTERPOLATE_BILINEAR);
	return small;
}

} // namespace

bool is_facade(const TileMaterialData& material) {
	return material.baseColorImage >= 0 && material.alphaMode != 2 && // (blended: grime on a wall)
			(!material.facade.empty() || material.surfaceMaterial == "plaster" || material.surfaceMaterial == "stone" || material.surfaceMaterial == "brick");
}

bool is_lamp(const std::string& surfaceMaterial) {
	return surfaceMaterial == "light";
}

TileGlass find_glass(const Ref<Image>& picture) {
	TileGlass result;
	if (picture.is_null() || picture->is_empty()) {
		return result;
	}
	const Ref<Image> small = small_picture(picture);
	if (small.is_null()) {
		return result;
	}
	static const std::array<float, 256> LINEAR = [] {
		std::array<float, 256> table{};
		for (int i = 0; i < 256; ++i) {
			table[i] = Color(i / 255.0f, 0.0f, 0.0f).srgb_to_linear().r;
		}
		return table;
	}();
	constexpr int32_t ACROSS = MASK_SIZE / PANE_SIZE;
	std::array<float, ACROSS * ACROSS> panes{};
	double total = 0.0;
	const PackedByteArray pixels = small->get_data();
	PackedByteArray mask;
	mask.resize(MASK_SIZE * MASK_SIZE);
	uint8_t* out = mask.ptrw();
	const uint8_t* in = pixels.ptr();
	for (int32_t y = 0; y < MASK_SIZE; ++y) {
		for (int32_t x = 0; x < MASK_SIZE; ++x, in += 4) {
			const float r = LINEAR[in[0]], g = LINEAR[in[1]], b = LINEAR[in[2]];
			const float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
			const float glass = smooth(0.30f, 0.14f, luma) * smooth(-0.03f, 0.04f, b - r);
			*out++ = static_cast<uint8_t>(glass * 255.0f);
			total += glass;
			panes[y / PANE_SIZE * ACROSS + x / PANE_SIZE] += glass / (PANE_SIZE * PANE_SIZE);
		}
	}
	const bool windows = *std::max_element(panes.begin(), panes.end()) >= 0.5f;
	result.share = windows ? static_cast<float>(total / (MASK_SIZE * MASK_SIZE)) : 0.0f;
	if (result.share >= 0.01f) {
		result.mask = Image::create_from_data(MASK_SIZE, MASK_SIZE, false, Image::FORMAT_L8, mask);
		result.mask->generate_mipmaps();
	}
	return result;
}

TileLamps find_lamps(const PackedVector3Array& vertices, const PackedInt32Array& indices, const Vector3& up) {
	TileLamps result;
	if (vertices.is_empty()) {
		return result;
	}
	const Basis upright(Quaternion(up, Vector3(0, 1, 0))); // turns the mesh so that Y is up
	const Basis back = upright.inverse();
	const Vector3* v = vertices.ptr();
	result.bounds = AABB(v[0], Vector3());
	for (int64_t i = 1; i < vertices.size(); ++i) {
		result.bounds.expand_to(v[i]);
	}
	std::vector<AABB> pieces;
	const int32_t* idx = indices.ptr();
	const int64_t count = indices.is_empty() ? vertices.size() : indices.size();
	auto corner = [&](int64_t i) { return upright.xform(v[indices.is_empty() ? i : idx[i]]); };
	for (int64_t t = 0; t + 2 < count; t += 3) {
		AABB triangle(corner(t), Vector3());
		triangle.expand_to(corner(t + 1));
		triangle.expand_to(corner(t + 2));
		// (the triangles of a piece follow each other: the last piece found is asked first)
		auto piece = std::find_if(pieces.rbegin(), pieces.rend(), [&](const AABB& box) { return box.grow(PIECE_GAP).intersects(triangle); });
		if (piece != pieces.rend()) {
			piece->merge_with(triangle);
		} else {
			pieces.push_back(triangle);
		}
	}
	result.pieces.resize(static_cast<int64_t>(pieces.size()) * 6);
	float* out = result.pieces.ptrw();
	for (const AABB& piece : pieces) {
		const Vector3 centre = back.xform(piece.get_center());
		for (const real_t value : { centre.x, centre.y, centre.z, piece.size.x, piece.size.y, piece.size.z }) {
			*out++ = static_cast<float>(value);
		}
	}
	return result;
}

void measure_lamps(std::vector<TileSurfaceData>& surfaces, const Vector3& up) {
	for (TileSurfaceData& surface : surfaces) {
		if (surface.materialIndex < 0 || !is_lamp(surface.surfaceMaterial) || surface.lightSprites || surface.vertices.is_empty() ||
				surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES) {
			continue;
		}
		TileLamps lamps = find_lamps(surface.vertices, surface.indices, up);
		surface.lampBounds = lamps.bounds;
		surface.lampPieces = std::move(lamps.pieces);
	}
}

} // namespace tile_loader
