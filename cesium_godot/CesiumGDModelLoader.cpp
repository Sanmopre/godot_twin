#include "CesiumGDModelLoader.h"
#include "CesiumGltf/BufferView.h"
#include "error_names.hpp"
#include "missing_functions.hpp"
#include <cstdint>

#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/surface_tool.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/core/error_macros.hpp>
#include "godot_cpp/classes/array_mesh.hpp"
#include "godot_cpp/classes/file_access.hpp"
#include <godot_cpp/classes/shader.hpp>
#include <godot_cpp/classes/shader_material.hpp>
#include <godot_cpp/classes/resource_loader.hpp>
#include "godot_cpp/variant/array.hpp"
#include "godot_cpp/variant/packed_int32_array.hpp"
#include "godot_cpp/variant/packed_vector2_array.hpp"
#include "godot_cpp/variant/packed_vector3_array.hpp"
using namespace godot;
#elif defined(CESIUM_GD_MODULE)
#include "scene/resources/image_texture.h"
#include "scene/resources/surface_tool.h"
#include "scene/3d/mesh_instance_3d.h"
#include "core/error/error_macros.h"
#include "core/io/resource_loader.h"
#include "scene/resources/shader.h"
#include "scene/resources/shader_material.h"
#endif

#include <CesiumGltfReader/GltfReader.h>
#include "Utils/CesiumGDTextureLoader.h"
#include "Utils/TileDetail.h"
#include "Utils/TilePlants.h"
#include "Utils/TileResourceCache.h"
#include "CesiumGeospatial/Ellipsoid.h"
#include "CesiumGltf/ExtensionCesiumRTC.h"
#include "CesiumGltf/ExtensionKhrTextureTransform.h"
#include <CesiumGltf/ExtensionKhrMaterialsUnlit.h>
#include <CesiumUtility/JsonValue.h>
#include "CesiumGeometry/Transforms.h"
#include <CesiumGltf/AccessorUtility.h>
#include <CesiumGltf/AccessorView.h>
#include <CesiumGltf/ExtensionExtMeshGpuInstancing.h>
#include <CesiumGltf/ExtensionExtInstanceFeatures.h>
#include <CesiumGltf/ExtensionExtMeshFeatures.h>
#include <CesiumGltf/ExtensionModelExtStructuralMetadata.h>
#include <CesiumGltf/PropertyTableView.h>
#include <CesiumGltfContent/GltfUtilities.h>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/quaternion.hpp>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <limits>
#include <map>
#include <tuple>
#include <optional>
#include <unordered_map>
#include <variant>

#undef OPAQUE

constexpr int32_t RGBA_CHANNEL_COUNT = 4;
constexpr int32_t RGB_CHANNEL_COUNT = 3;

namespace {

using CesiumGltf::Accessor;
using CesiumGltf::AccessorView;
using CesiumGltf::AccessorViewStatus;
using CesiumGltf::CountFromAccessor;
using CesiumGltf::ExtensionExtMeshGpuInstancing;
using CesiumGltf::ExtensionKhrMaterialsUnlit;
using CesiumGltf::GpuCompressedPixelFormat;
using CesiumGltf::ImageAsset;
using CesiumGltf::IndexAccessorType;
using CesiumGltf::MaterialPBRMetallicRoughness;
using CesiumGltf::MeshPrimitive;
using CesiumGltf::Model;
using CesiumGltf::NormalAccessorType;
using CesiumGltf::PositionAccessorType;
using CesiumGltf::QuaternionAccessorType;
using CesiumGltf::Sampler;
using CesiumGltf::StatusFromAccessor;
using CesiumGltf::TexCoordAccessorType;
using CesiumGltf::TexCoordFromAccessor;
using CesiumGltf::getIndexAccessorView;
using CesiumGltf::getNormalAccessorView;
using CesiumGltf::getPositionAccessorView;
using CesiumGltf::getQuaternionAccessorView;
using CesiumGltf::getTexCoordAccessorView;
using CesiumGltf::AccessorTypes;

constexpr int32_t MAX_SURFACES_PER_MESH = 256; // RenderingServer limit

/// Transforms of every instance of a node with EXT_mesh_gpu_instancing, in the
/// node's local frame. Empty when the node has no (valid) instancing data.
std::vector<glm::dmat4> read_gpu_instances(const Model& model, const CesiumGltf::Node& node) {
	std::vector<glm::dmat4> result;
	const ExtensionExtMeshGpuInstancing* ext = node.getExtension<ExtensionExtMeshGpuInstancing>();
	if (ext == nullptr || ext->attributes.empty()) {
		return result;
	}
	auto accessorFor = [&](const char* name) -> const Accessor* {
		auto it = ext->attributes.find(name);
		return it == ext->attributes.end() ? nullptr : Model::getSafe(&model.accessors, it->second);
	};
	const Accessor* translations = accessorFor("TRANSLATION");
	const Accessor* rotations = accessorFor("ROTATION");
	const Accessor* scales = accessorFor("SCALE");
	int64_t count = 0;
	for (const Accessor* a : { translations, rotations, scales }) {
		if (a != nullptr) {
			count = count == 0 ? a->count : std::min(count, a->count);
		}
	}
	if (count <= 0) {
		return result;
	}
	result.assign(static_cast<size_t>(count), glm::dmat4(1.0));
	if (translations != nullptr) {
		AccessorView<AccessorTypes::VEC3<float>> view(model, *translations);
		if (view.status() == AccessorViewStatus::Valid) {
			for (int64_t i = 0; i < count; ++i) {
				const auto& v = view[i].value;
				result[i] = glm::translate(result[i], glm::dvec3(v[0], v[1], v[2]));
			}
		}
	}
	if (rotations != nullptr) {
		QuaternionAccessorType quatView = getQuaternionAccessorView(model, rotations);
		std::visit(
				[&](auto&& view) {
					using ViewT = std::decay_t<decltype(view)>;
					if constexpr (!std::is_same_v<ViewT, std::monostate>) {
						if (view.status() != AccessorViewStatus::Valid) {
							return;
						}
						for (int64_t i = 0; i < count && i < view.size(); ++i) {
							const auto& q = view[i].value;
							using C = std::decay_t<decltype(q[0])>;
							auto norm = [](C c) -> double {
								if constexpr (std::is_floating_point_v<C>) {
									return static_cast<double>(c);
								} else {
									return std::max(static_cast<double>(c) / std::numeric_limits<C>::max(), -1.0);
								}
							};
							// glTF stores x, y, z, w; glm::dquat takes w, x, y, z
							glm::dquat quat(norm(q[3]), norm(q[0]), norm(q[1]), norm(q[2]));
							result[i] = result[i] * glm::mat4_cast(glm::normalize(quat));
						}
					}
				},
				quatView);
	}
	if (scales != nullptr) {
		AccessorView<AccessorTypes::VEC3<float>> view(model, *scales);
		if (view.status() == AccessorViewStatus::Valid) {
			for (int64_t i = 0; i < count; ++i) {
				const auto& v = view[i].value;
				result[i] = glm::scale(result[i], glm::dvec3(v[0], v[1], v[2]));
			}
		}
	}
	return result;
}

/// Index list as triangle list / line list / points. Returns false on bad data.
bool read_indices(const Model& model, const MeshPrimitive& primitive, int64_t vertexCount, std::vector<uint32_t>& out) {
	out.clear();
	IndexAccessorType indexView = getIndexAccessorView(model, primitive);
	std::vector<uint32_t> raw;
	if (std::holds_alternative<std::monostate>(indexView)) {
		if (primitive.indices >= 0) {
			return false; // indices declared but unreadable
		}
		raw.resize(static_cast<size_t>(vertexCount));
		for (int64_t i = 0; i < vertexCount; ++i) {
			raw[i] = static_cast<uint32_t>(i);
		}
	} else {
		bool ok = true;
		std::visit(
				[&](auto&& view) {
					using ViewT = std::decay_t<decltype(view)>;
					if constexpr (!std::is_same_v<ViewT, std::monostate>) {
						if (view.status() != AccessorViewStatus::Valid) {
							ok = false;
							return;
						}
						raw.resize(static_cast<size_t>(view.size()));
						for (int64_t i = 0; i < view.size(); ++i) {
							raw[i] = static_cast<uint32_t>(view[i]);
						}
					}
				},
				indexView);
		if (!ok) {
			return false;
		}
	}

	switch (primitive.mode) {
		case MeshPrimitive::Mode::TRIANGLE_STRIP:
			for (size_t i = 2; i < raw.size(); ++i) {
				if (i % 2 == 0) {
					out.insert(out.end(), { raw[i - 2], raw[i - 1], raw[i] });
				} else {
					out.insert(out.end(), { raw[i - 1], raw[i - 2], raw[i] });
				}
			}
			break;
		case MeshPrimitive::Mode::TRIANGLE_FAN:
			for (size_t i = 2; i < raw.size(); ++i) {
				out.insert(out.end(), { raw[0], raw[i - 1], raw[i] });
			}
			break;
		case MeshPrimitive::Mode::LINE_LOOP:
			for (size_t i = 0; i + 1 < raw.size(); ++i) {
				out.insert(out.end(), { raw[i], raw[i + 1] });
			}
			if (raw.size() > 2) {
				out.insert(out.end(), { raw.back(), raw.front() });
			}
			break;
		case MeshPrimitive::Mode::LINE_STRIP:
			for (size_t i = 0; i + 1 < raw.size(); ++i) {
				out.insert(out.end(), { raw[i], raw[i + 1] });
			}
			break;
		case MeshPrimitive::Mode::TRIANGLES:
			out = std::move(raw);
			out.resize(out.size() - out.size() % 3);
			break;
		case MeshPrimitive::Mode::LINES:
			out = std::move(raw);
			out.resize(out.size() - out.size() % 2);
			break;
		default: // POINTS
			out = std::move(raw);
			break;
	}
	for (uint32_t idx : out) {
		if (static_cast<int64_t>(idx) >= vertexCount) {
			return false;
		}
	}
	return true;
}

Mesh::PrimitiveType godot_primitive_type(int32_t mode) {
	switch (mode) {
		case MeshPrimitive::Mode::POINTS:
			return Mesh::PRIMITIVE_POINTS;
		case MeshPrimitive::Mode::LINES:
		case MeshPrimitive::Mode::LINE_LOOP:
		case MeshPrimitive::Mode::LINE_STRIP:
			return Mesh::PRIMITIVE_LINES;
		default:
			return Mesh::PRIMITIVE_TRIANGLES;
	}
}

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

/// Converts a decoded glTF image into a Godot Image with mipmaps (CPU only).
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

int32_t image_index_for_texture(const Model& model, int32_t textureIndex, bool* repeat) {
	const CesiumGltf::Texture* texture = Model::getSafe(&model.textures, textureIndex);
	if (texture == nullptr) {
		return -1;
	}
	if (repeat != nullptr) {
		const Sampler* sampler = Model::getSafe(&model.samplers, texture->sampler);
		*repeat = sampler == nullptr || sampler->wrapS != Sampler::WrapS::CLAMP_TO_EDGE ||
				sampler->wrapT != Sampler::WrapT::CLAMP_TO_EDGE;
	}
	const CesiumGltf::Image* image = Model::getSafe(&model.images, texture->source);
	if (image == nullptr || image->pAsset == nullptr) {
		return -1;
	}
	return texture->source;
}

/// The numbers of an array in a material's extras; empty unless there are `count` of them.
std::vector<float> extras_numbers(const CesiumGltf::Material& material, const char* key, size_t count) {
	std::vector<float> out;
	auto it = material.extras.find(key);
	if (it == material.extras.end() || !it->second.isArray() || it->second.getArray().size() != count) {
		return out;
	}
	for (const CesiumUtility::JsonValue& value : it->second.getArray()) {
		if (!value.isNumber()) {
			return {};
		}
		out.push_back(static_cast<float>(value.getSafeNumberOrDefault<double>(0.0)));
	}
	return out;
}

/// extras.light_group, light_beam, light_below, light_flash and light_hours (see TileMaterialData).
void extract_light_behaviour(const CesiumGltf::Material& material, TileMaterialData& result) {
	auto groupIt = material.extras.find("light_group");
	if (groupIt != material.extras.end() && groupIt->second.isString()) {
		result.lightGroup = groupIt->second.getString();
	}
	if (const std::vector<float> beam = extras_numbers(material, "light_beam", 2); !beam.empty()) {
		result.lightBeam = Vector2(CLAMP(beam[0], 0.1f, 180.0f), CLAMP(beam[1], 0.1f, 180.0f));
	}
	if (const std::vector<float> below = extras_numbers(material, "light_below", 3); !below.empty()) {
		result.lightTwoColours = true;
		result.lightBelow = Color(below[0], below[1], below[2]).linear_to_srgb();
	}
	if (const std::vector<float> flash = extras_numbers(material, "light_flash", 3); !flash.empty() && flash[0] > 0.0f) {
		result.lightFlash = Vector3(flash[0], CLAMP(flash[1], 0.0f, flash[0]), flash[2]);
	}
	auto intensityIt = material.extras.find("light_intensity");
	if (intensityIt != material.extras.end() && intensityIt->second.isNumber()) {
		result.lightIntensity = MAX(static_cast<float>(intensityIt->second.getSafeNumberOrDefault<double>(1.0)), 0.0f);
	}
	auto hoursIt = material.extras.find("light_hours");
	if (hoursIt != material.extras.end() && hoursIt->second.isString()) {
		const std::string hours = hoursIt->second.getString();
		result.lightHours = hours == "night" ? 1 : hours == "day" ? 2 : 0;
	}
}

TileMaterialData extract_material(const Model& model, const CesiumGltf::Material& material, std::vector<bool>& usedImages) {
	TileMaterialData result;
	auto useImage = [&](int32_t imageIndex) {
		if (imageIndex >= 0 && imageIndex < static_cast<int32_t>(usedImages.size())) {
			usedImages[imageIndex] = true;
		}
		return imageIndex;
	};
	if (material.pbrMetallicRoughness.has_value()) {
		const MaterialPBRMetallicRoughness& pbr = *material.pbrMetallicRoughness;
		if (pbr.baseColorFactor.size() >= 4) {
			// glTF factors are linear, StandardMaterial3D albedo is sRGB
			Color linear(pbr.baseColorFactor[0], pbr.baseColorFactor[1], pbr.baseColorFactor[2], pbr.baseColorFactor[3]);
			result.albedo = linear.linear_to_srgb();
			result.albedo.a = linear.a;
		}
		result.metallic = static_cast<float>(pbr.metallicFactor);
		result.roughness = static_cast<float>(pbr.roughnessFactor);
		if (pbr.baseColorTexture.has_value()) {
			result.baseColorImage = useImage(image_index_for_texture(model, pbr.baseColorTexture->index, &result.baseColorRepeat));
		}
		if (pbr.metallicRoughnessTexture.has_value()) {
			result.ormImage = useImage(image_index_for_texture(model, pbr.metallicRoughnessTexture->index, nullptr));
		}
	}
	// The other textures are sampled with the base colour's UVs (TEXCOORD_0) and wrap mode
	if (material.normalTexture.has_value() && material.normalTexture->texCoord == 0) {
		result.normalImage = useImage(image_index_for_texture(model, material.normalTexture->index, nullptr));
		result.normalScale = static_cast<float>(material.normalTexture->scale);
	}
	if (material.occlusionTexture.has_value() && material.occlusionTexture->texCoord == 0) {
		result.occlusionImage = useImage(image_index_for_texture(model, material.occlusionTexture->index, nullptr));
		result.occlusionStrength = static_cast<float>(material.occlusionTexture->strength);
	}
	if (material.emissiveFactor.size() >= 3) {
		result.emissive = Color(material.emissiveFactor[0], material.emissiveFactor[1], material.emissiveFactor[2]).linear_to_srgb();
	}
	if (material.emissiveTexture.has_value()) {
		result.emissiveImage = useImage(image_index_for_texture(model, material.emissiveTexture->index, nullptr));
	}
	result.unlit = material.hasExtension<ExtensionKhrMaterialsUnlit>();
	// No typed class in cesium-native: read as a generic extension
	if (const CesiumUtility::JsonValue* strength = material.getGenericExtension("KHR_materials_emissive_strength")) {
		if (const CesiumUtility::JsonValue* value = strength->getValuePtrForKey("emissiveStrength")) {
			result.emissiveStrength = static_cast<float>(value->getSafeNumberOrDefault<double>(1.0));
		}
	}
	if (material.alphaMode == CesiumGltf::Material::AlphaMode::MASK) {
		result.alphaMode = 1;
	} else if (material.alphaMode == CesiumGltf::Material::AlphaMode::BLEND) {
		result.alphaMode = 2;
	}
	result.alphaCutoff = static_cast<float>(material.alphaCutoff);
	result.doubleSided = material.doubleSided;
	result.plant = TilePlants::kind_of(material.name);
	auto waterIt = material.extras.find("water");
	result.water = waterIt != material.extras.end() && waterIt->second.isBool() && waterIt->second.getBool();
	auto rayOnlyIt = material.extras.find("ray_only");
	result.rayOnly = rayOnlyIt != material.extras.end() && rayOnlyIt->second.isBool() && rayOnlyIt->second.getBool();
	auto shadowIt = material.extras.find("cast_shadows");
	result.castShadows = shadowIt != material.extras.end() && shadowIt->second.isBool() ? shadowIt->second.getBool() : !result.water;
	auto standInIt = material.extras.find("shadow_stand_in");
	if (standInIt != material.extras.end() && standInIt->second.isBool() && standInIt->second.getBool()) {
		result.castShadows = false;
	}
	auto shadowOnlyIt = material.extras.find("shadow_only");
	if (shadowOnlyIt != material.extras.end() && shadowOnlyIt->second.isBool() && shadowOnlyIt->second.getBool()) {
		// Fully transparent in the file, so that other viewers show nothing. Here its picture cuts out the shadow
		result.shadowOnly = true;
		result.castShadows = true;
		result.alphaMode = result.baseColorImage >= 0 ? 1 : 0;
		result.alphaCutoff = 0.5f;
		result.albedo.a = 1.0f;
	}
	auto lightIt = material.extras.find("light");
	result.light = lightIt != material.extras.end() && lightIt->second.isBool() && lightIt->second.getBool();
	extract_light_behaviour(material, result);
	auto litIt = material.extras.find("lit_share");
	if (litIt != material.extras.end() && litIt->second.isNumber()) {
		result.litShare = static_cast<float>(litIt->second.getSafeNumberOrDefault<double>(-1.0));
	}
	// "surface_material"; tilesets written before the tiler's rename call it "spain_material"
	for (const char* key : {"surface_material", "spain_material"}) {
		auto surfaceIt = material.extras.find(key);
		if (surfaceIt != material.extras.end() && surfaceIt->second.isString()) {
			result.surfaceMaterial = surfaceIt->second.getString();
			break;
		}
	}
	auto classIt = material.extras.find("landcover_class_texture");
	if (classIt != material.extras.end() && classIt->second.isNumber()) {
		result.classImage = useImage(image_index_for_texture(model, classIt->second.getSafeNumberOrDefault<int32_t>(-1), nullptr));
	}
	return result;
}

Ref<StandardMaterial3D> create_material(const TileMaterialData& data, bool useVertexColors, bool useNormalMap, const std::vector<Ref<ImageTexture>>& textures) {
	Ref<StandardMaterial3D> material;
	material.instantiate();
	material->set_albedo(data.albedo);
	material->set_metallic(data.metallic);
	material->set_roughness(data.roughness);
	material->set_cull_mode(data.doubleSided ? BaseMaterial3D::CULL_DISABLED : BaseMaterial3D::CULL_BACK);
	material->set_shading_mode(data.unlit ? BaseMaterial3D::SHADING_MODE_UNSHADED : BaseMaterial3D::SHADING_MODE_PER_PIXEL);
	material->set_texture_filter(BaseMaterial3D::TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC);
	material->set_flag(BaseMaterial3D::FLAG_USE_TEXTURE_REPEAT, data.baseColorRepeat);
	auto textureAt = [&](int32_t index) -> Ref<ImageTexture> {
		return index >= 0 && index < static_cast<int32_t>(textures.size()) ? textures[index] : Ref<ImageTexture>();
	};
	Ref<ImageTexture> albedoTexture = textureAt(data.baseColorImage);
	if (albedoTexture.is_valid()) {
		material->set_texture(BaseMaterial3D::TEXTURE_ALBEDO, albedoTexture);
	}
	Ref<ImageTexture> ormTexture = textureAt(data.ormImage);
	if (ormTexture.is_valid()) {
		material->set_texture(BaseMaterial3D::TEXTURE_ROUGHNESS, ormTexture);
		material->set_roughness_texture_channel(BaseMaterial3D::TEXTURE_CHANNEL_GREEN);
		if (data.metallic > 0.0f) {
			material->set_texture(BaseMaterial3D::TEXTURE_METALLIC, ormTexture);
			material->set_metallic_texture_channel(BaseMaterial3D::TEXTURE_CHANNEL_BLUE);
		}
	}
	Ref<ImageTexture> occlusionTexture = textureAt(data.occlusionImage);
	if (occlusionTexture.is_valid() && data.occlusionStrength > 0.0f) {
		material->set_feature(BaseMaterial3D::FEATURE_AMBIENT_OCCLUSION, true);
		material->set_texture(BaseMaterial3D::TEXTURE_AMBIENT_OCCLUSION, occlusionTexture);
		material->set_ao_texture_channel(BaseMaterial3D::TEXTURE_CHANNEL_RED);
	}
	Ref<ImageTexture> normalTexture = textureAt(data.normalImage);
	if (useNormalMap && normalTexture.is_valid()) {
		material->set_feature(BaseMaterial3D::FEATURE_NORMAL_MAPPING, true);
		material->set_texture(BaseMaterial3D::TEXTURE_NORMAL, normalTexture);
		material->set_normal_scale(data.normalScale);
	}
	Ref<ImageTexture> emissiveTexture = textureAt(data.emissiveImage);
	if (data.emissive != Color(0, 0, 0, 1) || emissiveTexture.is_valid()) {
		material->set_feature(BaseMaterial3D::FEATURE_EMISSION, true);
		material->set_emission(data.emissive);
		material->set_emission_energy_multiplier(data.emissiveStrength);
		if (emissiveTexture.is_valid()) {
			// glTF: factor x texture. Godot adds them by default, which turns every lit picture nearly white
			material->set_emission_operator(BaseMaterial3D::EMISSION_OP_MULTIPLY);
			material->set_texture(BaseMaterial3D::TEXTURE_EMISSION, emissiveTexture);
		}
	}
	switch (data.alphaMode) {
		case 1:
			material->set_transparency(BaseMaterial3D::TRANSPARENCY_ALPHA_SCISSOR);
			material->set_alpha_scissor_threshold(data.alphaCutoff);
			if (data.surfaceMaterial == "vegetation") {
				// Leaves let part of the light through: a crown against the sun glows instead of turning black
				material->set_feature(BaseMaterial3D::FEATURE_BACKLIGHT, true);
				material->set_backlight(Color(0.30f, 0.36f, 0.14f));
				// Their normals point out of the crown, not off the leaf: the usual shine would be a pale edge all over
				material->set_specular(0.1f);
			}
			break;
		case 2:
			material->set_transparency(BaseMaterial3D::TRANSPARENCY_ALPHA);
			break;
		default:
			material->set_transparency(BaseMaterial3D::TRANSPARENCY_DISABLED);
			break;
	}
	if (useVertexColors) {
		material->set_flag(BaseMaterial3D::FLAG_ALBEDO_FROM_VERTEX_COLOR, true);
	}
	return material;
}

// Reads COLOR_0 (VEC3/VEC4; FLOAT, or normalized UNSIGNED_BYTE / UNSIGNED_SHORT)
// into linear colors. Leaves `out` empty if the accessor is unsupported or invalid.
template <typename T>
bool read_colors_as(const Model& model, const Accessor& accessor, int64_t vertexCount, double scale, std::vector<Color>& out) {
	if (accessor.type == Accessor::Type::VEC4) {
		AccessorView<AccessorTypes::VEC4<T>> view(model, accessor);
		if (view.status() != AccessorViewStatus::Valid || view.size() != vertexCount) {
			return false;
		}
		out.resize(vertexCount);
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& c = view[i].value;
			out[i] = Color(c[0] * scale, c[1] * scale, c[2] * scale, c[3] * scale);
		}
		return true;
	}
	if (accessor.type == Accessor::Type::VEC3) {
		AccessorView<AccessorTypes::VEC3<T>> view(model, accessor);
		if (view.status() != AccessorViewStatus::Valid || view.size() != vertexCount) {
			return false;
		}
		out.resize(vertexCount);
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& c = view[i].value;
			out[i] = Color(c[0] * scale, c[1] * scale, c[2] * scale, 1.0);
		}
		return true;
	}
	return false;
}

void read_vertex_colors(const Model& model, const Accessor& accessor, int64_t vertexCount, std::vector<Color>& out) {
	switch (accessor.componentType) {
		case Accessor::ComponentType::FLOAT:
			read_colors_as<float>(model, accessor, vertexCount, 1.0, out);
			break;
		case Accessor::ComponentType::UNSIGNED_BYTE:
			read_colors_as<uint8_t>(model, accessor, vertexCount, 1.0 / 255.0, out);
			break;
		case Accessor::ComponentType::UNSIGNED_SHORT:
			read_colors_as<uint16_t>(model, accessor, vertexCount, 1.0 / 65535.0, out);
			break;
		default:
			break;
	}
}

struct PrimitiveInstance {
	const MeshPrimitive* primitive;
	glm::dmat4 transform; // glTF local -> ECEF
	int32_t feature = -1; // of the instance (-1: the vertices' own)
};

/// The features of a glTF: the rows of its property tables, and which of them are left out.
struct FeatureTables {
	std::vector<int32_t> firstRow; // per property table: its first row in `rows`
	std::vector<int64_t> count; // per property table
	std::shared_ptr<TileFeatures> rows;
	std::vector<bool> hidden; // per row; empty = nothing is hidden

	bool any() const { return rows != nullptr; }
	bool is_hidden(int32_t row) const { return row >= 0 && static_cast<size_t>(row) < hidden.size() && hidden[row]; }
	/// The row of a feature id of a table, or -1.
	int32_t row(int32_t table, double id) const {
		if (table < 0 || static_cast<size_t>(table) >= firstRow.size() || !(id >= 0.0) || id >= static_cast<double>(count[table])) {
			return -1;
		}
		return firstRow[table] + static_cast<int32_t>(id + 0.5);
	}
};

std::string feature_value(const Dictionary& row, const String& property) {
	return row.has(property) ? std::string(String(row[property]).utf8().get_data()) : std::string();
}

FeatureTables read_features(const Model& model, const HiddenFeatures* hidden) {
	FeatureTables result;
	const auto* metadata = model.getExtension<CesiumGltf::ExtensionModelExtStructuralMetadata>();
	if (metadata == nullptr || metadata->propertyTables.empty()) {
		return result;
	}
	result.rows = std::make_shared<TileFeatures>();
	for (const CesiumGltf::PropertyTable& table : metadata->propertyTables) {
		const int32_t first = static_cast<int32_t>(result.rows->size());
		result.firstRow.push_back(first);
		CesiumGltf::PropertyTableView view(model, table);
		const int64_t count = view.status() == CesiumGltf::PropertyTableViewStatus::Valid ? view.size() : 0;
		result.count.push_back(count);
		if (count <= 0) {
			continue;
		}
		result.rows->resize(first + static_cast<size_t>(count));
		view.forEachProperty([&](const std::string& id, auto property) {
			using Value = typename std::decay_t<decltype(property.get(0))>::value_type;
			const String name = String::utf8(id.c_str());
			if constexpr (CesiumGltf::IsMetadataString<Value>::value || CesiumGltf::IsMetadataScalar<Value>::value || CesiumGltf::IsMetadataBoolean<Value>::value) {
				if (property.status() != CesiumGltf::PropertyTablePropertyViewStatus::Valid) {
					return;
				}
				for (int64_t i = 0; i < count && i < property.size(); ++i) {
					const auto value = property.get(i);
					if (!value) {
						continue; // the property's "no data"
					}
					Dictionary& row = (*result.rows)[first + static_cast<size_t>(i)];
					if constexpr (CesiumGltf::IsMetadataString<Value>::value) {
						row[name] = String::utf8(value->data(), static_cast<int64_t>(value->size()));
					} else if constexpr (CesiumGltf::IsMetadataBoolean<Value>::value) {
						row[name] = static_cast<bool>(*value);
					} else if constexpr (std::is_floating_point_v<Value>) {
						row[name] = static_cast<double>(*value);
					} else {
						row[name] = static_cast<int64_t>(*value);
					}
				}
			}
		});
	}
	if (hidden != nullptr && !hidden->values.empty()) {
		const String property = String::utf8(hidden->property.c_str());
		result.hidden.resize(result.rows->size());
		for (size_t i = 0; i < result.rows->size(); ++i) {
			result.hidden[i] = hidden->values.count(feature_value((*result.rows)[i], property)) != 0;
		}
	}
	return result;
}

/// The numbers of a SCALAR accessor (feature ids), or empty.
std::vector<double> read_scalars(const Model& model, const Accessor* accessor) {
	std::vector<double> out;
	if (accessor == nullptr || accessor->type != Accessor::Type::SCALAR) {
		return out;
	}
	CesiumGltf::createAccessorView(model, *accessor, [&](const auto& view) {
		using Element = std::decay_t<decltype(view[0])>;
		if constexpr (std::is_same_v<Element, AccessorTypes::SCALAR<float>> || std::is_same_v<Element, AccessorTypes::SCALAR<uint8_t>> ||
				std::is_same_v<Element, AccessorTypes::SCALAR<uint16_t>> || std::is_same_v<Element, AccessorTypes::SCALAR<uint32_t>>) {
			if (view.status() != AccessorViewStatus::Valid) {
				return;
			}
			out.resize(static_cast<size_t>(view.size()));
			for (int64_t i = 0; i < view.size(); ++i) {
				out[i] = static_cast<double>(view[i].value[0]);
			}
		}
	});
	return out;
}

/// The feature row of each vertex of a primitive, or empty when it has none.
std::vector<int32_t> primitive_features(const Model& model, const MeshPrimitive& primitive, const FeatureTables& tables, int64_t vertexCount) {
	std::vector<int32_t> out;
	const auto* ext = tables.any() ? primitive.getExtension<CesiumGltf::ExtensionExtMeshFeatures>() : nullptr;
	if (ext == nullptr) {
		return out;
	}
	for (const CesiumGltf::FeatureId& set : ext->featureIds) {
		if (set.propertyTable < 0) {
			continue;
		}
		std::vector<double> ids;
		if (set.attribute.has_value()) {
			auto it = primitive.attributes.find("_FEATURE_ID_" + std::to_string(*set.attribute));
			ids = it == primitive.attributes.end() ? ids : read_scalars(model, Model::getSafe(&model.accessors, it->second));
			if (static_cast<int64_t>(ids.size()) != vertexCount) {
				continue;
			}
		} else if (set.texture.has_value()) {
			continue; // ids in textures are not read
		}
		out.resize(static_cast<size_t>(vertexCount));
		for (int64_t i = 0; i < vertexCount; ++i) {
			const double id = ids.empty() ? static_cast<double>(i) : ids[i]; // neither: the vertex's number
			out[i] = set.nullFeatureId.has_value() && id == static_cast<double>(*set.nullFeatureId) ? -1 : tables.row(set.propertyTable, id);
		}
		break;
	}
	return out;
}

/// The feature row of each instance of a node with EXT_mesh_gpu_instancing, or empty when they have none.
std::vector<int32_t> instance_features(const Model& model, const CesiumGltf::Node& node, const FeatureTables& tables, size_t count) {
	std::vector<int32_t> out;
	const auto* ext = tables.any() ? node.getExtension<CesiumGltf::ExtensionExtInstanceFeatures>() : nullptr;
	const auto* instancing = node.getExtension<ExtensionExtMeshGpuInstancing>();
	if (ext == nullptr || instancing == nullptr) {
		return out;
	}
	for (const CesiumGltf::ExtensionExtInstanceFeaturesFeatureId& set : ext->featureIds) {
		if (!set.propertyTable.has_value()) {
			continue;
		}
		const int32_t table = static_cast<int32_t>(*set.propertyTable);
		std::vector<double> ids;
		if (set.attribute.has_value()) {
			auto it = instancing->attributes.find("_FEATURE_ID_" + std::to_string(*set.attribute));
			ids = it == instancing->attributes.end() ? ids : read_scalars(model, Model::getSafe(&model.accessors, it->second));
			if (ids.size() < count) {
				continue;
			}
		}
		out.resize(count);
		for (size_t i = 0; i < count; ++i) {
			const double id = ids.empty() ? static_cast<double>(i) : ids[i];
			out[i] = set.nullFeatureId.has_value() && id == static_cast<double>(*set.nullFeatureId) ? -1 : tables.row(table, id);
		}
		break;
	}
	return out;
}

/// Bakes one glTF primitive, transformed by `local`, into the matching surface of
/// `surfaces` (same material and vertex layout), creating it if needed. Hidden features (FeatureTables) are left out.
/// `feature` is the feature of the whole primitive (an instance), -1 = its vertices' own.
void bake_primitive(const Model& model, const MeshPrimitive& primitive, const glm::dmat4& local, std::vector<TileSurfaceData>& surfaces, std::vector<uint32_t>& indices, const FeatureTables& tables, int32_t feature = -1) {
	PositionAccessorType positions = getPositionAccessorView(model, primitive);
	if (positions.status() != AccessorViewStatus::Valid || positions.size() == 0) {
		return;
	}
	const int64_t sourceCount = positions.size();
	if (!read_indices(model, primitive, sourceCount, indices) || indices.empty()) {
		return;
	}
	std::vector<int32_t> features = feature >= 0 ? std::vector<int32_t>(sourceCount, feature) : primitive_features(model, primitive, tables, sourceCount);
	// Without the hidden features: their triangles go, and the vertices only they used
	std::vector<uint32_t> kept; // the vertices that stay; empty = all of them
	if (std::any_of(features.begin(), features.end(), [&](int32_t f) { return tables.is_hidden(f); })) {
		const size_t corners = godot_primitive_type(primitive.mode) == Mesh::PRIMITIVE_TRIANGLES ? 3 : (godot_primitive_type(primitive.mode) == Mesh::PRIMITIVE_LINES ? 2 : 1);
		std::vector<uint32_t> number(static_cast<size_t>(sourceCount), UINT32_MAX);
		size_t out = 0;
		for (size_t i = 0; i + corners <= indices.size(); i += corners) {
			if (tables.is_hidden(features[indices[i]])) {
				continue;
			}
			for (size_t c = 0; c < corners; ++c) {
				uint32_t& n = number[indices[i + c]];
				if (n == UINT32_MAX) {
					n = static_cast<uint32_t>(kept.size());
					kept.push_back(indices[i + c]);
				}
				indices[out++] = n;
			}
		}
		indices.resize(out);
		if (kept.empty()) {
			return;
		}
	}
	const int64_t vertexCount = kept.empty() ? sourceCount : static_cast<int64_t>(kept.size());
	auto from = [&](int64_t i) { return kept.empty() ? i : static_cast<int64_t>(kept[i]); };

	NormalAccessorType normals = getNormalAccessorView(model, primitive);
	const bool hasNormals = normals.status() == AccessorViewStatus::Valid && normals.size() == sourceCount;
	TexCoordAccessorType uv0 = getTexCoordAccessorView(model, primitive, 0);
	const bool hasUv0 = std::visit(CountFromAccessor{}, uv0) == sourceCount &&
			std::visit(StatusFromAccessor{}, uv0) == AccessorViewStatus::Valid;
	TexCoordAccessorType uv1 = getTexCoordAccessorView(model, primitive, 1);
	const bool hasUv1 = std::visit(CountFromAccessor{}, uv1) == sourceCount &&
			std::visit(StatusFromAccessor{}, uv1) == AccessorViewStatus::Valid;
	// COLOR_0 is linear in glTF. Godot treats vertex colors as linear too
	// (unless FLAG_SRGB_VERTEX_COLOR is set), so pass them through unchanged.
	std::vector<Color> colors;
	auto colorIt = primitive.attributes.find("COLOR_0");
	if (colorIt != primitive.attributes.end()) {
		const Accessor* accessor = Model::getSafe(&model.accessors, colorIt->second);
		if (accessor != nullptr) {
			read_vertex_colors(model, *accessor, sourceCount, colors);
		}
	}
	const bool hasColors = !colors.empty();
	std::optional<AccessorView<AccessorTypes::VEC4<float>>> tangents;
	auto tangentIt = primitive.attributes.find("TANGENT");
	if (hasNormals && tangentIt != primitive.attributes.end()) {
		if (const Accessor* accessor = Model::getSafe(&model.accessors, tangentIt->second)) {
			tangents.emplace(model, *accessor);
			if (tangents->status() != AccessorViewStatus::Valid || tangents->size() != sourceCount) {
				tangents.reset();
			}
		}
	}
	const bool hasTangents = tangents.has_value();

	const Mesh::PrimitiveType primitiveType = godot_primitive_type(primitive.mode);
	const int32_t materialIndex = primitive.material >= 0 && primitive.material < static_cast<int32_t>(model.materials.size()) ? primitive.material : -1;

	// Merge into an existing surface with the same material and layout
	TileSurfaceData* surface = nullptr;
	for (TileSurfaceData& s : surfaces) {
		if (s.materialIndex == materialIndex && s.primitiveType == primitiveType && s.hasNormals == hasNormals &&
				s.hasUv0 == hasUv0 && s.hasUv1 == hasUv1 && s.hasColors == hasColors && s.hasTangents == hasTangents) {
			surface = &s;
			break;
		}
	}
	if (surface == nullptr) {
		TileSurfaceData& s = surfaces.emplace_back();
		s.primitiveType = primitiveType;
		s.materialIndex = materialIndex;
		s.hasNormals = hasNormals;
		s.hasUv0 = hasUv0;
		s.hasUv1 = hasUv1;
		s.hasColors = hasColors;
		s.hasTangents = hasTangents;
		surface = &s;
	}

	const glm::dmat3 linear(local);
	const glm::dmat3 normalMatrix = glm::transpose(glm::inverse(linear));
	const bool mirrored = glm::determinant(linear) < 0.0;

	const int64_t baseVertex = surface->vertices.size();
	surface->vertices.resize(baseVertex + vertexCount);
	Vector3* outVertices = surface->vertices.ptrw() + baseVertex;
	for (int64_t i = 0; i < vertexCount; ++i) {
		const auto& v = positions[from(i)].value;
		const glm::dvec3 pos(local * glm::dvec4(v[0], v[1], v[2], 1.0));
		outVertices[i] = Vector3(pos.x, pos.y, pos.z);
	}
	if (hasNormals) {
		surface->normals.resize(baseVertex + vertexCount);
		Vector3* outNormals = surface->normals.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& n = normals[from(i)].value;
			glm::dvec3 normal = normalMatrix * glm::dvec3(n[0], n[1], n[2]);
			const double len = glm::length(normal);
			normal = len > 0.0 ? normal / len : glm::dvec3(0.0, 0.0, 1.0);
			outNormals[i] = Vector3(normal.x, normal.y, normal.z);
		}
	}
	if (hasTangents) {
		surface->tangents.resize((baseVertex + vertexCount) * 4);
		float* outTangents = surface->tangents.ptrw() + baseVertex * 4;
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& t = (*tangents)[from(i)].value;
			glm::dvec3 tangent = linear * glm::dvec3(t[0], t[1], t[2]);
			const double len = glm::length(tangent);
			tangent = len > 0.0 ? tangent / len : glm::dvec3(1.0, 0.0, 0.0);
			outTangents[4 * i] = static_cast<float>(tangent.x);
			outTangents[4 * i + 1] = static_cast<float>(tangent.y);
			outTangents[4 * i + 2] = static_cast<float>(tangent.z);
			outTangents[4 * i + 3] = mirrored ? -t[3] : t[3];
		}
	}
	auto appendUvs = [&](const TexCoordAccessorType& view, PackedVector2Array& out) {
		out.resize(baseVertex + vertexCount);
		Vector2* outUvs = out.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			std::optional<glm::dvec2> uv = std::visit(TexCoordFromAccessor{ from(i) }, view);
			outUvs[i] = uv ? Vector2(uv->x, uv->y) : Vector2();
		}
	};
	if (hasUv0) {
		appendUvs(uv0, surface->uv0);
	}
	if (hasUv1) {
		appendUvs(uv1, surface->uv1);
	}
	if (hasColors) {
		surface->colors.resize(baseVertex + vertexCount);
		Color* outColors = surface->colors.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			outColors[i] = colors[from(i)];
		}
	}

	if (!features.empty()) {
		surface->features.resize(static_cast<size_t>(baseVertex), -1); // of the primitives before it, which had none
		for (int64_t i = 0; i < vertexCount; ++i) {
			surface->features.push_back(features[from(i)]);
		}
	}

	// glTF front faces are counter-clockwise, Godot's are clockwise. The
	// ECEF -> engine basis is a pure rotation, so flip the winding once
	// (unless the transform already mirrors the geometry).
	const int64_t baseIndex = surface->indices.size();
	surface->indices.resize(baseIndex + static_cast<int64_t>(indices.size()));
	int32_t* outIndices = surface->indices.ptrw() + baseIndex;
	const int32_t offset = static_cast<int32_t>(baseVertex);
	if (primitiveType == Mesh::PRIMITIVE_TRIANGLES && !mirrored) {
		for (size_t i = 0; i < indices.size(); i += 3) {
			outIndices[i] = offset + static_cast<int32_t>(indices[i]);
			outIndices[i + 1] = offset + static_cast<int32_t>(indices[i + 2]);
			outIndices[i + 2] = offset + static_cast<int32_t>(indices[i + 1]);
		}
	} else {
		for (size_t i = 0; i < indices.size(); ++i) {
			outIndices[i] = offset + static_cast<int32_t>(indices[i]);
		}
	}
}

/// Tangents for the surfaces that have a normal map but came without them. Per vertex: the area-weighted direction of
/// +u over the triangles around it, made perpendicular to the normal; w is the sign that makes cross(normal, tangent) * w
/// point towards image up (-v), the glTF (MikkTSpace) convention for normal maps.
void add_missing_tangents(const std::vector<TileMaterialData>& materials, std::vector<TileSurfaceData>& surfaces) {
	for (TileSurfaceData& surface : surfaces) {
		const bool mapped = surface.materialIndex >= 0 && surface.materialIndex < static_cast<int32_t>(materials.size()) &&
				materials[surface.materialIndex].normalImage >= 0;
		if (!mapped || surface.hasTangents || !surface.hasNormals || !surface.hasUv0 || surface.lightSprites || surface.rayOnly ||
				surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES) {
			continue;
		}
		const int64_t n = surface.vertices.size();
		const Vector3* v = surface.vertices.ptr();
		const Vector3* normals = surface.normals.ptr();
		const Vector2* uv = surface.uv0.ptr();
		const int32_t* idx = surface.indices.ptr();
		std::vector<Vector3> alongU(n), alongV(n);
		for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
			const int32_t a = idx[i], b = idx[i + 1], c = idx[i + 2];
			const Vector3 e1 = v[b] - v[a], e2 = v[c] - v[a];
			const Vector2 d1 = uv[b] - uv[a], d2 = uv[c] - uv[a];
			const double det = double(d1.x) * d2.y - double(d2.x) * d1.y;
			if (std::abs(det) < 1.0e-12) {
				continue;
			}
			// The direction of u is needed, not its scale: weighted by the triangle's area, whatever the texture density
			const real_t sign = det < 0.0 ? -1.0f : 1.0f;
			const real_t area = e1.cross(e2).length();
			const Vector3 t = ((e1 * d2.y - e2 * d1.y) * sign).normalized() * area;
			const Vector3 w = ((e2 * d1.x - e1 * d2.x) * sign).normalized() * area;
			for (int32_t k : { a, b, c }) {
				alongU[k] += t;
				alongV[k] += w;
			}
		}
		surface.tangents.resize(n * 4);
		float* out = surface.tangents.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			const Vector3& normal = normals[i];
			Vector3 t = alongU[i] - normal * normal.dot(alongU[i]);
			if (t.length_squared() < 1.0e-16f) { // no usable UVs here: any direction in the surface
				t = normal.cross(std::abs(normal.x) < 0.9f ? Vector3(1, 0, 0) : Vector3(0, 1, 0));
			}
			t.normalize();
			out[4 * i] = t.x;
			out[4 * i + 1] = t.y;
			out[4 * i + 2] = t.z;
			out[4 * i + 3] = normal.cross(t).dot(alongV[i]) > 0.0f ? -1.0f : 1.0f;
		}
		surface.hasTangents = true;
	}
}

/// Centre of a primitive's POSITION bounds in its own frame, if it has positions.
std::optional<glm::dvec3> primitive_local_center(const Model& model, const MeshPrimitive& primitive) {
	auto posIt = primitive.attributes.find("POSITION");
	if (posIt == primitive.attributes.end()) {
		return std::nullopt;
	}
	const Accessor* accessor = Model::getSafe(&model.accessors, posIt->second);
	if (accessor == nullptr) {
		return std::nullopt;
	}
	if (accessor->min.size() == 3 && accessor->max.size() == 3) {
		return glm::dvec3(
				(accessor->min[0] + accessor->max[0]) * 0.5,
				(accessor->min[1] + accessor->max[1]) * 0.5,
				(accessor->min[2] + accessor->max[2]) * 0.5);
	}
	PositionAccessorType view = getPositionAccessorView(model, primitive);
	if (view.status() != AccessorViewStatus::Valid || view.size() == 0) {
		return std::nullopt;
	}
	return glm::dvec3(view[0].value[0], view[0].value[1], view[0].value[2]);
}

// FNV-1a, for prototype keys of meshes the tileset gives no explicit key.
constexpr uint64_t FNV_OFFSET = 1469598103934665603ull;
void hash_bytes(uint64_t& hash, const void* data, size_t size) {
	const uint8_t* bytes = static_cast<const uint8_t*>(data);
	for (size_t i = 0; i < size; ++i) {
		hash = (hash ^ bytes[i]) * 1099511628211ull;
	}
}
template <typename T>
void hash_value(uint64_t& hash, const T& value) {
	hash_bytes(hash, &value, sizeof(T));
}
template <typename A>
void hash_array(uint64_t& hash, const A& array) {
	const int64_t size = array.size();
	hash_value(hash, size);
	if (size > 0) {
		hash_bytes(hash, array.ptr(), static_cast<size_t>(size) * sizeof(array.ptr()[0]));
	}
}

std::string hex(uint64_t value) {
	char buffer[17];
	snprintf(buffer, sizeof(buffer), "%016llx", static_cast<unsigned long long>(value));
	return buffer;
}

/// extras.prototype (+ extras.prototype_version) of a glTF mesh, or "".
std::string explicit_prototype_key(const CesiumGltf::Mesh& mesh) {
	auto it = mesh.extras.find("prototype");
	if (it == mesh.extras.end() || !it->second.isString()) {
		return std::string();
	}
	std::string key = "x:" + it->second.getString();
	auto versionIt = mesh.extras.find("prototype_version");
	if (versionIt != mesh.extras.end() && versionIt->second.isNumber()) {
		key += "#" + std::to_string(versionIt->second.getSafeNumberOrDefault<int64_t>(0));
	}
	return key;
}

std::string geometry_hash_key(const std::vector<TileSurfaceData>& surfaces) {
	uint64_t hash = FNV_OFFSET;
	for (const TileSurfaceData& s : surfaces) {
		hash_value(hash, static_cast<int32_t>(s.primitiveType));
		const uint8_t flags = (s.hasNormals ? 1 : 0) | (s.hasUv0 ? 2 : 0) | (s.hasUv1 ? 4 : 0) | (s.hasColors ? 8 : 0);
		hash_value(hash, flags);
		hash_array(hash, s.vertices);
		hash_array(hash, s.normals);
		if (s.hasTangents) {
			hash_array(hash, s.tangents);
		}
		hash_array(hash, s.uv0);
		hash_array(hash, s.uv1);
		hash_array(hash, s.colors);
		hash_array(hash, s.indices);
	}
	return "h:" + hex(hash);
}

AABB surfaces_aabb(const std::vector<TileSurfaceData>& surfaces) {
	AABB aabb;
	bool first = true;
	for (const TileSurfaceData& s : surfaces) {
		const Vector3* v = s.vertices.ptr();
		for (int64_t i = 0; i < s.vertices.size(); ++i) {
			if (first) {
				aabb = AABB(v[i], Vector3());
				first = false;
			} else {
				aabb.expand_to(v[i]);
			}
		}
	}
	return aabb;
}

/// The shadow shapes and the coarser levels of an instanced model.
void add_detail(PrototypeData& prototype, std::vector<TileMaterialData>& materials, const TileBuildOptions& options) {
	if (!options.shadowShapes && !options.instanceLevels) {
		return;
	}
	const auto make = [&] {
		TileDetail detail;
		if (options.shadowShapes) {
			detail.shapes = TileDetail::make_shapes(prototype.surfaces, materials);
		}
		if (options.instanceLevels) {
			detail.levels = TileDetail::make_levels(prototype.surfaces, materials);
		}
		return detail;
	};
	// Which surfaces cast shadows, and how, is not part of the model's own key
	std::string key = prototype.key + (options.shadowShapes ? "|shapes" : "") + (options.instanceLevels ? "|levels" : "");
	for (const TileSurfaceData& surface : prototype.surfaces) {
		key += "|" + std::to_string(surface.indices.size());
		if (surface.materialIndex >= 0) {
			const TileMaterialData& m = materials[surface.materialIndex];
			key += "a" + std::to_string(m.alphaMode) + (m.castShadows ? "c" : "") + (m.shadowOnly ? "o" : "") + (m.doubleSided || m.behaves() ? "d" : "") + (m.light ? "l" : "") + (surface.feet.is_empty() ? "" : "p");
		}
	}
	const std::shared_ptr<const TileDetail> detail = options.detailCache != nullptr ? options.detailCache->get(key, make) : std::make_shared<const TileDetail>(make());
	for (size_t i = 0; i < detail->levels.size() && i < prototype.surfaces.size(); ++i) {
		prototype.surfaces[i].levels = detail->levels[i];
	}
	prototype.shadowShapes = TileDetail::add_shapes(detail->shapes, prototype.surfaces, materials);
}

/// One glTF node drawn with EXT_mesh_gpu_instancing.
struct InstancedNode {
	const CesiumGltf::Mesh* mesh;
	glm::dmat4 toEcef; // node frame -> ECEF
	std::vector<glm::dmat4> instances; // in the node frame
};

/// Per-node state while walking the scene: either instanced (index into the
/// instanced nodes) or flattened (with its instances, possibly none).
struct NodeState {
	int64_t instancedIndex = -1;
	bool hidden = false; // every instance is a hidden feature
	std::vector<glm::dmat4> instances;
	std::vector<int32_t> features; // per instance, or empty
};

} // namespace

namespace {

/// Away from the Earth at a point of a tile (its vertices are relative to the anchor, in ECEF axes).
glm::dvec3 up_at(const glm::dvec3& anchorEcef, const Vector3& point) {
	return CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(anchorEcef + glm::dvec3(point.x, point.y, point.z));
}

/// TileSurfaceData::ups for the lamps that are drawn by the lamp shader.
void add_lamp_ups(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces) {
	for (TileSurfaceData& surface : surfaces) {
		if (!surface.hasNormals || surface.materialIndex < 0 || surface.materialIndex >= static_cast<int32_t>(materials.size()) ||
				!materials[surface.materialIndex].behaves()) {
			continue;
		}
		surface.ups.resize(surface.vertices.size() * 3);
		float* out = surface.ups.ptrw();
		for (int64_t i = 0; i < surface.vertices.size(); ++i) {
			const glm::dvec3 up = up_at(anchorEcef, surface.vertices[i]);
			for (int k = 0; k < 3; ++k) {
				*out++ = static_cast<float>(up[k]);
			}
		}
	}
}

/// A light sprite surface for each light material surface: the lamps are its connected triangles, with vertices at
/// the same position (within 1 cm) joined, since a lamp's faces have their own vertices for their normals.
void add_light_sprites(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces) {
	const size_t count = surfaces.size();
	for (size_t s = 0; s < count; ++s) {
		const TileSurfaceData& surface = surfaces[s];
		const bool light = surface.materialIndex >= 0 && surface.materialIndex < static_cast<int32_t>(materials.size()) &&
				materials[surface.materialIndex].light;
		if (!light || surface.lightSprites || surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES ||
				surface.vertices.is_empty() || surface.indices.is_empty()) {
			continue;
		}
		const int64_t n = surface.vertices.size();
		const Vector3* v = surface.vertices.ptr();
		const int32_t* idx = surface.indices.ptr();
		std::vector<int32_t> parent(n);
		for (int64_t i = 0; i < n; ++i) {
			parent[i] = static_cast<int32_t>(i);
		}
		auto find = [&](int32_t a) {
			while (parent[a] != a) {
				a = parent[a] = parent[parent[a]];
			}
			return a;
		};
		auto join = [&](int32_t a, int32_t b) {
			a = find(a);
			b = find(b);
			if (a != b) {
				parent[b] = a;
			}
		};
		for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
			join(idx[i], idx[i + 1]);
			join(idx[i], idx[i + 2]);
		}
		std::unordered_map<uint64_t, int32_t> at; // 1 cm cell -> a vertex there
		for (int64_t i = 0; i < n; ++i) {
			auto q = [](real_t x) { return static_cast<uint64_t>(static_cast<int64_t>(std::llround(x * 100.0)) & 0x1FFFFF); };
			const uint64_t key = q(v[i].x) | (q(v[i].y) << 21) | (q(v[i].z) << 42);
			auto [it, added] = at.emplace(key, static_cast<int32_t>(i));
			if (!added) {
				join(it->second, static_cast<int32_t>(i));
			}
		}
		std::unordered_map<int32_t, AABB> lamps; // root -> bounds
		std::unordered_map<int32_t, Vector3> axes; // root -> sum of the normals: the way a lens faces
		std::vector<int32_t> order;
		for (int64_t i = 0; i < n; ++i) {
			const int32_t r = find(static_cast<int32_t>(i));
			auto it = lamps.find(r);
			if (it == lamps.end()) {
				lamps.emplace(r, AABB(v[i], Vector3()));
				order.push_back(r);
			} else {
				it->second.expand_to(v[i]);
			}
			if (surface.hasNormals) {
				axes[r] += surface.normals[i];
			}
		}
		TileSurfaceData sprites;
		sprites.materialIndex = surface.materialIndex;
		sprites.lightSprites = true;
		sprites.hasNormals = true;
		sprites.hasUv0 = true;
		sprites.hasUv1 = true;
		const int64_t lampCount = static_cast<int64_t>(order.size());
		sprites.vertices.resize(lampCount * 4);
		sprites.normals.resize(lampCount * 4);
		sprites.uv0.resize(lampCount * 4);
		sprites.uv1.resize(lampCount * 4);
		sprites.indices.resize(lampCount * 6);
		sprites.ups.resize(lampCount * 4 * 3);
		static const Vector2 corners[4] = { Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1) };
		for (int64_t l = 0; l < lampCount; ++l) {
			const AABB& box = lamps[order[l]];
			const Vector3 centre = box.get_center();
			const glm::dvec3 up = up_at(anchorEcef, centre);
			const Vector3 axis = axes[order[l]];
			const Vector3 normal = axis.length() > 1e-3f ? axis.normalized() : Vector3(up.x, up.y, up.z);
			const real_t radius = MAX(box.size.x, MAX(box.size.y, box.size.z)) * 0.5f;
			for (int c = 0; c < 4; ++c) {
				sprites.vertices.set(l * 4 + c, centre);
				sprites.normals.set(l * 4 + c, normal);
				sprites.uv0.set(l * 4 + c, corners[c]);
				sprites.uv1.set(l * 4 + c, Vector2(radius, 0));
				for (int k = 0; k < 3; ++k) {
					sprites.ups.set((l * 4 + c) * 3 + k, static_cast<float>(up[k]));
				}
			}
			const int32_t b = static_cast<int32_t>(l * 4);
			const int32_t quad[6] = { b, b + 1, b + 2, b, b + 2, b + 3 };
			for (int k = 0; k < 6; ++k) {
				sprites.indices.set(l * 6 + k, quad[k]);
			}
		}
		surfaces.push_back(std::move(sprites));
	}
}

} // namespace

std::unique_ptr<TileBuildData> CesiumGDModelLoader::build_tile_data(const CesiumGltf::Model& model, const glm::dmat4& tileTransform, const TileBuildOptions& options) {
	auto data = std::make_unique<TileBuildData>();

	// ECEF <- tile <- RTC center <- glTF up axis (Y-up -> Z-up) <- node hierarchy
	glm::dmat4 rootTransform = CesiumGltfContent::GltfUtilities::applyRtcCenter(model, tileTransform);
	rootTransform = CesiumGltfContent::GltfUtilities::applyGltfUpAxisTransform(model, rootTransform);

	const FeatureTables tables = read_features(model, options.hidden.get());
	data->features = tables.rows;
	data->hidden = options.hidden;

	std::vector<PrimitiveInstance> primitives; // flattened
	std::vector<InstancedNode> instancedNodes;
	std::unordered_map<const CesiumGltf::Node*, NodeState> nodes;
	model.forEachPrimitiveInScene(-1, [&](const Model& gltf, const CesiumGltf::Node& node, const CesiumGltf::Mesh& mesh, const MeshPrimitive& primitive, const glm::dmat4& nodeTransform) {
		const glm::dmat4 toEcef = rootTransform * nodeTransform;
		auto it = nodes.find(&node);
		if (it == nodes.end()) {
			NodeState state;
			state.instances = read_gpu_instances(gltf, node);
			state.features = instance_features(gltf, node, tables, state.instances.size());
			if (!state.features.empty()) {
				size_t out = 0;
				for (size_t i = 0; i < state.instances.size(); ++i) {
					if (!tables.is_hidden(state.features[i])) {
						state.instances[out] = state.instances[i];
						state.features[out++] = state.features[i];
					}
				}
				state.hidden = out == 0;
				state.instances.resize(out);
				state.features.resize(out);
			}
			bool mirrored = false;
			for (const glm::dmat4& instance : state.instances) {
				mirrored = mirrored || glm::determinant(glm::dmat3(toEcef * instance)) < 0.0;
			}
			// A prototype is baked once with the winding flipped for non-mirrored
			// instances, so nodes with a negative-scale instance are flattened.
			if (options.instancing && !state.instances.empty() && !mirrored) {
				state.instancedIndex = static_cast<int64_t>(instancedNodes.size());
				instancedNodes.push_back({ &mesh, toEcef, std::move(state.instances) });
				state.instances.clear();
			}
			it = nodes.emplace(&node, std::move(state)).first;
		}
		const NodeState& state = it->second;
		if (state.instancedIndex >= 0 || state.hidden) {
			return; // the prototype is baked from the whole mesh below
		}
		if (state.instances.empty()) {
			primitives.push_back({ &primitive, toEcef });
			return;
		}
		for (size_t i = 0; i < state.instances.size(); ++i) {
			primitives.push_back({ &primitive, toEcef * state.instances[i], state.features.empty() ? -1 : state.features[i] });
		}
	});
	if (primitives.empty() && instancedNodes.empty()) {
		return data;
	}

	// Anchor: average of the primitive (and instance) centers, so float offsets stay small
	glm::dvec3 anchorSum(0.0);
	int64_t anchorCount = 0;
	for (const PrimitiveInstance& p : primitives) {
		if (std::optional<glm::dvec3> center = primitive_local_center(model, *p.primitive)) {
			anchorSum += glm::dvec3(p.transform * glm::dvec4(*center, 1.0));
			anchorCount++;
		}
	}
	for (const InstancedNode& n : instancedNodes) {
		for (const MeshPrimitive& primitive : n.mesh->primitives) {
			std::optional<glm::dvec3> center = primitive_local_center(model, primitive);
			if (!center) {
				continue;
			}
			for (const glm::dmat4& instance : n.instances) {
				anchorSum += glm::dvec3(n.toEcef * instance * glm::dvec4(*center, 1.0));
				anchorCount++;
			}
		}
	}
	if (anchorCount == 0) {
		return data;
	}
	data->anchorEcef = anchorSum / static_cast<double>(anchorCount);
	const glm::dmat4 toAnchor = glm::translate(glm::dmat4(1.0), -data->anchorEcef);

	// Materials and the images they use. An image that already has a shared
	// texture is not converted again (the main thread reuses the texture).
	std::vector<bool> usedImages(model.images.size(), false);
	data->materials.reserve(model.materials.size());
	for (const CesiumGltf::Material& material : model.materials) {
		data->materials.push_back(extract_material(model, material, usedImages));
	}
	data->images.resize(model.images.size());
	data->imageAssets.resize(model.images.size());
	for (size_t i = 0; i < model.images.size(); ++i) {
		const CesiumGltf::Image& image = model.images[i];
		if (!usedImages[i] || image.pAsset == nullptr) {
			continue;
		}
		data->imageAssets[i] = image.pAsset;
		if (options.cache == nullptr) {
			data->images[i] = to_godot_image(*image.pAsset);
		} else if (!options.cache->is_image_cached(image.pAsset.get())) {
			data->pendingImages.push_back(options.cache->pending_image(image.pAsset.get(), [&] { return to_godot_image(*image.pAsset); }));
			data->images[i] = data->pendingImages.back()->image;
		}
	}

	std::vector<uint32_t> indices;
	for (const PrimitiveInstance& p : primitives) {
		bake_primitive(model, *p.primitive, toAnchor * p.transform, data->surfaces, indices, tables, p.feature);
	}

	for (TileSurfaceData& surface : data->surfaces) {
		if (surface.materialIndex >= 0) {
			const TileMaterialData& material = data->materials[surface.materialIndex];
			surface.rayOnly = material.rayOnly;
			surface.shadowOnly = material.shadowOnly;
			surface.rayUv = material.classImage >= 0 && surface.hasUv0;
			surface.surfaceMaterial = material.surfaceMaterial;
		}
	}
	add_missing_tangents(data->materials, data->surfaces);
	if (glm::length(data->anchorEcef) > 1.0e5) {
		const glm::dvec3 up = CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(data->anchorEcef);
		TilePlants::mark_merged(data->surfaces, data->materials, Vector3(up.x, up.y, up.z));
	}

	add_lamp_ups(data->materials, data->anchorEcef, data->surfaces);
	if (options.lightSprites) {
		add_light_sprites(data->materials, data->anchorEcef, data->surfaces);
	}
	if (options.shadowShapes) {
		data->shadowShapes = TileDetail::add_shapes(TileDetail::make_shapes(data->surfaces, data->materials), data->surfaces, data->materials);
	}
	// The surfaces that are only for shadows, then those only for rays go last: a ray hit names the drawn surface by its number
	std::stable_sort(data->surfaces.begin(), data->surfaces.end(), [](const TileSurfaceData& a, const TileSurfaceData& b) {
		return (a.rayOnly ? 2 : a.shadowOnly ? 1 : 0) < (b.rayOnly ? 2 : b.shadowOnly ? 1 : 0);
	});

	if (options.rayData) {
		data->rayData = TileRayData::build(data->surfaces);
	}
	// Collision triangles of the tile mesh (complete here; instanced content gets no collision)
	if (options.collisionFaces) {
		int64_t count = 0;
		for (const TileSurfaceData& surface : data->surfaces) {
			if (surface.primitiveType == Mesh::PRIMITIVE_TRIANGLES && !surface.lightSprites && !surface.shadowOnly) {
				count += surface.indices.is_empty() ? surface.vertices.size() / 3 * 3 : surface.indices.size() / 3 * 3;
			}
		}
		data->collisionFaces.resize(count);
		Vector3* out = data->collisionFaces.ptrw();
		for (const TileSurfaceData& surface : data->surfaces) {
			if (surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES || surface.lightSprites || surface.shadowOnly) {
				continue;
			}
			const Vector3* v = surface.vertices.ptr();
			if (surface.indices.is_empty()) {
				for (int64_t i = 0; i + 2 < surface.vertices.size(); i += 3) {
					*out++ = v[i + 2];
					*out++ = v[i + 1];
					*out++ = v[i];
				}
			} else {
				const int32_t* idx = surface.indices.ptr();
				for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
					*out++ = v[idx[i + 2]];
					*out++ = v[idx[i + 1]];
					*out++ = v[idx[i]];
				}
			}
		}
	}

	if (instancedNodes.empty()) {
		return data;
	}

	// Prototypes: each instanced glTF mesh baked once, in its own frame
	std::unordered_map<const CesiumGltf::Mesh*, int32_t> prototypeOf;
	for (const InstancedNode& n : instancedNodes) {
		if (prototypeOf.count(n.mesh) != 0) {
			continue;
		}
		PrototypeData prototype;
		for (const MeshPrimitive& primitive : n.mesh->primitives) {
			bake_primitive(model, primitive, glm::dmat4(1.0), prototype.surfaces, indices, FeatureTables());
		}
		add_missing_tangents(data->materials, prototype.surfaces);
		TilePlants::mark_prototype(prototype.surfaces, data->materials);
		if (prototype.surfaces.empty()) {
			prototypeOf[n.mesh] = -1;
			continue;
		}
		prototype.key = explicit_prototype_key(*n.mesh);
		if (prototype.key.empty()) {
			prototype.key = geometry_hash_key(prototype.surfaces);
		}
		prototype.aabb = surfaces_aabb(prototype.surfaces);
		add_detail(prototype, data->materials, options);
		prototypeOf[n.mesh] = static_cast<int32_t>(data->prototypes.size());
		data->prototypes.push_back(std::move(prototype));
	}

	// Cells: square, in the local east/north plane at the anchor
	glm::dvec3 east(1.0, 0.0, 0.0);
	glm::dvec3 north(0.0, 1.0, 0.0);
	if (glm::length(data->anchorEcef) > 1.0e5) {
		const glm::dvec3 up = CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(data->anchorEcef);
		const glm::dvec3 east0 = glm::cross(glm::dvec3(0.0, 0.0, 1.0), up);
		if (glm::length(east0) > 1.0e-6) {
			east = glm::normalize(east0);
			north = glm::cross(up, east);
		}
	}
	std::map<std::tuple<int32_t, int64_t, int64_t>, size_t> cellOf;
	for (const InstancedNode& n : instancedNodes) {
		const int32_t prototypeIndex = prototypeOf[n.mesh];
		if (prototypeIndex < 0) {
			continue;
		}
		const AABB& localAabb = data->prototypes[prototypeIndex].aabb;
		const glm::dmat4 nodeToAnchor = toAnchor * n.toEcef;
		for (const glm::dmat4& instance : n.instances) {
			const glm::dmat4 m = nodeToAnchor * instance;
			const glm::dvec3 origin(m[3]);
			int64_t cx = 0;
			int64_t cy = 0;
			if (options.cellSize > 0.0) {
				cx = static_cast<int64_t>(std::floor(glm::dot(origin, east) / options.cellSize));
				cy = static_cast<int64_t>(std::floor(glm::dot(origin, north) / options.cellSize));
			}
			const auto key = std::make_tuple(prototypeIndex, cx, cy);
			auto cellIt = cellOf.find(key);
			if (cellIt == cellOf.end()) {
				cellIt = cellOf.emplace(key, data->cells.size()).first;
				data->cells.emplace_back().prototype = prototypeIndex;
			}
			InstanceCell& cell = data->cells[cellIt->second];

			// MultiMesh TRANSFORM_3D: rows of the 3x4 matrix (glm is column-major)
			const int64_t base = cell.transforms.size();
			cell.transforms.resize(base + 12);
			float* out = cell.transforms.ptrw() + base;
			for (int r = 0; r < 3; ++r) {
				out[r * 4 + 0] = static_cast<float>(m[0][r]);
				out[r * 4 + 1] = static_cast<float>(m[1][r]);
				out[r * 4 + 2] = static_cast<float>(m[2][r]);
				out[r * 4 + 3] = static_cast<float>(m[3][r]);
			}

			const Transform3D xform(
					Basis(Vector3(m[0][0], m[0][1], m[0][2]), Vector3(m[1][0], m[1][1], m[1][2]), Vector3(m[2][0], m[2][1], m[2][2])), // columns
					Vector3(origin.x, origin.y, origin.z));
			const AABB instanceAabb = xform.xform(localAabb);
			cell.aabb = cell.instanceCount == 0 ? instanceAabb : cell.aabb.merge(instanceAabb);
			cell.instanceCount++;
		}
	}
	return data;
}

namespace {

/// Main-thread helper: textures and materials of one tile, shared through the cache.
/// Light sprites: a light point per lamp, a quad facing the camera with a glow falling off from the centre, drawn
/// additively. Its size and brightness follow the light the lamp sends to the camera (inverse square of the distance,
/// as seen through the view: zooming in brings lamps closer), so near lamps are larger and brighter and far ones
/// smaller and dimmer, and overlapping far lamps add up to no more than their light. Occlusion is tested against the
/// depth buffer at the lamp's centre and just above it, not per pixel: the lamp's own fixture or the pavement in
/// front of it at a grazing view would otherwise cut the point.
const char* const LIGHT_SPRITE_HEADER = R"(shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_disabled, shadows_disabled;
)";
const char* const LIGHT_LAMP_HEADER = R"(shader_type spatial;
render_mode cull_disabled, shadows_disabled;
)";
/// How a lamp looks from where the viewer is, and now: shared by the lamps' shader and the sprites'.
const char* const LIGHT_BEHAVIOUR = R"(
uniform vec3 color : source_color = vec3(1.0);
// The colour seen from below the beam's axis (two_colours), as in a PAPI unit
uniform vec3 color_below : source_color = vec3(1.0);
uniform bool two_colours = false;
// Half the height of the zone where the colours mix (degrees): about 3 minutes of arc in all
uniform float colour_transition = 0.025;
// Horizontal and vertical half angles (degrees) at which the light has fallen to half; 0: all directions
uniform vec2 beam = vec2(0.0);
// Period, time lit in it, phase (s); period 0: steady
uniform vec3 flash = vec3(0.0);
uniform float flash_time = 0.0;
// Haze and fog (1/m)
uniform float extinction = 0.0;

// The angle of `v` above the horizontal (degrees)
float elevation(vec3 v, vec3 up) {
	return degrees(asin(clamp(dot(v, up), -1.0, 1.0)));
}

// Colour (rgb) and share of its full light (a) that a lamp at `position` (view space), whose lens faces `axis`, sends to
// the camera
vec4 lamp_seen(vec3 position, vec3 axis, vec3 up) {
	float distance_m = length(position);
	vec3 to_camera = -position / max(distance_m, 0.001);
	float above = elevation(to_camera, up) - elevation(axis, up);
	vec3 seen = color;
	if (two_colours) {
		seen = mix(color_below, color, smoothstep(-colour_transition, colour_transition, above));
	}
	float light = exp(-extinction * distance_m);
	if (beam.x > 0.0) {
		vec3 flat_axis = axis - up * dot(axis, up);
		vec3 flat_view = to_camera - up * dot(to_camera, up);
		float turn = length(flat_axis) > 0.001 && length(flat_view) > 0.001
				? degrees(acos(clamp(dot(normalize(flat_axis), normalize(flat_view)), -1.0, 1.0))) : 0.0;
		vec2 off = vec2(turn, above) / beam;
		light *= exp(-0.6931 * dot(off, off)) * smoothstep(-0.02, 0.02, dot(to_camera, axis));
	}
	if (flash.x > 0.0) {
		float t = mod(flash_time - flash.z, flash.x);
		light *= smoothstep(0.0, 0.03, t) * (1.0 - smoothstep(flash.y, flash.y + 0.06, t));
	}
	return vec4(seen, light);
}
)";
/// The lamp itself, near by: dark glass that glows as lamp_seen says. CUSTOM0 = up.
const char* const LIGHT_LAMP_SHADER = R"(
uniform float energy = 4.0;
varying vec4 v_seen;

void vertex() {
	mat3 m = mat3(MODELVIEW_MATRIX);
	v_seen = lamp_seen((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, normalize(m * NORMAL), normalize(m * CUSTOM0.xyz));
}

void fragment() {
	ALBEDO = vec3(0.04);
	ROUGHNESS = 0.15;
	EMISSION = v_seen.rgb * energy * max(v_seen.a, 0.0);
}
)";
/// CUSTOM0 = up, NORMAL = the way the lens faces.
const char* const LIGHT_SPRITE_SHADER = R"(
// Brightness at reference_distance
uniform float energy = 4.0;
// The lamp's light compared with an ordinary one
uniform float intensity = 1.0;
// A lamp is drawn as a light point: at reference_distance it is reference_pixels wide at `energy`. The light it
// sends to the screen falls as distance^-falloff (2 = inverse square; lower keeps far lights visible longer); the
// point's size follows that light as light^size_exponent, between min_pixels and max_pixels, and its brightness
// is what is left (light / area). So nearer lamps grow and brighten, farther ones shrink and dim, and a row of far
// lamps whose points overlap adds up to no more light than the lamps send.
uniform float reference_distance = 600.0;
uniform float reference_pixels = 5.0;
uniform float falloff = 2.0;
uniform float size_exponent = 0.25;
uniform float min_pixels = 2.0;
uniform float max_pixels = 24.0;
// Brightness at most energy times this (very close lamps)
uniform float max_brightness = 6.0;
// The point is never smaller than the lamp's radius times this
uniform float lamp_scale = 1.5;
// Fades out between these distances (m)
uniform float fade_start = 20000.0;
uniform float fade_end = 40000.0;
// Vertical field of view (degrees) the distances are meant for: a narrower view (zoomed in) brings lamps closer
uniform float reference_fov = 75.0;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;

varying vec3 v_center;
varying float v_brightness;
varying vec3 v_color;
varying float v_probe;

void vertex() {
	vec4 c = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float depth = max(-c.z, 0.01);
	float p11 = abs(PROJECTION_MATRIX[1][1]);
	// metres per pixel at the lamp
	float mpp = 2.0 * depth / (p11 * VIEWPORT_SIZE.y);
	float zoom = p11 * tan(radians(reference_fov) * 0.5);
	mat3 m = mat3(MODELVIEW_MATRIX);
	vec4 seen = lamp_seen(c.xyz, normalize(m * NORMAL), normalize(m * CUSTOM0.xyz));
	v_color = seen.rgb;
	float light = max(seen.a * intensity, 1.0e-6) * pow(reference_distance * zoom / depth, falloff);
	float lamp_px = 2.0 * UV2.x * lamp_scale / mpp;
	float size = max(clamp(reference_pixels * pow(light, size_exponent), min_pixels, max_pixels), lamp_px);
	v_brightness = min(light * (reference_pixels * reference_pixels) / (size * size), max_brightness)
			* (1.0 - smoothstep(fade_start, fade_end, depth / zoom));
	v_center = c.xyz;
	v_probe = max(UV2.x * 2.0, 1.5 * mpp);
	if (PROJECTION_MATRIX[3][3] > 0.5) {
		size = 0.0; // an orthogonal camera (maps, captures of the scene) has no distance to size a light point by
	}
	c.xy += (UV * 2.0 - 1.0) * (0.5 * size * mpp);
	POSITION = PROJECTION_MATRIX * c;
}

// Is the scene at view-space point p farther than p (minus a tolerance)?
float clear_at(vec3 p, float tolerance, mat4 proj, mat4 inv_proj) {
	vec4 clip = proj * vec4(p, 1.0);
	vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return 1.0;
	}
	float raw = textureLod(depth_texture, uv, 0.0).r;
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, raw, 1.0);
	float scene = -v.z / v.w;
	return step(-p.z - tolerance, scene);
}

void fragment() {
	// Occlusion: the depth test would let the ground or the lamp's own fixture cut the point; instead the lamp is
	// hidden only if the scene is in front of it at its centre and just above it (on the ground at a grazing view,
	// the pixel of the lamp itself can be the pavement in front of it).
	float tol = v_probe;
	float vis = clear_at(v_center, tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
	vis = max(vis, clear_at(v_center + vec3(0.0, v_probe, 0.0), tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX));
	vis = max(vis, clear_at(v_center + vec3(0.0, 2.0 * v_probe, 0.0), tol, PROJECTION_MATRIX, INV_PROJECTION_MATRIX));
	vec2 p = UV * 2.0 - 1.0;
	float glow = max(exp(-5.0 * dot(p, p)) - exp(-5.0), 0.0) / (1.0 - exp(-5.0));
	ALBEDO = v_color * energy * glow * v_brightness * vis;
}
)";

} // namespace

Ref<Shader> CesiumGDModelLoader::create_light_sprite_shader() {
	Ref<Shader> shader;
	shader.instantiate();
	shader->set_code(String(LIGHT_SPRITE_HEADER) + LIGHT_BEHAVIOUR + LIGHT_SPRITE_SHADER);
	return shader;
}

Ref<Shader> CesiumGDModelLoader::create_light_lamp_shader() {
	Ref<Shader> shader;
	shader.instantiate();
	shader->set_code(String(LIGHT_LAMP_HEADER) + LIGHT_BEHAVIOUR + LIGHT_LAMP_SHADER);
	return shader;
}

void CesiumGDModelLoader::update_light_material(Material* material, const TileLightState& state) {
	const double strength = material->get_meta("emissive_strength", 1.0);
	const String group = material->get_meta("light_group", String());
	const double energy = strength * state.energy_of(group.utf8().get_data(), material->get_meta("light_hours", 0));
	if (StandardMaterial3D* standard = Object::cast_to<StandardMaterial3D>(material)) {
		standard->set_emission_energy_multiplier(energy);
	} else if (ShaderMaterial* shaded = Object::cast_to<ShaderMaterial>(material)) {
		shaded->set_shader_parameter("energy", energy);
		shaded->set_shader_parameter("flash_time", state.time);
		shaded->set_shader_parameter("extinction", state.extinction);
	}
}

namespace {

class SharedResources {
public:
	SharedResources(const TileBuildData& data, const TileMaterialOptions& options, TileResourceCache& cache, std::vector<std::string>& keys) :
			m_data(data), m_options(options), m_cache(cache), m_keys(keys), m_textures(data.images.size()), m_texturesDone(data.images.size(), false) {}

	Ref<Material> material(int32_t materialIndex, bool hasColors, bool hasNormals, bool hasTangents, Mesh::PrimitiveType primitiveType, bool plant) {
		TileMaterialData materialData = materialIndex >= 0 && materialIndex < static_cast<int32_t>(m_data.materials.size())
				? m_data.materials[materialIndex]
				: TileMaterialData();
		if (materialData.water && m_options.waterMaterial.is_valid()) {
			return m_options.waterMaterial; // not cached: the tileset holds it
		}
		if (m_options.ignoreUnlit) {
			materialData.unlit = false;
		}
		// Lit geometry without normals cannot be shaded
		const bool forceUnshaded = !hasNormals && primitiveType == Mesh::PRIMITIVE_TRIANGLES;

		// Every texture the material uses is acquired with it, so a cached material
		// never outlives the images its key refers to.
		texture(materialData.baseColorImage);
		texture(materialData.ormImage);
		texture(materialData.occlusionImage);
		const bool normalMap = hasTangents && materialData.normalImage >= 0;
		if (normalMap) {
			texture(materialData.normalImage);
		}
		texture(materialData.emissiveImage);
		texture(materialData.classImage);

		plant = plant && materialData.plant != TileMaterialData::PLANT_NONE;
		const std::string key = material_key(materialData, hasColors, normalMap, forceUnshaded) + (plant ? "|plant" + std::to_string(materialData.plant) : "");
		Ref<StandardMaterial3D> material = m_cache.acquire(key);
		if (material.is_null()) {
			material = create_material(materialData, hasColors, normalMap, m_textures);
			if (forceUnshaded) {
				material->set_shading_mode(BaseMaterial3D::SHADING_MODE_UNSHADED);
			}
			// What the surface is made of, for sensor simulations (not used for drawing)
			if (!materialData.surfaceMaterial.empty()) {
				material->set_meta("surface_material", String::utf8(materialData.surfaceMaterial.c_str()));
			}
			if (plant) {
				material->set_meta("plant", static_cast<int32_t>(materialData.plant));
			}
			if (materialData.classImage >= 0 && materialData.classImage < static_cast<int32_t>(m_textures.size()) &&
					m_textures[materialData.classImage].is_valid()) {
				material->set_meta("landcover_class_texture", m_textures[materialData.classImage]);
			}
			if (!materialData.lightGroup.empty()) {
				material->set_meta("light_group", String::utf8(materialData.lightGroup.c_str()));
			}
			if (materialData.light) {
				keep_light(material, materialData);
			}
			if (materialData.litShare >= 0.0f) {
				material->set_meta("lit_share", materialData.litShare);
				material->set_emission_energy_multiplier(0.0f);
			}
			m_cache.insert(key, material);
		}
		m_keys.push_back(key);
		return material;
	}

	/// The material of a light's sprites, or of its lamps when these behave: its emission colour and its behaviour.
	Ref<Material> light_shader_material(int32_t materialIndex, bool sprite) {
		const TileMaterialData data = materialIndex >= 0 && materialIndex < static_cast<int32_t>(m_data.materials.size())
				? m_data.materials[materialIndex]
				: TileMaterialData();
		const std::string key = (sprite ? "light_sprite|" : "light_lamp|") + material_key(data, false, false, false);
		Ref<ShaderMaterial> material = m_cache.acquire(key);
		if (material.is_null()) {
			material.instantiate();
			material->set_shader(sprite ? m_options.lightSpriteShader : m_options.lightLampShader);
			const Color colour = data.emissive != Color(0, 0, 0, 1) ? data.emissive : data.albedo;
			material->set_shader_parameter("color", Color(colour.r, colour.g, colour.b));
			material->set_shader_parameter("beam", data.lightBeam);
			material->set_shader_parameter("two_colours", data.lightTwoColours);
			material->set_shader_parameter("color_below", data.lightBelow);
			material->set_shader_parameter("flash", data.lightFlash);
			if (sprite) {
				material->set_shader_parameter("intensity", data.lightIntensity);
			}
			if (!data.surfaceMaterial.empty()) {
				material->set_meta("surface_material", String::utf8(data.surfaceMaterial.c_str()));
			}
			if (!data.lightGroup.empty()) {
				material->set_meta("light_group", String::utf8(data.lightGroup.c_str()));
			}
			keep_light(material, data);
			m_cache.insert(key, material);
		}
		m_keys.push_back(key);
		return material;
	}

	/// The glTF strength is kept as meta, so the tileset can change the energy of the lights that are loaded.
	void keep_light(const Ref<Material>& material, const TileMaterialData& data) {
		material->set_meta("emissive_strength", data.emissiveStrength);
		if (data.lightHours != 0) {
			material->set_meta("light_hours", data.lightHours);
		}
		if (data.lightFlash.x > 0.0f) {
			material->set_meta("light_flash", data.lightFlash);
		}
		CesiumGDModelLoader::update_light_material(material.ptr(), m_options.lightState != nullptr ? *m_options.lightState : TileLightState());
		if (m_options.lightMaterials != nullptr) {
			m_options.lightMaterials->push_back(material->get_instance_id());
		}
	}

	std::string material_key(const TileMaterialData& m, bool hasColors, bool normalMap, bool forceUnshaded) const {
		std::string key = "mat:";
		auto append = [&](const auto& value) {
			key.append(reinterpret_cast<const char*>(&value), sizeof(value));
		};
		append(m.albedo);
		append(image_identity(m.baseColorImage));
		append(m.baseColorRepeat);
		append(m.metallic);
		append(m.roughness);
		append(m.emissive);
		append(image_identity(m.ormImage));
		append(image_identity(m.occlusionImage));
		append(m.occlusionStrength);
		append(normalMap ? image_identity(m.normalImage) : nullptr);
		append(normalMap ? m.normalScale : 1.0f);
		append(image_identity(m.emissiveImage));
		append(m.emissiveStrength);
		append(m.light);
		append(m.lightBeam);
		append(m.lightTwoColours);
		append(m.lightBelow);
		append(m.lightFlash);
		append(m.lightIntensity);
		append(m.lightHours);
		append(m.lightGroup.size());
		key.append(m.lightGroup);
		append(m.litShare);
		append(m.unlit);
		append(m.alphaMode);
		append(m.alphaCutoff);
		append(m.doubleSided);
		append(hasColors);
		append(forceUnshaded);
		append(image_identity(m.classImage));
		key += "|" + m.surfaceMaterial;
		return key;
	}

private:
	const void* image_identity(int32_t imageIndex) const {
		return imageIndex >= 0 && imageIndex < static_cast<int32_t>(m_data.imageAssets.size()) ? m_data.imageAssets[imageIndex].get() : nullptr;
	}

	void texture(int32_t imageIndex) {
		if (imageIndex < 0 || imageIndex >= static_cast<int32_t>(m_textures.size()) || m_texturesDone[imageIndex]) {
			return;
		}
		m_texturesDone[imageIndex] = true;
		const TileResourceCache::ImageAssetPtr& asset = m_data.imageAssets[imageIndex];
		if (asset == nullptr) {
			return;
		}
		const std::string key = "tex:" + hex(reinterpret_cast<uintptr_t>(asset.get()));
		Ref<ImageTexture> texture = m_cache.acquire(key);
		if (texture.is_null()) {
			// The worker skips images that had a texture then; if it has been dropped
			// since, convert here.
			Ref<Image> image = m_data.images[imageIndex].is_valid() ? m_data.images[imageIndex] : to_godot_image(*asset);
			if (image.is_null()) {
				return;
			}
			texture = ImageTexture::create_from_image(image);
			m_cache.insert(key, texture, asset);
		}
		m_keys.push_back(key);
		m_textures[imageIndex] = texture;
	}

	const TileBuildData& m_data;
	TileMaterialOptions m_options;
	TileResourceCache& m_cache;
	std::vector<std::string>& m_keys;
	std::vector<Ref<ImageTexture>> m_textures;
	std::vector<bool> m_texturesDone;
};

Array surface_arrays(const TileSurfaceData& surface) {
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = surface.vertices;
	arrays[Mesh::ARRAY_INDEX] = surface.indices;
	if (surface.hasNormals) {
		arrays[Mesh::ARRAY_NORMAL] = surface.normals;
	}
	if (surface.hasTangents) {
		arrays[Mesh::ARRAY_TANGENT] = surface.tangents;
	}
	if (surface.hasUv0) {
		arrays[Mesh::ARRAY_TEX_UV] = surface.uv0;
	}
	if (surface.hasUv1) {
		arrays[Mesh::ARRAY_TEX_UV2] = surface.uv1;
	}
	if (surface.hasColors) {
		arrays[Mesh::ARRAY_COLOR] = surface.colors;
	}
	if (!surface.ups.is_empty()) {
		arrays[Mesh::ARRAY_CUSTOM0] = surface.ups;
	}
	if (!surface.feet.is_empty()) {
		arrays[Mesh::ARRAY_CUSTOM1] = surface.feet;
	}
	return arrays;
}

/// Godot's mesh LODs: {error (m): indices}.
Dictionary surface_levels(const TileSurfaceData& surface) {
	Dictionary levels;
	for (const TileSurfaceData::Level& level : surface.levels) {
		levels[level.error] = level.indices;
	}
	return levels;
}

/// The format flags surface_arrays needs.
BitField<Mesh::ArrayFormat> surface_format(const TileSurfaceData& surface) {
	int64_t format = surface.ups.is_empty() ? 0 : static_cast<int64_t>(Mesh::ARRAY_CUSTOM_RGB_FLOAT) << Mesh::ARRAY_FORMAT_CUSTOM0_SHIFT;
	if (!surface.feet.is_empty()) {
		format |= static_cast<int64_t>(Mesh::ARRAY_CUSTOM_RGBA_HALF) << Mesh::ARRAY_FORMAT_CUSTOM1_SHIFT;
	}
	return format;
}

} // namespace

bool CesiumGDModelLoader::hides_differently(const TileFeatures& features, const HiddenFeatures* a, const HiddenFeatures* b) {
	auto hides = [](const HiddenFeatures* hidden, const Dictionary& row) {
		return hidden != nullptr && !hidden->values.empty() && hidden->values.count(feature_value(row, String::utf8(hidden->property.c_str()))) != 0;
	};
	return std::any_of(features.begin(), features.end(), [&](const Dictionary& row) { return hides(a, row) != hides(b, row); });
}

bool CesiumGDModelLoader::tile_mesh_casts_shadows(const TileBuildData& data) {
	if (data.shadowShapes) {
		return false;
	}
	for (const TileSurfaceData& surface : data.surfaces) {
		if (surface.rayOnly || surface.shadowOnly) {
			continue;
		}
		const int32_t m = surface.materialIndex;
		if (m < 0 || m >= static_cast<int32_t>(data.materials.size()) || data.materials[m].castShadows) {
			return true;
		}
	}
	return false;
}

std::vector<Ref<ArrayMesh>> CesiumGDModelLoader::create_tile_meshes(const TileBuildData& data, const TileMaterialOptions& options, TileResourceCache& cache, std::vector<std::string>& acquiredKeys, std::vector<bool>* shadowOnly) {
	std::vector<Ref<ArrayMesh>> meshes;
	SharedResources shared(data, options, cache, acquiredKeys);

	Ref<ArrayMesh> mesh;
	bool meshOfShadows = false;
	for (const TileSurfaceData& surface : data.surfaces) {
		if (surface.vertices.is_empty() || surface.indices.is_empty() || surface.rayOnly) {
			continue;
		}
		if (mesh.is_null() || mesh->get_surface_count() >= MAX_SURFACES_PER_MESH || surface.shadowOnly != meshOfShadows) {
			mesh.instantiate();
			meshes.push_back(mesh);
			meshOfShadows = surface.shadowOnly;
			if (shadowOnly != nullptr) {
				shadowOnly->push_back(meshOfShadows);
			}
		}
		mesh->add_surface_from_arrays(surface.primitiveType, surface_arrays(surface), TypedArray<Array>(), surface_levels(surface), surface_format(surface));
		// (ups: the sprites, and the lamps that behave)
		mesh->surface_set_material(mesh->get_surface_count() - 1, !surface.ups.is_empty()
						? shared.light_shader_material(surface.materialIndex, surface.lightSprites)
						: shared.material(surface.materialIndex, surface.hasColors, surface.hasNormals, surface.hasTangents, surface.primitiveType, !surface.feet.is_empty()));
	}
	return meshes;
}

std::vector<Ref<MultiMesh>> CesiumGDModelLoader::create_instanced_multimeshes(const TileBuildData& data, const TileMaterialOptions& options, TileResourceCache& cache, std::vector<std::string>& acquiredKeys, std::vector<GeometryInstance3D::ShadowCastingSetting>* castShadows) {
	std::vector<Ref<MultiMesh>> result;
	if (data.cells.empty()) {
		return result;
	}
	SharedResources shared(data, options, cache, acquiredKeys);

	// Prototype meshes, shared across tiles. Their materials are acquired on a hit
	// too, so the cached mesh never refers to a texture whose entry was dropped.
	struct PrototypeMesh {
		Ref<ArrayMesh> mesh;
		GeometryInstance3D::ShadowCastingSetting casts = GeometryInstance3D::SHADOW_CASTING_SETTING_OFF;
	};
	std::vector<std::vector<PrototypeMesh>> prototypeMeshes(data.prototypes.size());
	for (size_t p = 0; p < data.prototypes.size(); ++p) {
		const PrototypeData& prototype = data.prototypes[p];
		std::vector<const TileSurfaceData*> surfaces;
		for (const TileSurfaceData& surface : prototype.surfaces) {
			if (!surface.vertices.is_empty() && !surface.indices.is_empty() && surfaces.size() < static_cast<size_t>(MAX_SURFACES_PER_MESH)) {
				surfaces.push_back(&surface);
			}
		}
		// A lamp stays in one piece: NightLights finds its light by the shape of the whole model
		const bool lamp = std::any_of(surfaces.begin(), surfaces.end(), [&](const TileSurfaceData* surface) {
			const int32_t mi = surface->materialIndex;
			return mi >= 0 && mi < static_cast<int32_t>(data.materials.size()) && data.materials[mi].surfaceMaterial == "light";
		});
		const bool split = options.splitPrototypes && !lamp;
		// Its shadow shapes come after the drawn surfaces, and are never in the same mesh: they are only for the shadow maps
		const size_t drawn = std::find_if(surfaces.begin(), surfaces.end(), [&](const TileSurfaceData* s) { return prototype.shadowShapes && s->shadowOnly; }) - surfaces.begin();
		for (size_t first = 0, end = 0; first < surfaces.size(); first = end) {
			end = split ? first + 1 : first < drawn ? drawn : surfaces.size();
			const std::vector<const TileSurfaceData*> group(surfaces.begin() + first, surfaces.begin() + end);
			std::vector<Ref<Material>> materials;
			std::string key = "proto:" + prototype.key;
			if (split || first > 0) {
				key += "#" + std::to_string(first);
			}
			bool casts = false;
			bool only = true; // (the materials of a stand-in are all shadow-only)
			for (const TileSurfaceData* s : group) {
				const TileSurfaceData& surface = *s;
				const int32_t mi = surface.materialIndex;
				casts = casts || (!prototype.shadowShapes && (mi < 0 || mi >= static_cast<int32_t>(data.materials.size()) || data.materials[mi].castShadows));
				only = only && (surface.shadowOnly || (mi >= 0 && mi < static_cast<int32_t>(data.materials.size()) && data.materials[mi].shadowOnly));
				Ref<Material> material = shared.material(surface.materialIndex, surface.hasColors, surface.hasNormals, surface.hasTangents, surface.primitiveType, !surface.feet.is_empty());
				materials.push_back(material);
				key += "|" + hex(static_cast<uint64_t>(material->get_instance_id()));
			}
			Ref<ArrayMesh> mesh = cache.acquire(key);
			if (mesh.is_null()) {
				mesh.instantiate();
				size_t m = 0;
				for (const TileSurfaceData* surface : group) {
					mesh->add_surface_from_arrays(surface->primitiveType, surface_arrays(*surface), TypedArray<Array>(), surface_levels(*surface), surface_format(*surface));
					mesh->surface_set_material(mesh->get_surface_count() - 1, materials[m++]);
				}
				cache.insert(key, mesh);
			}
			acquiredKeys.push_back(key);
			prototypeMeshes[p].push_back({ mesh, only ? GeometryInstance3D::SHADOW_CASTING_SETTING_SHADOWS_ONLY
									: casts	   ? GeometryInstance3D::SHADOW_CASTING_SETTING_ON
											   : GeometryInstance3D::SHADOW_CASTING_SETTING_OFF });
		}
	}

	for (const InstanceCell& cell : data.cells) {
		if (cell.instanceCount <= 0 || cell.prototype < 0) {
			continue;
		}
		for (const PrototypeMesh& prototype : prototypeMeshes[cell.prototype]) {
			Ref<MultiMesh> multimesh;
			multimesh.instantiate();
			multimesh->set_transform_format(MultiMesh::TRANSFORM_3D);
			multimesh->set_use_colors(false);
			multimesh->set_use_custom_data(false);
			// The mesh before the instances: set after them, it costs ~10x more (0.7 ms per multimesh, on this thread)
			multimesh->set_mesh(prototype.mesh);
			multimesh->set_instance_count(cell.instanceCount);
			// The bounds before the buffer: without them set_buffer computes them over every instance
			multimesh->set_custom_aabb(cell.aabb);
			multimesh->set_buffer(cell.transforms);
			result.push_back(multimesh);
			if (castShadows != nullptr) {
				castShadows->push_back(prototype.casts);
			}
		}
	}
	return result;
}

Vector<Vector3> CesiumGDModelLoader::generate_normals(const Vector<Vector3>& vertices, const Vector<int32_t>& indices) {
	Vector<Vector3> normals;
	normals.resize(vertices.size());

	// Initialize all normals to zero
	for (int i = 0; i < normals.size(); i++) {
		normals.write[i] = Vector3(0, 0, 0);
	}

	// Calculate normals for each triangle
	for (int i = 0; i < indices.size(); i += 3) {
		Vector3 v0 = vertices[indices[i]];
		Vector3 v1 = vertices[indices[i + 1]];
		Vector3 v2 = vertices[indices[i + 2]];

		Vector3 normal = (v1 - v0).cross(v2 - v0).normalized();

		// Add the normal to all three vertices
		normals.write[indices[i]] += normal;
		normals.write[indices[i + 1]] += normal;
		normals.write[indices[i + 2]] += normal;
	}

	// Normalize all normals
	for (int i = 0; i < normals.size(); i++) {
		normals.write[i].normalize();
		normals.write[i] = normals[i] * -1;
	}

	return normals;
}

constexpr Mesh::PrimitiveType CesiumGDModelLoader::cesium_to_godot_primitive_mode(int32_t mode)
{
	using CesiumPrimitiveMode = CesiumGltf::MeshPrimitive::Mode;

	switch (mode) {
	case CesiumPrimitiveMode::TRIANGLES:
		// Add vertices to Godot mesh
		return Mesh::PRIMITIVE_TRIANGLES;
	case CesiumPrimitiveMode::LINES:
		return Mesh::PRIMITIVE_LINES;
	case CesiumPrimitiveMode::POINTS:
		return Mesh::PRIMITIVE_POINTS;
	case CesiumPrimitiveMode::LINE_STRIP:
		return Mesh::PRIMITIVE_LINE_STRIP;
	case CesiumPrimitiveMode::TRIANGLE_STRIP:
		return Mesh::PRIMITIVE_TRIANGLE_STRIP;
	default:
		return Mesh::PrimitiveType::PRIMITIVE_TRIANGLES;
	}
}

glm::dmat4x4 CesiumGDModelLoader::apply_rtc_center(const CesiumGltf::Model& gltf, const glm::dmat4x4& rootTransform) {
	const CesiumGltf::ExtensionCesiumRTC* cesiumRTC = gltf.getExtension<CesiumGltf::ExtensionCesiumRTC>();
	if (cesiumRTC == nullptr) {
		return rootTransform;
	}
	const std::vector<double>& rtcCenter = cesiumRTC->center;
	if (rtcCenter.size() != 3) {
		return rootTransform;
	}
	const double x = rtcCenter[0];
	const double y = rtcCenter[1];
	const double z = rtcCenter[2];
	const glm::dmat4x4 rtcTransform(
		glm::dvec4(1.0, 0.0, 0.0, 0.0),
		glm::dvec4(0.0, 1.0, 0.0, 0.0),
		glm::dvec4(0.0, 0.0, 1.0, 0.0),
		glm::dvec4(x, y, z, 1.0)
	);
	return rootTransform * rtcTransform;
}


glm::dmat4x4 CesiumGDModelLoader::apply_gltf_up_axis_transform(const CesiumGltf::Model& model, const glm::dmat4x4& rootTransform) {
	auto gltfUpAxisIt = model.extras.find("gltfUpAxis");
	if (gltfUpAxisIt == model.extras.end()) {
	// The default up-axis of glTF is the Y-axis, and no other
	// up-axis was specified. Transform the Y-axis to the Z-axis,
	// to match the 3D Tiles specification
	return rootTransform * CesiumGeometry::Transforms::Y_UP_TO_Z_UP;
	}
	const CesiumUtility::JsonValue& gltfUpAxis = gltfUpAxisIt->second;
	int gltfUpAxisValue = static_cast<int>(gltfUpAxis.getSafeNumberOrDefault(1));
	if (gltfUpAxisValue == static_cast<int>(CesiumGeometry::Axis::X)) {
		return rootTransform * CesiumGeometry::Transforms::X_UP_TO_Z_UP;
	} else if (gltfUpAxisValue == static_cast<int>(CesiumGeometry::Axis::Y)) {
		return rootTransform * CesiumGeometry::Transforms::Y_UP_TO_Z_UP;
	} else if (gltfUpAxisValue == static_cast<int>(CesiumGeometry::Axis::Z)) {
		// No transform required
	}
	return rootTransform;
}

Vector<int32_t> CesiumGDModelLoader::get_index_buffer_from_primitive(const CesiumGltf::MeshPrimitive& primitive, const CesiumGltf::Model& model, Error* error)
{
	Vector<int32_t> indices;

	const CesiumGltf::Accessor& indexAccessor = model.accessors[primitive.indices];
	const CesiumGltf::BufferView& indexBufferView = model.bufferViews[indexAccessor.bufferView];
	const CesiumGltf::Buffer& indexBuffer = model.buffers[indexBufferView.buffer];

	const std::byte* indexData = &indexBuffer.cesium.data[indexBufferView.byteOffset + indexAccessor.byteOffset];

	// Handle different index formats (unsigned short, unsigned byte, etc.)
	for (uint32_t i = 0; i < indexAccessor.count; ++i) {
		int32_t index = 0;
		if (indexAccessor.componentType == CesiumGltf::Accessor::ComponentType::UNSIGNED_SHORT) {
			index = *(reinterpret_cast<const uint16_t*>(indexData + i * sizeof(uint16_t)));
		}
		else if (indexAccessor.componentType == CesiumGltf::Accessor::ComponentType::UNSIGNED_INT) {
			index = *(reinterpret_cast<const uint32_t*>(indexData + i * sizeof(uint32_t)));
		}
		else if (indexAccessor.componentType == CesiumGltf::Accessor::ComponentType::UNSIGNED_BYTE) {
			index = *(reinterpret_cast<const uint8_t*>(indexData + i * sizeof(uint8_t)));
		}
		indices.push_back(index);
	}

	// Lastly, correct indices too
	while (indices.size() % 3 != 0) {
		indices.push_back(indices.get(indices.size() - 1)); // Duplicate the last index
	}

	return indices;
}


#if defined(CESIUM_GD_EXT)

Array CesiumGDModelLoader::generate_array_mesh_ext(const Vector<Vector3>& vertices, const Vector<int32_t>& indices, const Vector<Vector3>& normals, const Vector<Vector2>& textureCoords, const Vector<Vector2>& textureCoords2) {
	// Define them as packed arrays (TODO: make this switch at creation time to avoid copying data)
	PackedVector3Array packedVert;
	packedVert.resize(vertices.size());
	for (uint32_t i = 0; i < packedVert.size(); i++) {
		packedVert.set(i, vertices.get(i));
	}


	PackedInt32Array packedIndex;
	packedIndex.resize(indices.size());
	for (uint32_t i = 0; i < packedIndex.size(); i++) {
		packedIndex.set(i, indices.get(i));
	}


	PackedVector3Array packedNormals;
	packedNormals.resize(normals.size());
	for (uint32_t i = 0; i < packedNormals.size(); i++) {
		packedNormals.set(i, normals.get(i));
	}

	PackedVector2Array packedTexUvs;
	packedTexUvs.resize(textureCoords.size());
	for(uint32_t i = 0; i < packedTexUvs.size(); i++) {
		packedTexUvs.set(i, textureCoords.get(i));
	}

	PackedVector2Array packedTexUvs2;
	
	packedTexUvs2.resize(textureCoords2.size());
	for(uint32_t i = 0; i < packedTexUvs2.size(); i++) {
		packedTexUvs2.set(i, textureCoords2.get(i));
	}

	Array arrays;

	arrays.resize(ArrayMesh::ARRAY_MAX);
	arrays[ArrayMesh::ARRAY_VERTEX] = packedVert;
	arrays[ArrayMesh::ARRAY_INDEX] = packedIndex;

	if (!normals.is_empty()) {
		arrays[ArrayMesh::ARRAY_NORMAL] = packedNormals;
	}
	
	if (!textureCoords.is_empty()) {
		arrays[ArrayMesh::ARRAY_TEX_UV] = packedTexUvs;
	}

	if (!textureCoords2.is_empty()) {
		arrays[ArrayMesh::ARRAY_TEX_UV2] = packedTexUvs2;
	}
	return arrays;
}
#endif

Error CesiumGDModelLoader::apply_surface_to_mesh(const CesiumGltf::MeshPrimitive& meshPrimitive, Ref<ArrayMesh>& meshInstance, const Array& arrays)
{
	Mesh::PrimitiveType primitiveType = cesium_to_godot_primitive_mode(meshPrimitive.mode);
	meshInstance->add_surface_from_arrays(primitiveType, arrays);
	return Error::OK;
}

Error CesiumGDModelLoader::copy_material_properties(const CesiumGltf::Material& cesiumMaterial, Ref<StandardMaterial3D>& godotMaterial, const CesiumGltf::Model& modelReference)
{
	set_colors_and_texture(cesiumMaterial, godotMaterial, modelReference);

	BaseMaterial3D::CullMode cullMode = cesiumMaterial.doubleSided ? BaseMaterial3D::CULL_DISABLED : BaseMaterial3D::CULL_FRONT;
	BaseMaterial3D::Transparency alphaMode;

	if (cesiumMaterial.alphaMode == CesiumGltf::Material::AlphaMode::OPAQUE) {
		alphaMode = BaseMaterial3D::Transparency::TRANSPARENCY_DISABLED;
	}
	else if (cesiumMaterial.alphaMode == CesiumGltf::Material::AlphaMode::BLEND) {
		alphaMode = BaseMaterial3D::Transparency::TRANSPARENCY_ALPHA;
	}
	else {
		alphaMode = BaseMaterial3D::Transparency::TRANSPARENCY_ALPHA_SCISSOR;
	}

	godotMaterial->set_transparency(alphaMode);
	godotMaterial->set_cull_mode(cullMode);
	godotMaterial->set_name(cesiumMaterial.name.c_str());
	godotMaterial->set_alpha_antialiasing(BaseMaterial3D::ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE);
	godotMaterial->set_shading_mode(BaseMaterial3D::SHADING_MODE_PER_PIXEL);
	godotMaterial->set_flag(BaseMaterial3D::FLAG_USE_TEXTURE_REPEAT, false);
	return Error::OK;
}

void CesiumGDModelLoader::set_colors_and_texture(const CesiumGltf::Material& cesiumMaterial, Ref<StandardMaterial3D>& godotMaterial, const CesiumGltf::Model& modelReference)
{
	if (!cesiumMaterial.pbrMetallicRoughness.has_value()) {
		return;
	}

	const std::vector<double>& baseColorFactor = cesiumMaterial.pbrMetallicRoughness->baseColorFactor;

	if (baseColorFactor.size() >= RGBA_CHANNEL_COUNT) {
		// RGBA constructor
		Color baseColor(baseColorFactor.at(0), baseColorFactor.at(1), baseColorFactor.at(2), baseColorFactor.at(3));
		// GLTF uses linear space, Godot uses sRGB when presenting it to the screen
		baseColor = baseColor.linear_to_srgb();
		godotMaterial->set_albedo(baseColor);
	}

	// TODO: Check if specular or metallic here
	godotMaterial->set_specular(cesiumMaterial.pbrMetallicRoughness->metallicFactor);
	// godotMaterial->set_metallic(cesiumMaterial.pbrMetallicRoughness->metallicFactor);
	godotMaterial->set_roughness(cesiumMaterial.pbrMetallicRoughness->roughnessFactor);

	// TODO: Texture
	const std::optional<CesiumGltf::TextureInfo>& baseTexture = cesiumMaterial.pbrMetallicRoughness->baseColorTexture;
	if (!baseTexture.has_value()) {
		return;
	}
	// Something to get the texture

	const int32_t imageIndex = modelReference.textures.at(baseTexture->index).source;
	const CesiumGltf::Image& image = modelReference.images.at(imageIndex);
	Ref<Texture> textureToUse = CesiumGDTextureLoader::load_image_texture(*image.pAsset.get(), true, false);
	godotMaterial->set_texture(BaseMaterial3D::TEXTURE_ALBEDO, textureToUse);
}

Error CesiumGDModelLoader::generate_normals(Vector<Vector3>* normalBuffer, const Vector<Vector3>& vertexBuffer, const Vector<int32_t>& indexBuffer, bool flip /*= false*/)
{
	ERR_FAIL_COND_V_MSG(!normalBuffer->is_empty(), Error::ERR_INVALID_PARAMETER, "Normal buffer must be empty to generate it!");

	for (int32_t vertex = 0; vertex < vertexBuffer.size(); vertex++) {
		normalBuffer->push_back(Vector3(0, 0, 0));
	}

	constexpr int32_t TRIANGLE_STEPPING = 3;

	for (int32_t index = 0; index < indexBuffer.size(); index += TRIANGLE_STEPPING) {
		const int32_t vertexA = indexBuffer[index];
		const int32_t vertexB = indexBuffer[index + 1];
		const int32_t vertexC = indexBuffer[index + 2];

		Vector3 edgeAB = vertexBuffer[vertexB] - vertexBuffer[vertexA];
		Vector3 edgeAC = vertexBuffer[vertexC] - vertexBuffer[vertexA];

		// The cross product is perpendicular to both input vectors (normal to the plane).
		// Flip the argument order if you need the opposite winding.    
		Vector3 areaWeightedNormal = edgeAB.cross(edgeAC);

		// Don't normalize this vector just yet. Its magnitude is proportional to the
		// area of the triangle (times 2), so this helps ensure tiny/skinny triangles
		// don't have an outsized impact on the final normal per vertex.

		// Accumulate this cross product into each vertex normal slot.
		normalBuffer->insert(vertexA, normalBuffer->get(vertexA) += areaWeightedNormal);
		normalBuffer->insert(vertexB, normalBuffer->get(vertexB) += areaWeightedNormal);
		normalBuffer->insert(vertexC, normalBuffer->get(vertexC) += areaWeightedNormal);
	}

	// Finally, normalize all the sums to get a unit-length, area-weighted average.
	for (int32_t vertex = 0; vertex < vertexBuffer.size(); vertex++) {
		normalBuffer->insert(vertex, normalBuffer->get(vertex).normalized());
	}
	return Error::OK;
}

Error CesiumGDModelLoader::parse_gltf(const String& assetPath, CesiumGltfReader::GltfReaderResult* out)
{
	// Get the GLTF mesh
	Error err;
	Ref<FileAccess> assetRef = open_file_access_with_err(assetPath, FileAccess::READ, &err);

	if (err != Error::OK) {
		ERR_PRINT(String("Error loading gltf from disk: ") + REFLECT_ERR_NAME(err));
		return err;
	}

	// Get the raw data as a gsl span to pass it onto the GLTF reader for Cesium
	PackedByteArray rawData = assetRef->get_buffer(assetRef->get_length());
	std::byte* dataPtr = reinterpret_cast<std::byte*>(rawData.ptrw());
	std::span<const std::byte> dataSpan(dataPtr, rawData.size());

	CesiumGltfReader::GltfReader reader;
	CesiumGltfReader::GltfReaderOptions options = {};
	options.applyTextureTransform = true;
	options.decodeDraco = true;
	// options.decodeDraco = true;
	*out = reader.readGltf(dataSpan, options);
	ERR_FAIL_COND_V_MSG(!out->errors.empty(), Error::ERR_FILE_CORRUPT, "Cannot read 3D tile!");

	return OK;
}
