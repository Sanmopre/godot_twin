#include "GodotPrepareRenderResources.h"
#include "CesiumGltf/ExtensionBufferViewExtMeshoptCompression.h"
#include "CesiumGltf/ImageAsset.h"
#include "CesiumGltfReader/GltfReader.h"
#include "CesiumGltfReader/ImageDecoder.h"
#include "Models/Cesium3DTile.h"
#include "Models/CesiumGlobe.h"
#include "Utils/CesiumVariantHash.h"
#include "glm/ext/vector_double3.hpp"
#include "glm/fwd.hpp"
#include "godot_cpp/core/error_macros.hpp"
#include <godot_cpp/core/object.hpp>
#include <algorithm>
#include <chrono>
#include <memory>

#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#elif defined(CESIUM_GD_MODULE)
#include "scene/3d/mesh_instance_3d.h"
using namespace godot;
#endif

#include "CesiumAsync/AsyncSystem.h"
#include "Cesium3DTilesSelection/Tile.h"
#include "../CesiumGDModelLoader.h"
#include "CesiumRasterOverlays/RasterOverlayTile.h"
#include "CesiumRasterOverlays/RasterOverlay.h"
#include "../Utils/CesiumMathUtils.h"
#include "CesiumGltf/Node.h"
#include "CesiumGltf/ExtensionModelExtStructuralMetadata.h"
#include <glm/gtc/quaternion.hpp>
#include "../Models/CesiumGDTileset.h"

using namespace CesiumAsync;
using namespace Cesium3DTilesSelection;

Cesium3DTile* GodotPrepareRenderResources::get_tile_node(const void* renderResources)
{
	if (renderResources == nullptr) {
		return nullptr;
	}
	const auto* resources = static_cast<const TileRenderResources*>(renderResources);
	return Object::cast_to<Cesium3DTile>(ObjectDB::get_instance(resources->nodeId));
}

namespace {
/// cesium-native decodes EXT_meshopt_compression while it reads a glTF, before it downloads the buffers that lie in files of
/// their own, and not again afterwards: meshes in such buffers (pieces shared by several tiles) would be missing.
void decode_external_buffers(CesiumGltf::Model& model) {
	const bool packed = std::any_of(model.bufferViews.begin(), model.bufferViews.end(), [](const CesiumGltf::BufferView& view) {
		return view.hasExtension<CesiumGltf::ExtensionBufferViewExtMeshoptCompression>();
	});
	if (!packed) {
		return;
	}
	CesiumGltfReader::GltfReaderOptions options; // what is decoded already stays as it is
	options.decodeDataUrls = false;
	options.decodeEmbeddedImages = false;
	options.decodeDraco = false;
	options.applyTextureTransform = false;
	model.addExtensionUsed(CesiumGltf::ExtensionBufferViewExtMeshoptCompression::ExtensionName);
	CesiumGltfReader::GltfReaderResult result{ std::move(model), {}, {} };
	CesiumGltfReader::GltfReader reader;
	reader.postprocessGltf(result, options);
	model = std::move(*result.model);
	for (const std::string& warning : result.warnings) {
		ERR_PRINT(String("glTF: ") + String::utf8(warning.c_str()));
	}
}
} // namespace

TileBuildOptions GodotPrepareRenderResources::build_options() const
{
	std::lock_guard<std::mutex> lock(this->m_tilesetMutex);
	TileBuildOptions options;
	if (this->m_tileset == nullptr) {
		return options; // nobody will see the tile
	}
	options.instancing = this->m_tileset->get_instancing_mode() == Cesium3DTileset::INSTANCING_MULTIMESH;
	options.cellSize = this->m_tileset->get_instancing_cell_size();
	options.cache = &this->m_cache;
	options.collisionFaces = this->m_tileset->get_create_physics_meshes();
	options.rayData = this->m_tileset->get_build_ray_data();
	options.lightSprites = this->m_tileset->get_light_sprites();
	options.hidden = this->m_tileset->hidden_features();
	options.shadowShapes = this->m_tileset->get_shadow_shapes();
	options.instanceLevels = this->m_tileset->get_instance_levels();
	options.detailCache = &this->m_details;
	return options;
}

void GodotPrepareRenderResources::forget_tileset()
{
	std::lock_guard<std::mutex> lock(this->m_tilesetMutex);
	this->m_tileset = nullptr;
}

CesiumAsync::Future<Cesium3DTilesSelection::TileLoadResultAndRenderResources> GodotPrepareRenderResources::prepareInLoadThread(const CesiumAsync::AsyncSystem& asyncSystem, Cesium3DTilesSelection::TileLoadResult&& tileLoadResult, const glm::dmat4& transform, const std::any& rendererOptions)
{
	// Runs on a worker thread: build plain vertex/image data only. Nodes and
	// GPU resources are created in prepareInMainThread.
	CesiumGltf::Model* model = std::get_if<CesiumGltf::Model>(&tileLoadResult.contentKind);
	void* loadResult = nullptr;
	if (model != nullptr) {
		decode_external_buffers(*model);
		std::unique_ptr<TileBuildData> data = CesiumGDModelLoader::build_tile_data(*model, transform, this->build_options());
		loadResult = data.release();
	}
	return asyncSystem.createResolvedFuture(TileLoadResultAndRenderResources{ std::move(tileLoadResult), loadResult });
}

void* GodotPrepareRenderResources::prepareInMainThread(Tile& tile, void* pLoadThreadResult)
{
	if (pLoadThreadResult == nullptr) {
		return nullptr;
	}
	std::unique_ptr<TileBuildData> data(static_cast<TileBuildData*>(pLoadThreadResult));
	const Cesium3DTilesSelection::TileRenderContent* pRenderContent = tile.getContent().getRenderContent();
	auto resources = std::make_unique<TileRenderResources>();
	Cesium3DTile* instance = this->create_node(*data, resources->cacheKeys, pRenderContent != nullptr ? &pRenderContent->getModel() : nullptr);
	if (instance == nullptr) {
		return nullptr;
	}
	resources->nodeId = instance->get_instance_id();
	if (pRenderContent != nullptr) {
		for (const CesiumGltf::Image& image : pRenderContent->getModel().images) {
			if (image.pAsset != nullptr) {
				const int64_t bytes = image.pAsset->getSizeBytes();
				resources->pictures.emplace_back(image.pAsset.get(), bytes);
				if (this->m_pictureUsers[image.pAsset.get()]++ > 0) {
					this->m_bytesCountedTwice += bytes;
				}
			}
		}
	}
	return resources.release();
}

Cesium3DTile* GodotPrepareRenderResources::replace_node(TileRenderResources& resources, std::unique_ptr<TileBuildData> data, const CesiumGltf::Model* model)
{
	std::vector<std::string> keys;
	Cesium3DTile* instance = this->create_node(*data, keys, model);
	if (instance == nullptr) {
		return nullptr;
	}
	// The old keys only now: what both use stays in the cache
	for (const std::string& key : resources.cacheKeys) {
		this->m_cache.release(key);
	}
	resources.cacheKeys = std::move(keys);
	resources.nodeId = instance->get_instance_id();
	return instance;
}

Cesium3DTile* GodotPrepareRenderResources::create_node(TileBuildData& tileData, std::vector<std::string>& keys, const CesiumGltf::Model* model)
{
	TileBuildData* data = &tileData;
	const auto start = std::chrono::steady_clock::now();
	auto ms_since = [](std::chrono::steady_clock::time_point t) {
		return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count();
	};
	struct Report {
		Cesium3DTileset* tileset;
		std::chrono::steady_clock::time_point start;
		double meshMs = 0.0, multimeshMs = 0.0, collisionMs = 0.0;
		~Report() { tileset->count_tile_created(std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count(), meshMs, multimeshMs, collisionMs); }
	} report{ this->m_tileset, start };

	TileMaterialOptions materialOptions;
	materialOptions.ignoreUnlit = this->m_tileset->get_ignore_khr_materials_unlit();
	materialOptions.waterMaterial = this->m_tileset->get_water_material();
	materialOptions.lightState = &this->m_tileset->light_state();
	materialOptions.lightMaterials = &this->m_tileset->light_materials();
	materialOptions.splitPrototypes = this->m_tileset->get_lod_fade_seconds() > 0.0;
	materialOptions.lightSpriteShader = this->m_tileset->light_sprite_shader();
	materialOptions.lightLampShader = this->m_tileset->light_lamp_shader();
	auto t = std::chrono::steady_clock::now();
	std::vector<bool> shadowOnly;
	std::vector<Ref<ArrayMesh>> meshes = CesiumGDModelLoader::create_tile_meshes(*data, materialOptions, this->m_cache, keys, &shadowOnly);
	report.meshMs = ms_since(t);
	t = std::chrono::steady_clock::now();
	std::vector<GeometryInstance3D::ShadowCastingSetting> multimeshShadows;
	std::vector<Ref<MultiMesh>> multimeshes = CesiumGDModelLoader::create_instanced_multimeshes(*data, materialOptions, this->m_cache, keys, &multimeshShadows);
	report.multimeshMs = ms_since(t);
	// A tile whose features are all hidden still gets a node: they may come back
	if (meshes.empty() && multimeshes.empty() && (data->features == nullptr || data->hidden == nullptr)) {
		for (const std::string& key : keys) {
			this->m_cache.release(key);
		}
		return nullptr;
	}

	// A tile with only instanced content keeps a null mesh
	Cesium3DTile* instance = memnew(Cesium3DTile);
	instance->set_tileset_no_reparent(this->m_tileset);
	// (a tile whose drawn content is all instanced can still have a mesh for shadows: a child then, like further meshes)
	const size_t firstChild = !meshes.empty() && !shadowOnly[0] ? 1 : 0;
	if (firstChild == 1) {
		instance->set_mesh(meshes[0]);
	}
	const GeometryInstance3D::ShadowCastingSetting shadows = CesiumGDModelLoader::tile_mesh_casts_shadows(*data)
			? GeometryInstance3D::SHADOW_CASTING_SETTING_ON
			: GeometryInstance3D::SHADOW_CASTING_SETTING_OFF;
	instance->set_cast_shadows_setting(shadows);
	for (size_t i = firstChild; i < meshes.size(); ++i) {
		// Tiles with more than 256 surfaces, and the stand-ins that cast the shadows of detailed surfaces
		MeshInstance3D* extra = memnew(MeshInstance3D);
		extra->set_mesh(meshes[i]);
		extra->set_cast_shadows_setting(shadowOnly[i] ? GeometryInstance3D::SHADOW_CASTING_SETTING_SHADOWS_ONLY : shadows);
		instance->add_child(extra);
	}

	// Vertices are float offsets (in ECEF axes) from the anchor, which is kept
	// in double precision and re-applied relative to the georeference origin.
	// The tileset space is ECEF-aligned: the georeference node carries the ECEF -> engine
	// rotation (and scale), so the tile itself has an identity basis.
	instance->set_original_position(data->anchorEcef);

	instance->set_ray_data(std::move(data->rayData));
	instance->set_features(data->features, data->hidden);
	if (data->features != nullptr && data->hidden != this->m_tileset->hidden_features()) {
		this->m_tileset->hidden_features_outdated(); // they changed while the tile was built
	}
	if (this->m_tileset->get_create_physics_meshes()) {
		// From the tile mesh only: no collision for instanced content (trees)
		t = std::chrono::steady_clock::now();
		instance->add_collision_faces(data->collisionFaces);
		report.collisionMs = ms_since(t);
	}

	if (!multimeshes.empty()) {
		// MultiMeshInstance3D children follow the tile's position and visibility
		Node3D* batches = memnew(Node3D);
		batches->set_name(Cesium3DTile::INSTANCED_BATCHES_NODE_NAME);
		instance->add_child(batches);
		for (size_t i = 0; i < multimeshes.size(); ++i) {
			MultiMeshInstance3D* batch = memnew(MultiMeshInstance3D);
			batch->set_multimesh(multimeshes[i]);
			batch->set_cast_shadows_setting(multimeshShadows[i]);
			batches->add_child(batch);
		}
	}

	if (model != nullptr) {
		instance->add_metadata(model, model->getExtension<CesiumGltf::ExtensionModelExtStructuralMetadata>());
	}
	return instance;
}

void GodotPrepareRenderResources::free(Tile& tile, void* pLoadThreadResult, void* pMainThreadResult) noexcept
{
	// Loaded but never prepared on the main thread
	delete static_cast<TileBuildData*>(pLoadThreadResult);

	if (pMainThreadResult != nullptr) {
		// The node may already be gone (e.g. freed together with the tileset)
		Cesium3DTile* instance = get_tile_node(pMainThreadResult);
		if (instance != nullptr) {
			// Tiles out of view are detached from the tree (see Cesium3DTileset::despawn_tile)
			if (instance->is_inside_tree()) {
				instance->queue_free();
			} else {
				memdelete(instance);
			}
		}
		auto* resources = static_cast<TileRenderResources*>(pMainThreadResult);
		for (const std::string& key : resources->cacheKeys) {
			this->m_cache.release(key);
		}
		for (const auto& [picture, bytes] : resources->pictures) {
			auto users = this->m_pictureUsers.find(picture);
			if (--users->second > 0) {
				this->m_bytesCountedTwice -= bytes;
			} else {
				this->m_pictureUsers.erase(users);
			}
		}
		delete resources;
	}
}

// Raster overlays are not supported (they only came from Cesium ion); cesium-native
// never calls these unless an overlay is added to the tileset.
void GodotPrepareRenderResources::attachRasterInMainThread(const Tile&, int32_t, const CesiumRasterOverlays::RasterOverlayTile&, void*, const glm::dvec2&, const glm::dvec2&)
{
}

void GodotPrepareRenderResources::detachRasterInMainThread(const Tile&, int32_t, const CesiumRasterOverlays::RasterOverlayTile&, void*) noexcept
{
}

void* GodotPrepareRenderResources::prepareRasterInLoadThread(CesiumGltf::ImageAsset&, const std::any&)
{
	return nullptr;
}

void* GodotPrepareRenderResources::prepareRasterInMainThread(CesiumRasterOverlays::RasterOverlayTile&, void*)
{
	return nullptr;
}

void GodotPrepareRenderResources::freeRaster(const CesiumRasterOverlays::RasterOverlayTile&, void*, void*) noexcept
{
}
