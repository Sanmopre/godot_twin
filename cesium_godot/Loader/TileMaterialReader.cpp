#include "Loader/TileMaterialReader.h"

#include "Utils/TilePlants.h"

#include <algorithm>
#include <cctype>

namespace tile_loader {

namespace {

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

/// extras.tree_views (see TileMaterialData); left out when any part of it is missing.
template <typename UseImage>
void extract_tree_views(const Model& model, const CesiumGltf::Material& material, TileMaterialData& result, const UseImage& useImage) {
	auto it = material.extras.find("tree_views");
	if (it == material.extras.end() || !it->second.isObject()) {
		return;
	}
	const auto number = [](const CesiumUtility::JsonValue* value, double otherwise) {
		return value != nullptr && value->isNumber() ? value->getSafeNumberOrDefault<double>(otherwise) : otherwise;
	};
	const CesiumUtility::JsonValue& views = it->second;
	const CesiumUtility::JsonValue* centre = views.getValuePtrForKey("centre");
	const int32_t grid = static_cast<int32_t>(number(views.getValuePtrForKey("grid"), 0.0));
	const double radius = number(views.getValuePtrForKey("radius"), 0.0);
	if (grid < 2 || grid > 64 || radius <= 0.0 || centre == nullptr || !centre->isArray() || centre->getArray().size() != 3) {
		return;
	}
	const int32_t colour = image_index_for_texture(model, static_cast<int32_t>(number(views.getValuePtrForKey("colour"), -1.0)), nullptr);
	const int32_t normal = image_index_for_texture(model, static_cast<int32_t>(number(views.getValuePtrForKey("normal"), -1.0)), nullptr);
	if (colour < 0 || normal < 0) {
		return;
	}
	result.viewsGrid = grid;
	for (int i = 0; i < 3; i++) {
		result.viewsBall[i] = static_cast<float>(number(&centre->getArray()[i], 0.0));
	}
	result.viewsBall.w = static_cast<float>(radius);
	result.viewsColourImage = useImage(colour);
	result.viewsNormalImage = useImage(normal);
}

} // namespace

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
	result.facade = extras_numbers(material, "facade", 8);
	// "surface_material"; tilesets written before the tiler's rename call it "spain_material"
	for (const char* key : {"surface_material", "spain_material"}) {
		auto surfaceIt = material.extras.find(key);
		if (surfaceIt != material.extras.end() && surfaceIt->second.isString()) {
			result.surfaceMaterial = surfaceIt->second.getString();
			break;
		}
	}
	auto motionIt = material.extras.find("motion");
	if (motionIt != material.extras.end() && motionIt->second.isString()) {
		result.motion = motionIt->second.getString();
		auto valuesIt = material.extras.find("motion_values");
		if (valuesIt != material.extras.end() && valuesIt->second.isArray()) {
			const CesiumUtility::JsonValue::Array& values = valuesIt->second.getArray();
			for (size_t i = 0; i < values.size() && i < 4; i++) {
				result.motionValues[static_cast<int>(i)] = static_cast<float>(values[i].getSafeNumberOrDefault<double>(0.0));
			}
		}
	}
	if (result.plant != TileMaterialData::PLANT_NONE || result.surfaceMaterial == "vegetation" || result.surfaceMaterial == "grass" ||
			result.surfaceMaterial == "soil") {
		result.plantName = material.name;
		std::transform(result.plantName.begin(), result.plantName.end(), result.plantName.begin(),
				[](unsigned char c) { return static_cast<char>(std::tolower(c)); });
	}
	auto classIt = material.extras.find("landcover_class_texture");
	if (classIt != material.extras.end() && classIt->second.isNumber()) {
		result.classImage = useImage(image_index_for_texture(model, classIt->second.getSafeNumberOrDefault<int32_t>(-1), nullptr));
	}
	extract_tree_views(model, material, result, useImage);
	return result;
}

} // namespace tile_loader
