#include "CesiumGDModelLoader.h"
#include "Loader/TileFeatureReader.h"
#include "Loader/TileGeometry.h"
#include "Loader/TileImages.h"
#include "Loader/TileLights.h"
#include "Loader/TileMaterialReader.h"
#include "Loader/TileNightData.h"
#include "Utils/TileDetail.h"
#include "Utils/TilePlants.h"

#include <map>
#include <tuple>

// The worker half of the loader: from a glTF to plain data. Loader/TileMeshes.cpp makes the nodes' resources of it.

using namespace tile_loader;

namespace {

struct PrimitiveInstance {
	const MeshPrimitive* primitive;
	glm::dmat4 transform; // glTF local -> ECEF
	int32_t feature = -1; // of the instance (-1: the vertices' own)
};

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
			key += "a" + std::to_string(m.alphaMode) + (m.castShadows ? "c" : "") + (m.shadowOnly ? "o" : "") + (m.doubleSided || m.behaves() ? "d" : "") + (m.light ? "l" : "") + (m.motion.empty() ? "" : "m" + m.motion) + (surface.feet.is_empty() ? "" : "p");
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
	std::vector<bool> facades(model.images.size(), false);
	for (const TileMaterialData& material : data->materials) {
		if (is_facade(material)) {
			facades[material.baseColorImage] = true;
		}
	}
	data->glass.resize(model.images.size());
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
			if (facades[i]) {
				data->glass[i] = find_glass(data->images[i]);
			}
		} else if (!options.cache->is_image_cached(image.pAsset.get())) {
			data->pendingImages.push_back(options.cache->pending_image(image.pAsset.get(), [&] { return to_godot_image(*image.pAsset); }));
			TileResourceCache::PendingImage& pending = *data->pendingImages.back();
			data->images[i] = pending.image;
			if (facades[i]) {
				std::call_once(pending.glassOnce, [&] { pending.glass = find_glass(pending.image); });
				data->glass[i] = pending.glass;
			}
		}
	}

	std::vector<uint32_t> indices;
	for (const PrimitiveInstance& p : primitives) {
		bake_primitive(model, *p.primitive, toAnchor * p.transform, data->surfaces, indices, tables, p.feature);
	}

	std::unordered_map<int32_t, Ref<Image>> classImages;
	for (TileSurfaceData& surface : data->surfaces) {
		if (surface.materialIndex >= 0) {
			const TileMaterialData& material = data->materials[surface.materialIndex];
			surface.rayOnly = material.rayOnly;
			surface.shadowOnly = material.shadowOnly;
			surface.rayUv = material.classImage >= 0 && surface.hasUv0;
			surface.surfaceMaterial = material.surfaceMaterial;
			if (surface.rayUv && options.rayData) {
				Ref<Image>& classes = classImages[material.classImage];
				if (classes.is_null() && data->imageAssets[material.classImage] != nullptr) {
					classes = to_class_image(*data->imageAssets[material.classImage]);
				}
				surface.classImage = classes;
			}
		}
	}
	add_missing_tangents(data->materials, data->surfaces);
	const bool onEarth = glm::length(data->anchorEcef) > 1.0e5;
	const glm::dvec3 upAtAnchor = onEarth ? CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(data->anchorEcef) : glm::dvec3(0.0, 1.0, 0.0);
	const Vector3 up(upAtAnchor.x, upAtAnchor.y, upAtAnchor.z);
	if (onEarth) {
		TilePlants::mark_merged(data->surfaces, data->materials, up);
	}
	measure_lamps(data->surfaces, up);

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
		for (TileSurfaceData& surface : prototype.surfaces) {
			if (surface.materialIndex >= 0) {
				surface.surfaceMaterial = data->materials[surface.materialIndex].surfaceMaterial;
			}
		}
		add_missing_tangents(data->materials, prototype.surfaces);
		measure_lamps(prototype.surfaces, Vector3(0, 1, 0)); // (instanced models stand upright in their own frame)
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

bool CesiumGDModelLoader::hides_differently(const TileFeatures& features, const HiddenFeatures* a, const HiddenFeatures* b) {
	auto hides = [](const HiddenFeatures* hidden, const Dictionary& row) {
		return hidden != nullptr && !hidden->values.empty() && hidden->values.count(feature_value(row, String::utf8(hidden->property.c_str()))) != 0;
	};
	return std::any_of(features.begin(), features.end(), [&](const Dictionary& row) { return hides(a, row) != hides(b, row); });
}
