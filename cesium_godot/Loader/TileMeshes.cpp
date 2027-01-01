#include "CesiumGDModelLoader.h"
#include "Loader/TileGltf.h"
#include "Loader/TileImages.h"
#include "Loader/TileLights.h"

#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/shader_material.hpp>

// The main-thread half of the loader: meshes, materials and textures of a tile whose data a worker has prepared.

using namespace tile_loader;

namespace {

constexpr int32_t MAX_SURFACES_PER_MESH = 256; // RenderingServer limit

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

/// Textures and materials of one tile, shared through the cache.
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
		texture(materialData.viewsColourImage);
		texture(materialData.viewsNormalImage);

		plant = plant && materialData.plant != TileMaterialData::PLANT_NONE;
		const std::string key = material_key(materialData, hasColors, normalMap, forceUnshaded) + (plant ? "|plant" + std::to_string(materialData.plant) : "") +
				(materialData.plantName.empty() ? "" : "|name:" + materialData.plantName);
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
			if (!materialData.motion.empty()) {
				material->set_meta("motion", String::utf8(materialData.motion.c_str()));
				material->set_meta("motion_values", materialData.motionValues);
			}
			if (!materialData.facade.empty()) {
				PackedFloat32Array facade;
				for (float value : materialData.facade) {
					facade.push_back(value);
				}
				material->set_meta("facade", facade);
			}
			if (plant) {
				material->set_meta("plant", static_cast<int32_t>(materialData.plant));
			}
			if (!materialData.plantName.empty()) {
				material->set_meta("plant_name", String::utf8(materialData.plantName.c_str()));
			}
			if (materialData.classImage >= 0 && materialData.classImage < static_cast<int32_t>(m_textures.size()) &&
					m_textures[materialData.classImage].is_valid()) {
				material->set_meta("landcover_class_texture", m_textures[materialData.classImage]);
			}
			if (materialData.viewsGrid > 0 && texture_at(materialData.viewsColourImage).is_valid() && texture_at(materialData.viewsNormalImage).is_valid()) {
				material->set_meta("tree_views", materialData.viewsBall);
				material->set_meta("tree_views_grid", materialData.viewsGrid);
				material->set_meta("tree_views_colour", texture_at(materialData.viewsColourImage));
				material->set_meta("tree_views_normal", texture_at(materialData.viewsNormalImage));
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
		update_light_material(material.ptr(), m_options.lightState != nullptr ? *m_options.lightState : TileLightState());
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
		for (float value : m.facade) {
			append(value);
		}
		append(m.unlit);
		append(m.alphaMode);
		append(m.alphaCutoff);
		append(m.doubleSided);
		append(hasColors);
		append(forceUnshaded);
		append(image_identity(m.classImage));
		append(m.viewsGrid);
		for (int i = 0; i < 4; i++) {
			append(m.viewsBall[i]);
		}
		append(image_identity(m.viewsColourImage));
		append(image_identity(m.viewsNormalImage));
		if (!m.motion.empty()) {
			for (int i = 0; i < 4; i++) {
				append(m.motionValues[i]);
			}
			key += "|motion:" + m.motion;
		}
		key += "|" + m.surfaceMaterial;
		return key;
	}

private:
	const void* image_identity(int32_t imageIndex) const {
		return imageIndex >= 0 && imageIndex < static_cast<int32_t>(m_data.imageAssets.size()) ? m_data.imageAssets[imageIndex].get() : nullptr;
	}

	/// The texture of an image that texture() was called for, or null.
	Ref<Texture2D> texture_at(int32_t imageIndex) const {
		return imageIndex >= 0 && imageIndex < static_cast<int32_t>(m_textures.size()) ? Ref<Texture2D>(m_textures[imageIndex]) : Ref<Texture2D>();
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
		if (imageIndex < static_cast<int32_t>(m_data.glass.size()) && m_data.glass[imageIndex].share >= 0.0f && !texture->has_meta("glass_share")) {
			const TileGlass& glass = m_data.glass[imageIndex];
			texture->set_meta("glass_share", glass.share);
			if (glass.mask.is_valid()) {
				texture->set_meta("glass_mask", ImageTexture::create_from_image(glass.mask));
			}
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

/// What NightLights needs to know of the last surface added to `mesh`, so that it does not read the mesh back: meta "lamps",
/// {surface: {bounds, pieces}} (TileSurfaceData::lampPieces), and "light_points", {surface: {positions, normals}}, one for
/// each lamp of a surface of light sprites.
void note_lights(const Ref<ArrayMesh>& mesh, const TileSurfaceData& surface) {
	auto note = [&](const char* name, const Dictionary& what) {
		Dictionary all = mesh->get_meta(name, Dictionary());
		all[mesh->get_surface_count() - 1] = what;
		mesh->set_meta(name, all);
	};
	Dictionary what;
	if (surface.lightSprites) {
		PackedVector3Array positions, normals;
		for (int64_t i = 0; i < surface.vertices.size(); i += 4) { // (four corners a lamp)
			positions.push_back(surface.vertices[i]);
			normals.push_back(surface.normals[i]);
		}
		what["positions"] = positions;
		what["normals"] = normals;
		note("light_points", what);
	} else if (!surface.lampPieces.is_empty()) {
		what["bounds"] = surface.lampBounds;
		what["pieces"] = surface.lampPieces;
		note("lamps", what);
	}
}

} // namespace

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
		note_lights(mesh, surface);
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
					note_lights(mesh, *surface);
					if (materials[m - 1]->has_meta("motion")) {
						mesh->set_meta("moves", true);
					}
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
			if (prototype.mesh->has_meta("lamps") || prototype.mesh->has_meta("moves")) {
				// For NightLights and for what moves: the buffer comes back from the graphics card
				multimesh->set_meta("transforms", cell.transforms);
			}
			result.push_back(multimesh);
			if (castShadows != nullptr) {
				castShadows->push_back(prototype.casts);
			}
		}
	}
	return result;
}
