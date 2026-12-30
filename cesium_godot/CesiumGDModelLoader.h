#ifndef CESIUM_GD_MODEL_LOADER_H
#define CESIUM_GD_MODEL_LOADER_H

#include "glm/ext/matrix_double4x4.hpp"
#include <cstdint>
#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/geometry_instance3d.hpp>
#include "godot_cpp/classes/standard_material3d.hpp"
#include <godot_cpp/templates/vector.hpp>
using namespace godot;

namespace godot {
	class MeshInstance;
}
#elif defined(CESIUM_GD_MODULE)
#include <scene/3d/visual_instance_3d.h>
#include <scene/resources/mesh.h>
class MeshInstance3D;
#endif

//Do not trust the compiler to delete this, we'll need it if REAL_T is double
#include "Utils/CesiumMathUtils.h"
#include "Utils/TileLightState.h"
#include "Utils/TileRayData.h"
#include "Utils/TileResourceCache.h"
#include <memory>
#include "CesiumGltf/Model.h"
#include <CesiumGltfReader/GltfReader.h>


#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <memory>
#include <string>
#include <unordered_set>
#include <vector>


/// The features (EXT_mesh_features, EXT_instance_features) left out of the tiles: those whose `property` in the
/// property table (EXT_structural_metadata) has one of `values`. Never changed once shared with the load workers.
struct HiddenFeatures {
	std::string property;
	std::unordered_set<std::string> values;
	bool operator==(const HiddenFeatures& other) const { return values == other.values && (values.empty() || property == other.property); }
};

/// The rows of a tile's property tables, one after the other: {property name: value (text, number or bool)}.
using TileFeatures = std::vector<Dictionary>;

/// One Godot surface: every glTF primitive (and GPU instance) that shares a
/// material and vertex layout, baked into tile-local coordinates.
struct TileSurfaceData {
	Mesh::PrimitiveType primitiveType = Mesh::PRIMITIVE_TRIANGLES;
	int32_t materialIndex = -1; // glTF material, -1 = default material
	bool hasNormals = false;
	bool hasUv0 = false;
	bool hasUv1 = false;
	bool hasColors = false;
	/// Tangents (xyzw, w = the binormal's sign, as glTF and Godot have them): read from the glTF, or computed for the
	/// surfaces whose material has a normal map (add_missing_tangents).
	bool hasTangents = false;
	PackedVector3Array vertices;
	PackedVector3Array normals;
	PackedFloat32Array tangents;
	PackedVector2Array uv0;
	PackedVector2Array uv1;
	PackedColorArray colors;
	PackedInt32Array indices;
	/// The feature of each vertex (index into TileBuildData::features, -1 = none), or empty when the surface has none.
	std::vector<int32_t> features;
	/// Light sprites (TileBuildOptions::lightSprites): a camera-facing quad per lamp of a light material, all four
	/// vertices at the lamp's centre, UV = the corner (0..1), UV2.x = the lamp's radius (m).
	bool lightSprites = false;
	/// glTF material extras.ray_only: part of the ray and collision data, never drawn. A simple stand-in for detail
	/// that is drawn instanced, which has no ray data of its own (window panes in front of the rooms of a building).
	bool rayOnly = false;
	/// Its ray data keeps the texture coordinates (materials with a land-cover class map).
	bool rayUv = false;
	/// TileMaterialData::surfaceMaterial of its material.
	std::string surfaceMaterial;
	/// Light materials that behave (TileMaterialData::behaves) and light sprites: the up direction (away from the Earth)
	/// at each vertex, 3 floats. Goes to CUSTOM0.
	PackedFloat32Array ups;
	/// Plants that move in the wind (TilePlants): the foot of the plant each vertex belongs to, in the axes of the vertices,
	/// and its height (below 0: stalks without wood), as 4 half floats. Goes to CUSTOM1. Empty: it stands still.
	PackedByteArray feet;
	/// glTF material extras.shadow_only: drawn into the shadow maps and nowhere else, and no part of the ray and collision
	/// data. It stands in for surfaces with extras.shadow_stand_in, which then cast no shadow of their own.
	bool shadowOnly = false;
	/// Coarser index lists over the same vertices, finest first, with the size (m) of what each leaves out: Godot draws the
	/// coarsest whose error is less than a pixel (mesh LOD). See TileDetail.
	struct Level {
		float error;
		PackedInt32Array indices;
	};
	std::vector<Level> levels;
};

/// Material parameters extracted from glTF (plain data, no GPU resources).
struct TileMaterialData {
	Color albedo = Color(1, 1, 1, 1); // sRGB
	int32_t baseColorImage = -1;
	bool baseColorRepeat = true;
	float metallic = 0.0f;
	float roughness = 1.0f;
	/// metallicRoughnessTexture (G = roughness, B = metallic), occlusionTexture (R; often the same image), normalTexture
	int32_t ormImage = -1;
	int32_t occlusionImage = -1;
	float occlusionStrength = 1.0f;
	int32_t normalImage = -1;
	float normalScale = 1.0f;
	Color emissive = Color(0, 0, 0, 1);
	int32_t emissiveImage = -1;
	bool unlit = false;
	int32_t alphaMode = 0; // 0 opaque, 1 mask, 2 blend
	float alphaCutoff = 0.5f;
	bool doubleSided = false;
	bool rayOnly = false; // glTF material extras.ray_only == true (see TileSurfaceData::rayOnly)
	bool shadowOnly = false; // glTF material extras.shadow_only == true (see TileSurfaceData::shadowOnly)
	bool water = false; // glTF material extras.water == true
	/// glTF material extras.cast_shadows (default true; false for water). Flat surfaces draped on the
	/// terrain (roads, water) gain nothing from casting shadows and cost a draw per shadow cascade.
	bool castShadows = true;
	/// KHR_materials_emissive_strength (1 without it): emission beyond the [0, 1] of emissiveFactor.
	float emissiveStrength = 1.0f;
	/// glTF material extras.light == true: a light fixture (e.g. airport lights), whose emission the tileset
	/// also scales by its light_emission_scale.
	bool light = false;
	/// glTF material extras.light_group: a path of names, e.g. "airport/SVQ/09-27/papi". The tileset switches lights by
	/// the start of the path (Cesium3DTileset::set_light_group_level). Kept as meta "light_group", on any material.
	std::string lightGroup;
	/// extras.light_beam [horizontal, vertical]: half angles (degrees) at which the light has fallen to half. The lamp is
	/// then a flat lens that shines along its normal. 0: it shines to all sides.
	Vector2 lightBeam;
	/// extras.light_below [r, g, b] (linear): the colour seen from below the beam's axis (a PAPI unit's red).
	bool lightTwoColours = false;
	Color lightBelow = Color(0, 0, 0, 1); // sRGB, like emissive
	/// extras.light_flash [period, on, phase] (s): the lamp is lit while (time - phase) mod period < on. x = 0: steady.
	Vector3 lightFlash;
	/// extras.light_intensity: its light compared with an ordinary runway lamp (1): how far its sprite is seen.
	float lightIntensity = 1.0f;
	/// extras.light_hours: 0 always, 1 "night", 2 "day".
	int32_t lightHours = 0;
	/// Whether its look depends on the viewer or the time: drawn by the lamp shader instead of a StandardMaterial3D.
	bool behaves() const { return light && (lightBeam.x > 0.0f || lightTwoColours || lightFlash.x > 0.0f); }
	/// glTF material extras.lit_share (0..1): a window with somebody at home, whose emission (its lit room) shows at
	/// night while more than this share of the windows is lit. Kept as meta "lit_share"; dark until NightLights lights it.
	/// Below 0: not a window of that kind.
	float litShare = -1.0f;
	/// glTF material extras.surface_material (older tilesets: extras.spain_material): what the surface is made of
	/// (an id of the tileset's materials.json, e.g. "asphalt"), for sensor simulations. Kept on the Godot material
	/// as meta "surface_material".
	std::string surfaceMaterial;
	/// Part of a plant that moves in the wind, by the name of its material (TilePlants::kind_of). Kept as meta "plant" on the
	/// material of the surfaces that know where their plant stands.
	enum Plant { PLANT_NONE = 0, PLANT_WOOD = 1, PLANT_LEAVES = 2 };
	Plant plant = PLANT_NONE;
	/// glTF material extras.landcover_class_texture (a texture index): a per-texel land-cover class map (terrain),
	/// kept on the Godot material as meta "landcover_class_texture" (an L8 texture: class id = value x 255).
	int32_t classImage = -1;
};

/// How tile materials are turned into Godot materials (main thread).
struct TileMaterialOptions {
	/// Shade materials marked KHR_materials_unlit (e.g. photo-textured terrain) so a day/night cycle can light them.
	bool ignoreUnlit = false;
	/// Replaces every surface whose glTF material has extras.water == true (null = keep the glTF material).
	Ref<Material> waterMaterial;
	/// Gets the instance ids of the light materials created, so the tileset can rescale them later.
	std::vector<uint64_t>* lightMaterials = nullptr;
	/// The state of the lights now, for the materials created (the tileset updates the ones that are there).
	const TileLightState* lightState = nullptr;
	/// One mesh (and so one multimesh) per surface of an instanced prototype: Cesium3DTileset fades tiles through
	/// material_override, the only override a multimesh has.
	bool splitPrototypes = false;
	/// The light sprites' shader (CesiumGDModelLoader::create_light_sprite_shader), held by the tileset.
	Ref<Shader> lightSpriteShader;
	/// The shader of the lamps that behave (CesiumGDModelLoader::create_light_lamp_shader), held by the tileset.
	Ref<Shader> lightLampShader;
};

/// Geometry of one glTF mesh drawn with EXT_mesh_gpu_instancing, in the mesh's
/// own frame (no instance, node or tile transform applied).
struct PrototypeData {
	/// Identity across tiles: the mesh's extras.prototype (+ prototype_version) when
	/// the tileset writes one, otherwise a hash of the baked geometry. The main thread
	/// adds the material identities to it.
	std::string key;
	std::vector<TileSurfaceData> surfaces; // materialIndex refers to TileBuildData::materials
	AABB aabb; // local bounds
	/// Its opaque surfaces cast no shadow of their own: shadow-only surfaces do (TileDetail::add_shapes).
	bool shadowShapes = false;
};

/// The instances of one prototype that fall in one square cell of the tile. One
/// MultiMeshInstance3D each, so culling works per cell rather than per tile.
struct InstanceCell {
	int32_t prototype = -1; // index into TileBuildData::prototypes
	int32_t instanceCount = 0;
	/// 12 floats per instance, MultiMesh TRANSFORM_3D layout (3x4 row-major),
	/// relative to the tile anchor in ECEF axes.
	PackedFloat32Array transforms;
	AABB aabb; // bounds of every instance, anchor-relative
};

/// Everything needed to create a tile on the main thread. Built on a worker
/// thread from a glTF model; contains no RenderingServer resources.
struct TileBuildData {
	/// ECEF position the vertices are relative to (vertices use ECEF axes).
	glm::dvec3 anchorEcef{ 0.0 };
	std::vector<TileSurfaceData> surfaces;
	std::vector<TileMaterialData> materials; // indexed like the glTF materials, then those of the shadow shapes
	/// The drawn surfaces cast no shadow of their own: shadow-only surfaces do (TileDetail::add_shapes).
	bool shadowShapes = false;
	/// Indexed like the glTF images (null if unused). Also null when the image
	/// already had a shared texture when the tile was built.
	std::vector<Ref<Image>> images;
	/// Keeps the converted images shared with the other tiles in flight.
	std::vector<TileResourceCache::PendingImagePtr> pendingImages;
	/// The decoded source of each used image (indexed like images). Images shared by
	/// several tiles (external files) are the same asset, so this is the texture's
	/// identity in the cache.
	std::vector<CesiumUtility::IntrusivePointer<CesiumGltf::ImageAsset>> imageAssets;
	std::vector<PrototypeData> prototypes;
	std::vector<InstanceCell> cells;
	/// Triangles of the tile mesh for its collision shape (tile-local, reversed winding: the tiles are wound
	/// the other way), when TileBuildOptions::collisionFaces is set. Built here so the main thread does not
	/// read the mesh back from the RenderingServer.
	PackedVector3Array collisionFaces;
	/// Ray-query data of the tile mesh, when TileBuildOptions::rayData is set.
	std::shared_ptr<const TileRayData> rayData;
	/// The tile's features, or null when it has none.
	std::shared_ptr<const TileFeatures> features;
	/// What was left out when the tile was built (null = nothing).
	std::shared_ptr<const HiddenFeatures> hidden;
};

class TileDetailCache;

struct TileBuildOptions {
	/// Draw EXT_mesh_gpu_instancing with MultiMesh (false: bake every instance into
	/// the tile mesh, as before).
	bool instancing = true;
	/// Size of the square cells instances are grouped into (m); <= 0 = one cell per
	/// prototype and tile.
	double cellSize = 96.0;
	/// Lets the worker skip converting images that already have a texture.
	const TileResourceCache* cache = nullptr;
	/// Also build TileBuildData::collisionFaces.
	bool collisionFaces = false;
	/// Also build TileBuildData::rayData.
	bool rayData = false;
	/// Adds a light sprite surface per light material surface (glTF material extras.light): one quad per lamp
	/// (connected triangles), drawn by a shader that keeps it a few pixels wide at any distance, with a glow.
	bool lightSprites = false;
	/// The features to leave out (null = none).
	std::shared_ptr<const HiddenFeatures> hidden;
	/// Shadows are cast by merged and simplified shapes instead of the drawn surfaces (TileDetail::make_shapes).
	bool shadowShapes = false;
	/// Coarser levels for the instanced models (TileDetail::make_levels).
	bool instanceLevels = false;
	/// Keeps the detail of the instanced models for the other tiles they are in (null: made for each tile).
	TileDetailCache* detailCache = nullptr;
};

class CesiumGDModelLoader {
public:
	/// The shader of the light sprites (TileBuildOptions::lightSprites).
	static Ref<Shader> create_light_sprite_shader();
	/// The shader of the lamps whose look depends on the viewer or the time (TileMaterialData::behaves).
	static Ref<Shader> create_light_lamp_shader();
	/// Sets the energy, time and extinction of a light material (the lamps' or their sprites') to `state`.
	static void update_light_material(Material* material, const TileLightState& state);

	/// Worker thread: walks the glTF scene (node hierarchy, EXT_mesh_gpu_instancing,
	/// RTC center, up axis) and bakes every primitive into tile-local float
	/// vertices, in double precision. tileTransform is the 3D Tiles tile transform.
	static std::unique_ptr<TileBuildData> build_tile_data(const CesiumGltf::Model& model, const glm::dmat4& tileTransform, const TileBuildOptions& options = {});

	/// Whether two sets of hidden features differ for a tile with these features.
	static bool hides_differently(const TileFeatures& features, const HiddenFeatures* a, const HiddenFeatures* b);

	/// How the tile meshes cast shadows: off when every drawn surface opts out (TileMaterialData::castShadows). Meshes of
	/// shadow-only surfaces have their own setting, see create_tile_meshes.
	static bool tile_mesh_casts_shadows(const TileBuildData& data);

	/// Main thread: creates the GPU resources. Godot meshes hold at most 256
	/// surfaces, so big tiles produce several meshes. Textures and materials come
	/// from (and are added to) the cache; every cache key used is appended to
	/// acquiredKeys, and must be released when the tile is freed.
	/// The meshes of shadow-only surfaces come last; shadowOnly (optional) gets, per mesh, whether it is one.
	static std::vector<Ref<ArrayMesh>> create_tile_meshes(const TileBuildData& data, const TileMaterialOptions& options, TileResourceCache& cache, std::vector<std::string>& acquiredKeys, std::vector<bool>* shadowOnly = nullptr);

	/// Main thread: one MultiMesh per instance cell (and surface, with splitPrototypes), sharing the prototype meshes
	/// (cached across tiles like the textures and materials).
	/// castShadows (optional) gets, per multimesh, how its prototype casts shadows (see TileMaterialData::castShadows and shadowOnly).
	static std::vector<Ref<MultiMesh>> create_instanced_multimeshes(const TileBuildData& data, const TileMaterialOptions& options, TileResourceCache& cache, std::vector<std::string>& acquiredKeys, std::vector<GeometryInstance3D::ShadowCastingSetting>* castShadows = nullptr);

	static glm::dmat4 apply_rtc_center(const CesiumGltf::Model& gltf, const glm::dmat4x4& rootTransform);

	static glm::dmat4 apply_gltf_up_axis_transform(const CesiumGltf::Model& model, const glm::dmat4x4& rootTransform);	

	static Error parse_gltf(const String& assetPath, CesiumGltfReader::GltfReaderResult* out);

	template<class BT>
	static inline Vector<BT> get_attribute_from_primitive(const CesiumGltf::MeshPrimitive& primitive, const CesiumGltf::Model& model, const std::string_view& attributeName, std::optional<std::function<void(BT&)>> callback = std::nullopt){

		Vector<BT> resultBuffer;
		const auto& attributeIterator = primitive.attributes.find(attributeName.data());
		if (attributeIterator == primitive.attributes.end()) {
			return Vector<BT>();
		}

		const CesiumGltf::Accessor& attrAccessor = model.accessors[attributeIterator->second];
		const CesiumGltf::BufferView& attrBufferView = model.bufferViews[attrAccessor.bufferView];
		const CesiumGltf::Buffer& attBuffer = model.buffers[attrBufferView.buffer];

		const std::byte* attrbuteData = &attBuffer.cesium.data[attrBufferView.byteOffset + attrAccessor.byteOffset];
		//If we have a double precision build, we need to account that in, as models will come with single precision attributes
#ifdef REAL_T_IS_DOUBLE
		//The destination here will be a vector of floats and then we cast that to the actual type
		constexpr size_t ATTR_SIZE = sizeof(BT) / 2;
#else

		constexpr size_t ATTR_SIZE = sizeof(BT);
#endif
		const int8_t componentSize = attrAccessor.computeByteSizeOfComponent();
		const int8_t componentCount = attrAccessor.computeNumberOfComponents();

		ERR_FAIL_COND_V_MSG((componentCount * componentSize) != ATTR_SIZE, resultBuffer, String("Attribute component length does not match template argument length"));

		int64_t stride = attrBufferView.byteStride.value_or(ATTR_SIZE);

		for (size_t i = 0; i < attrAccessor.count; ++i) {
			const std::byte* data = attrbuteData + i * stride;
			BT attribute = copy_to_buffer_type<BT>(data, ATTR_SIZE);
			if (callback) {
				(*callback)(attribute);
			}
			resultBuffer.push_back(attribute);
		}

		//Correct the attribute too
		while (primitive.mode == CesiumGltf::MeshPrimitive::Mode::TRIANGLES && resultBuffer.size() % 3 != 0) {
			resultBuffer.push_back(resultBuffer.get(resultBuffer.size() - 1)); // Duplicate the last normal
		}
		return resultBuffer;
	}

	static Error copy_material_properties(const CesiumGltf::Material& cesiumMaterial, Ref<StandardMaterial3D>& godotMaterial, const CesiumGltf::Model& modelReference);

	static Error apply_surface_to_mesh(const CesiumGltf::MeshPrimitive& meshPrimitive, Ref<ArrayMesh>& meshInstance, const Array& arrays);

private:

	static constexpr Mesh::PrimitiveType cesium_to_godot_primitive_mode(int32_t mode);

	static Vector<Vector3> generate_normals(const Vector<Vector3>& vertices, const Vector<int32_t>& indices);


	#if defined(CESIUM_GD_EXT)
	static Array generate_array_mesh_ext(const Vector<Vector3>& vertices, const Vector<int32_t>& indices, const Vector<Vector3>& normals, const Vector<Vector2>& textureCoords, const Vector<Vector2>& textureCoords2);
	#endif
	
	template<class T>
	static inline T copy_to_buffer_type(const std::byte* data, size_t attributeSize) {
#ifndef REAL_T_IS_DOUBLE
		//We can just copy as usual, real_t is float
		T attribute;
		//TODO: Check if we can just reinterpret cast here
		memcpy(&attribute, data, attributeSize);
		return attribute;
#else
		if constexpr (std::is_same<T, Vector2>::value) {
			const glm::vec2* tempAttribute = reinterpret_cast<const glm::vec2*>(data);
			Vector2 attribute = CesiumMathUtils::from_glm_vec2(*tempAttribute);
			return static_cast<T>(attribute);
		}
		else if constexpr (std::is_same<T, Vector3>::value) {
			//Vec3
			const glm::vec3* tempAttribute = reinterpret_cast<const glm::vec3*>(data);
			Vector3 attribute = CesiumMathUtils::from_glm_vec3(*tempAttribute);
			return static_cast<T>(attribute);
		}
#endif
	}

	static Vector<int32_t> get_index_buffer_from_primitive(const CesiumGltf::MeshPrimitive& primitive, const CesiumGltf::Model& model, Error* error);

	static void set_colors_and_texture(const CesiumGltf::Material& cesiumMaterial, Ref<StandardMaterial3D>& godotMaterial, const CesiumGltf::Model& modelReference);

	static Error generate_normals(Vector<Vector3>* normalBuffer, const Vector<Vector3>& vertexBuffer, const Vector<int32_t>& indexBuffer, bool flip = false);
};

#endif // !CESIUM_GD_MODEL_LOADER_H
