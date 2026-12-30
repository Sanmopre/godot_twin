#ifndef CESIUM_GD_TILESET_H
#define CESIUM_GD_TILESET_H

#if defined(CESIUM_GD_MODULE)
#include "scene/3d/node_3d.h"
#elif defined(CESIUM_GD_EXT)
#include "godot_cpp/core/property_info.hpp"
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/material.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>
using namespace godot;
#endif

#include "Cesium3DTilesSelection/Tileset.h"
#include "Cesium3DTilesSelection/Tile.h"
#include "CesiumGDModelLoader.h"
#include <atomic>
#include <future>
#include <unordered_set>
#include <memory>
#include "Utils/TileLightState.h"
#include "Utils/TileRayTree.h"
#include "Models/TileFader.h"

class RemoteAssetAccessor;
class GodotPrepareRenderResources;


namespace Cesium3DTilesSelection {
	class Tileset;
	class Tile;
	class TilesetExternals;
}

class OpaqueTilesetOptions;


class CesiumGeoreference;

class Cesium3DTile;

enum class EBoundingType {
	None,
	Sphere,
	Box,
	Region,
	RegionWithLooseFittingHeights,
	CellVolume,
	CylinderRegion
};

class Cesium3DTileset : public Node3D
{
	GDCLASS(Cesium3DTileset, Node3D)

public:
	Cesium3DTileset();
	~Cesium3DTileset();
#pragma region Public Editor Methods

	void set_maximum_screen_space_error(real_t error);

	real_t get_maximum_screen_space_error() const;
	
	void set_maximum_simultaneous_tile_loads(uint32_t count);

	uint32_t get_maximum_simultaneous_tile_loads() const;

	void set_preload_ancestors(bool preload);

	bool get_preload_ancestors() const;

	void set_preload_siblings(bool preload);

	bool get_preload_siblings() const;

	void set_loading_descendant_limit(uint32_t limit);

	uint32_t get_loading_descendant_limit() const;

	void set_forbid_holes(bool forbidHoles);

	bool get_forbid_holes() const;

	void set_enable_frustum_culling(bool enable);
	bool get_enable_frustum_culling() const;

	void set_enable_fog_culling(bool enable);
	bool get_enable_fog_culling() const;

	void set_maximum_cached_megabytes(int64_t megabytes);
	int64_t get_maximum_cached_megabytes() const;

	void set_url(const String& url);

	const String& get_url() const;

	/// Folder for the tiles of a tileset from the web; empty: nothing is kept on disk. Read when the tileset loads.
	void set_disk_cache_path(const String& path) { this->m_diskCachePath = path; }
	const String& get_disk_cache_path() const { return this->m_diskCachePath; }
	void set_disk_cache_megabytes(int64_t megabytes) { this->m_diskCacheMegabytes = megabytes; }
	int64_t get_disk_cache_megabytes() const { return this->m_diskCacheMegabytes; }
	void set_disk_cache_check_hours(double hours) { this->m_diskCacheCheckHours = hours; }
	double get_disk_cache_check_hours() const { return this->m_diskCacheCheckHours; }

	/// Downloads and cache of a tileset from the web; empty for a local one.
	Dictionary get_stream_stats() const;

	/// @brief What the loaded tiles (shown or kept for later) hold in main memory: tiles, gltf_buffer_bytes, gltf_image_bytes
	/// (each picture once), ray_bytes, and counted_bytes, what maximum_cached_megabytes is compared with. Godot's own memory and that of the graphics card are not in it.
	Dictionary get_memory_stats() const;

	void set_generate_missing_normals_smooth(bool shouldGenerate);

	bool get_generate_missing_normals_smooth() const;

	
	void set_create_physics_meshes(bool shouldCreate);

	bool get_create_physics_meshes() const;
	/// Build ray-query data for the tile meshes on the load workers, for raycast(). Unlike the physics
	/// meshes, it costs the main thread nothing when tiles load.
	void set_build_ray_data(bool build);
	bool get_build_ray_data() const;
	/// First hit of the segment from -> to (global coordinates) with the tiles shown now (with ray data),
	/// skipping the tiles in `exclude`. {position, normal, node (the MeshInstance3D), surface (of node's mesh),
	/// tile, surface_material (what it is made of, glTF material extras.surface_material, or ""), uv (the texture
	/// coordinate there, only where the material has a land-cover class map), landcover_class (the class of that map there), feature (the property table's row of what was hit, e.g. a building's name and height; {} without one)}
	/// or {} for no hit.
	Dictionary raycast(const Vector3& from, const Vector3& to, const Array& exclude);

	/// What the tiles bring along for the lights at night (Loader/TileNightData.h), for pictures and meshes without it.
	/// find_glass: {share: of the picture that is window panes, mask: Image or null}. find_lamps: {bounds: AABB, pieces: six
	/// numbers for each piece of the mesh, its middle and its size along x, up and z}.
	static Dictionary find_glass(const Ref<Image>& picture);
	static Dictionary find_lamps(const PackedVector3Array& vertices, const PackedInt32Array& indices, const Vector3& up);

	/// Leaves features out of the tiles, e.g. single buildings: those whose property `hidden_features_property` has one
	/// of these values. They are neither drawn nor hit by rays or collisions, and cast no shadow. The tiles loaded
	/// already are built again on the load workers and change together a few frames later (is_hiding_features).
	void set_hidden_features(const PackedStringArray& values);
	PackedStringArray get_hidden_features() const;
	void set_hidden_features_property(const String& property);
	String get_hidden_features_property() const;
	/// True while loaded tiles still show the hidden features of before the last change.
	bool is_hiding_features() const { return this->m_hiddenDirty || !this->m_rebuilds.empty(); }
	/// The features hidden now (load workers too); null = none ever were.
	std::shared_ptr<const HiddenFeatures> hidden_features() const { return std::atomic_load(&this->m_hidden); }
	/// A tile was created that was built with other hidden features than those of now (main thread).
	void hidden_features_outdated() { this->m_hiddenDirty = true; }

	void set_ignore_khr_materials_unlit(bool ignore);

	bool get_ignore_khr_materials_unlit() const;

	enum InstancingMode {
		INSTANCING_MULTIMESH = 0, // one shared mesh per model, MultiMesh per cell
		INSTANCING_FLATTEN = 1, // bake every instance into the tile mesh
	};

	/// Read on worker threads too; applies to tiles loaded after the change.
	void set_instancing_mode(int32_t mode);
	int32_t get_instancing_mode() const;

	void set_instancing_cell_size(double size);
	double get_instancing_cell_size() const;
	/// Shadows are cast by merged, simplified copies of the opaque geometry (off by at most 3 cm close by, and by less than
	/// a pixel in the distance) instead of by each drawn surface: far fewer triangles and draws (tiles loaded after a change).
	void set_shadow_shapes(bool enabled);
	bool get_shadow_shapes() const;
	/// Detailed instanced models get coarser levels (Godot's mesh LODs), used where they are off by less than half a pixel
	/// (tiles loaded after a change).
	void set_instance_levels(bool enabled);
	bool get_instance_levels() const;

	/// Material for surfaces whose glTF material has extras.water == true. Applies to
	/// tiles loaded after the change.
	void set_water_material(const Ref<Material>& material);
	Ref<Material> get_water_material() const;
	/// Multiplies the emission of light materials (glTF material extras.light, e.g. airport lights) on top of
	/// their KHR_materials_emissive_strength. Applies to the lights loaded already too, e.g. for a night boost.
	void set_light_emission_scale(double scale);
	double get_light_emission_scale() const;
	/// Brightness (0 = off, 1 = full) of the lights whose glTF extras.light_group is `group` or starts with "group/";
	/// the longest group set decides. Applies to the lights loaded already and to those of tiles still to come.
	void set_light_group_level(const String& group, double level);
	double get_light_group_level(const String& group) const;
	/// Forgets the levels set: everything on.
	void clear_light_group_levels();
	/// The levels set: group -> level.
	Dictionary get_light_group_levels() const;
	/// The groups of the lights loaded now, sorted.
	PackedStringArray get_light_groups() const;
	/// 0 by day .. 1 at night, for the lights with extras.light_hours; the time (s) of the flashing ones; and the
	/// extinction (1/m) of the air between the lights and the camera. NightLights sets them every frame.
	void update_lights(double night, double flash_time, double extinction);
	/// Draws each lamp of a light material also as a sprite at least a few pixels wide (tiles loaded after a change).
	void set_light_sprites(bool enabled);
	bool get_light_sprites() const;
	/// Seconds that a change between levels of detail takes (0 = the tiles switch at once): the new tiles appear pixel by
	/// pixel over the old ones. Tiles that come into view or leave it are not faded. Set it before the tileset loads:
	/// repeated pieces of tiles loaded while it was 0 switch at once.
	void set_lod_fade_seconds(double seconds);
	double get_lod_fade_seconds() const;
	/// Instance ids of the light materials created (main thread; freed ones are dropped on rescale).
	std::vector<uint64_t>& light_materials() { return m_lightMaterials; }
	/// The light sprites' shader, created on first use (main thread).
	Ref<Shader> light_sprite_shader();
	/// The shader of the lamps that depend on the viewer or the time, created on first use (main thread).
	Ref<Shader> light_lamp_shader();
	const TileLightState& light_state() const { return m_lightState; }

#pragma endregion

	/// Selects and shows tiles for one camera (the viewport's current camera FOV, placed at
	/// the georeference origin when georeferenced).
	void update_tileset(const Transform3D& cameraTransform);

	/// Selects and shows tiles for several cameras at once (Array of Camera3D): each camera's
	/// own position, orientation, projection (perspective or off-axis frustum) and viewport
	/// size. The tiles shown are those needed by any of them. Call once per frame.
	void update_tileset_views(const Array& cameras);

	/// Timings (ms) and counts of the last update_tileset call, for profiling:
	/// view_ms (traversal), load_ms (loadTiles: main-thread tile creation and unloading),
	/// nodes_ms (showing/hiding tile nodes), origin_ms (last origin shift),
	/// tiles_rendered, tiles_created (tiles prepared on the main thread), load_queue.
	Dictionary get_frame_stats() const;

	/// Called by GodotPrepareRenderResources (main thread) per created tile.
	/// Main-thread creation of one tile: total, and its parts (meshes, multimeshes, collision).
	void count_tile_created(double milliseconds, double meshMs = 0.0, double multimeshMs = 0.0, double collisionMs = 0.0);

	void set_debug_boundig_volumes_func(const Callable& onTileDrawn);
	
	/// True once everything a view of this tileset needed has been loaded, for the first time.
	bool is_initial_loading_finished() const;


	/// The tiles in the scene now, those that are fading out too. tile_shown and tile_hidden tell of every change.
	TypedArray<Cesium3DTile> get_shown_tiles() const;
	/// A number that changes whenever other tiles are shown (or one of them is replaced or moved).
	int64_t get_tiles_revision() const { return static_cast<int64_t>(this->m_tilesRevision); }
	void tiles_changed() { this->m_tilesRevision++; }
	/// Waits at most `seconds` for the tiles that were loading when their tileset went (when the extension ends).
	static void finish_retired(double seconds);

	bool is_georeferenced(CesiumGeoreference** outRef) const;

	void move_origin(const glm::dvec3& ecefOrigin);

	void set_for_each_tile_func(const Callable& onTileFunc);

	CesiumGeoreference* get_georeference_node() const;
	
	void _enter_tree() override;
	void _exit_tree() override;

	PackedStringArray _get_configuration_warnings() const override;

private:
	void ensure_tileset_loaded(bool isGeoreferenced);
	void select_tiles(const std::vector<Cesium3DTilesSelection::ViewState>& views);

	/// Takes all tiles away and forgets the tileset; the next update loads the one at `url`.
	void unload_tileset();
	/// The part of it that needs no node: what is loading finishes elsewhere (finish_retired).
	void release_tileset();

	void load_tileset();

	Cesium3DTilesSelection::TilesetExternals create_tileset_externals(const String& url);

	/// Set while the tileset comes from the web.
	std::shared_ptr<RemoteAssetAccessor> m_remoteAccessor;
	String m_diskCachePath = "user://tile_cache";
	int64_t m_diskCacheMegabytes = 10240;
	double m_diskCacheCheckHours = 24.0;

	/// Shows the tile's node (adds it to the tree). Returns false if the tile has no node yet.
	bool render_tile_as_node(const Cesium3DTilesSelection::Tile& tile);

	void despawn_tile(const Cesium3DTilesSelection::Tile& tile);

	/// Every tile enters and leaves the scene through these two: they tell the others (tile_shown, tile_hidden).
	void show_tile(Cesium3DTile* node, const Cesium3DTilesSelection::Tile& tile);
	void hide_tile(Cesium3DTile* node);
	/// The ECEF position of the tileset space's (0, 0, 0).
	glm::dvec3 tiles_origin() const;

	
	std::unique_ptr<Cesium3DTilesSelection::Tileset> m_activeTileset = nullptr;


	std::unique_ptr<OpaqueTilesetOptions> m_tilesetConfig;

	bool m_createPhysicsMeshes = true;
	bool m_buildRayData = false;
	/// Counts the changes of the tiles shown; the ray tree is built again at the first raycast after one.
	uint64_t m_tilesRevision = 0;
	uint64_t m_rayTreeRevision = UINT64_MAX;
	TileRayTree m_rayTree;
	void update_ray_tree();

	String m_hiddenProperty = "ref";
	PackedStringArray m_hiddenValues;
	std::shared_ptr<const HiddenFeatures> m_hidden;
	bool m_hiddenDirty = false;
	void hidden_features_changed();
	/// A loaded tile being built again without the hidden features. It holds the tile, so its content stays.
	struct TileRebuild {
		CesiumUtility::IntrusivePointer<const Cesium3DTilesSelection::Tile> tile;
		std::future<std::unique_ptr<TileBuildData>> data;
	};
	std::vector<TileRebuild> m_rebuilds;
	std::shared_ptr<GodotPrepareRenderResources> m_renderResources;
	/// Starts the rebuilds that are due, and swaps the tiles in once all of them are done.
	void update_hidden_features();
	void cancel_rebuilds();

	bool m_ignoreKhrMaterialsUnlit = false;

	std::atomic<int32_t> m_instancingMode{ INSTANCING_MULTIMESH };

	std::atomic<double> m_instancingCellSize{ 0.0 };
	std::atomic<bool> m_shadowShapes{ true };
	std::atomic<bool> m_instanceLevels{ true };

	Ref<Material> m_waterMaterial;
	TileLightState m_lightState;
	bool m_lightSprites = true;
	double m_lodFadeSeconds = 0.0;
	TileFader m_fader;
	/// Shows the change from the tiles of the last selection to those of this one (m_shownTiles and `gone`).
	void fade_changes(const std::unordered_set<const Cesium3DTilesSelection::Tile*>& before, const std::vector<const Cesium3DTilesSelection::Tile*>& gone);
	static Cesium3DTile* node_of(const Cesium3DTilesSelection::Tile& tile);
	Ref<Shader> m_lightSpriteShader;
	Ref<Shader> m_lightLampShader;
	/// Brings the loaded light materials up to m_lightState; `flashingOnly`: only the time of the flashing ones changed.
	void refresh_lights(bool flashingOnly = false);
	std::vector<uint64_t> m_lightMaterials;

	String m_url{};


	bool m_initialLoadingFinished;

	// Last reported traversal stats: rendered, visited, culled
	uint32_t m_lastStats[3] = { UINT32_MAX, UINT32_MAX, UINT32_MAX };
	/// Tiles whose node was shown by the last selection. A tile that stays selected needs no work: it leaves the
	/// render list (and so this set) before cesium-native can unload it, and is despawned through tilesFadingOut.
	std::unordered_set<const Cesium3DTilesSelection::Tile*> m_shownTiles;
	std::unordered_set<const Cesium3DTilesSelection::Tile*> m_shownScratch;

	struct FrameStats {
		double viewMs = 0.0;
		double loadMs = 0.0;
		double nodesMs = 0.0;
		double originMs = 0.0;
		double createMs = 0.0;
		double meshMs = 0.0;
		double multimeshMs = 0.0;
		double collisionMs = 0.0;
		double maxTileMs = 0.0; // the slowest single tile
		int64_t tilesRendered = 0;
		int64_t tilesCreated = 0;
		int64_t loadQueue = 0;
	};
	FrameStats m_frameStats;
	FrameStats m_pendingStats; // tiles created during the current loadTiles


	CesiumGeoreference* m_georeference = nullptr;


	Callable m_debugVolumesFunction;

	Callable m_forEachTileFunction;
protected:
	static void _bind_methods();
};

#endif
