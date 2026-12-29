#include "Utils/TileDetail.h"

#include <meshoptimizer.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <iterator>
#include <unordered_map>

using namespace godot;

namespace {

/// What the shadow shapes may be off by at any distance (m). A texel of the sharpest sun shadow is more than 0.1 m.
constexpr float SHADOW_ERROR = 0.03f;
/// The further levels, for casters where the error is less than a pixel.
constexpr float SHADOW_LEVELS[] = { 0.1f, 0.3f, 1.0f, 3.0f };
constexpr float DRAWN_LEVELS[] = { 0.01f, 0.03f, 0.1f, 0.3f };
/// Levels are drawn where their error is less than 1 / this of a pixel: thin bars get lighter before they are a pixel wide.
constexpr float DRAWN_MARGIN = 2.0f;
/// A level is worth its memory when it leaves out this share of the triangles of the one before.
constexpr double WORTH = 0.75;
constexpr int64_t SIMPLE_TRIANGLES = 64;
constexpr unsigned int OPTIONS = meshopt_SimplifyErrorAbsolute | meshopt_SimplifyPrune;

const TileMaterialData* material_of(const TileSurfaceData& surface, const std::vector<TileMaterialData>& materials) {
	return surface.materialIndex >= 0 && surface.materialIndex < static_cast<int32_t>(materials.size()) ? &materials[surface.materialIndex] : nullptr;
}

bool casts(const TileSurfaceData& surface, const std::vector<TileMaterialData>& materials) {
	const TileMaterialData* material = material_of(surface, materials);
	// (a shadow-only surface is somebody's stand-in already; blended surfaces are never in the shadow maps)
	return surface.primitiveType == Mesh::PRIMITIVE_TRIANGLES && !surface.lightSprites && !surface.rayOnly && !surface.indices.is_empty() &&
			(material == nullptr || (material->castShadows && !material->shadowOnly && !material->rayOnly && !material->water && material->alphaMode != 2));
}

bool is_cutout(const TileSurfaceData& surface, const std::vector<TileMaterialData>& materials) {
	const TileMaterialData* material = material_of(surface, materials);
	return material != nullptr && material->alphaMode == 1;
}

PackedInt32Array to_indices(const std::vector<uint32_t>& indices, size_t count) {
	PackedInt32Array out;
	out.resize(static_cast<int64_t>(count));
	std::copy_n(indices.data(), count, reinterpret_cast<uint32_t*>(out.ptrw()));
	return out;
}

/// Positions and triangles, vertices at the same millimetre joined whatever surface they come from.
struct Shape {
	std::vector<float> positions;
	std::vector<uint32_t> indices;

	void add(const TileSurfaceData& surface) {
		const Vector3* v = surface.vertices.ptr();
		std::vector<uint32_t> joined(static_cast<size_t>(surface.vertices.size()));
		for (size_t i = 0; i < joined.size(); ++i) {
			const Key key{ std::llround(v[i].x * 1000.0), std::llround(v[i].y * 1000.0), std::llround(v[i].z * 1000.0) };
			auto [it, added] = m_at.try_emplace(key, static_cast<uint32_t>(positions.size() / 3));
			if (added) {
				positions.insert(positions.end(), { static_cast<float>(v[i].x), static_cast<float>(v[i].y), static_cast<float>(v[i].z) });
			}
			joined[i] = it->second;
		}
		const int32_t* idx = surface.indices.ptr();
		for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
			const uint32_t a = joined[idx[i]], b = joined[idx[i + 1]], c = joined[idx[i + 2]];
			if (a != b && b != c && c != a) {
				indices.insert(indices.end(), { a, b, c });
			}
		}
	}

private:
	struct Key {
		int64_t x, y, z;
		bool operator==(const Key& o) const { return x == o.x && y == o.y && z == o.z; }
	};
	struct Hash {
		size_t operator()(const Key& k) const { return static_cast<size_t>((k.x * 73856093LL) ^ (k.y * 19349663LL) ^ (k.z * 83492791LL)); }
	};
	std::unordered_map<Key, uint32_t, Hash> m_at;
};

TileSurfaceData to_surface(Shape& shape) {
	TileSurfaceData surface;
	surface.shadowOnly = true;
	size_t vertices = shape.positions.size() / 3;
	std::vector<uint32_t> level(shape.indices.size());
	const size_t count = vertices == 0 ? 0 : meshopt_simplify(level.data(), shape.indices.data(), shape.indices.size(), shape.positions.data(), vertices, sizeof(float) * 3, 0, SHADOW_ERROR, OPTIONS, nullptr);
	if (count == 0) {
		return surface; // nothing a shadow map could show
	}
	level.resize(count);
	meshopt_optimizeVertexCache(level.data(), level.data(), count, vertices);
	std::vector<float> used(shape.positions.size());
	vertices = meshopt_optimizeVertexFetch(used.data(), level.data(), count, shape.positions.data(), vertices, sizeof(float) * 3);
	surface.vertices.resize(static_cast<int64_t>(vertices));
	Vector3* out = surface.vertices.ptrw();
	for (size_t i = 0; i < vertices; ++i) {
		out[i] = Vector3(used[i * 3], used[i * 3 + 1], used[i * 3 + 2]);
	}
	surface.indices = to_indices(level, count);
	// Each level from the one before: much faster than from the start, and the errors add up to little more than the last
	float error = SHADOW_ERROR;
	std::vector<uint32_t> coarser(count);
	for (const float target : SHADOW_LEVELS) {
		const size_t n = meshopt_simplify(coarser.data(), level.data(), level.size(), used.data(), vertices, sizeof(float) * 3, 0, target, OPTIONS, nullptr);
		if (n == 0) {
			break;
		}
		if (n > level.size() * WORTH) {
			continue;
		}
		error += target;
		level.assign(coarser.begin(), coarser.begin() + n);
		std::vector<uint32_t> ordered(n);
		meshopt_optimizeVertexCache(ordered.data(), level.data(), n, vertices);
		surface.levels.push_back({ error, to_indices(ordered, n) });
	}
	return surface;
}

} // namespace

TileDetail::ShadowShapes TileDetail::make_shapes(const std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials) {
	ShadowShapes result;
	int64_t opaque = 0;
	int64_t triangles = 0;
	for (const TileSurfaceData& surface : surfaces) {
		if (casts(surface, materials) && !is_cutout(surface, materials)) {
			opaque++;
			triangles += surface.indices.size() / 3;
		}
	}
	if (opaque == 0 || (opaque == 1 && triangles <= SIMPLE_TRIANGLES)) {
		return result;
	}
	Shape shapes[2];
	for (const TileSurfaceData& surface : surfaces) {
		if (casts(surface, materials) && !is_cutout(surface, materials)) {
			const TileMaterialData* material = material_of(surface, materials);
			// (the shader of the lamps that behave draws both sides)
			shapes[material != nullptr && (material->doubleSided || material->behaves()) ? 1 : 0].add(surface);
		}
	}
	result.used = true;
	result.sides[0] = to_surface(shapes[0]);
	result.sides[1] = to_surface(shapes[1]);
	return result;
}

bool TileDetail::add_shapes(const ShadowShapes& shapes, std::vector<TileSurfaceData>& surfaces, std::vector<TileMaterialData>& materials) {
	if (!shapes.used) {
		return false;
	}
	std::vector<TileSurfaceData> added;
	for (const TileSurfaceData& surface : surfaces) {
		if (casts(surface, materials) && is_cutout(surface, materials)) {
			TileSurfaceData cutout;
			cutout.materialIndex = surface.materialIndex;
			cutout.shadowOnly = true;
			cutout.vertices = surface.vertices;
			cutout.indices = surface.indices;
			cutout.hasUv0 = surface.hasUv0;
			cutout.uv0 = surface.uv0;
			cutout.hasColors = surface.hasColors; // (their alpha counts)
			cutout.colors = surface.colors;
			added.push_back(std::move(cutout));
		}
	}
	for (int side = 0; side < 2; ++side) {
		if (shapes.sides[side].indices.is_empty()) {
			continue;
		}
		added.push_back(shapes.sides[side]);
		added.back().materialIndex = static_cast<int32_t>(materials.size());
		TileMaterialData material;
		material.doubleSided = side == 1;
		material.shadowOnly = true;
		materials.push_back(material);
	}
	std::move(added.begin(), added.end(), std::back_inserter(surfaces));
	return true;
}

std::vector<std::vector<TileSurfaceData::Level>> TileDetail::make_levels(const std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials) {
	std::vector<std::vector<TileSurfaceData::Level>> levels(surfaces.size());
	for (size_t s = 0; s < surfaces.size(); ++s) {
		const TileSurfaceData& surface = surfaces[s];
		const TileMaterialData* material = material_of(surface, materials);
		if (surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES || surface.lightSprites || surface.rayOnly || surface.indices.size() / 3 <= SIMPLE_TRIANGLES ||
				(material != nullptr && (material->alphaMode != 0 || material->water || material->light))) {
			continue;
		}
		const size_t vertices = static_cast<size_t>(surface.vertices.size());
		std::vector<float> positions(vertices * 3);
		std::vector<float> attributes(vertices * 5, 0.0f); // normal, texture coordinates
		for (size_t i = 0; i < vertices; ++i) {
			const Vector3& v = surface.vertices.ptr()[i];
			positions[i * 3] = static_cast<float>(v.x);
			positions[i * 3 + 1] = static_cast<float>(v.y);
			positions[i * 3 + 2] = static_cast<float>(v.z);
			if (surface.hasNormals) {
				const Vector3& n = surface.normals.ptr()[i];
				attributes[i * 5] = static_cast<float>(n.x);
				attributes[i * 5 + 1] = static_cast<float>(n.y);
				attributes[i * 5 + 2] = static_cast<float>(n.z);
			}
			if (surface.hasUv0) {
				attributes[i * 5 + 3] = static_cast<float>(surface.uv0.ptr()[i].x);
				attributes[i * 5 + 4] = static_cast<float>(surface.uv0.ptr()[i].y);
			}
		}
		std::vector<uint32_t> level(static_cast<size_t>(surface.indices.size()));
		std::copy_n(reinterpret_cast<const uint32_t*>(surface.indices.ptr()), level.size(), level.data());
		std::vector<uint32_t> coarser(level.size());
		float error = 0.0f;
		for (const float target : DRAWN_LEVELS) {
			const float w = target * 0.5f;
			const float weights[5] = { w, w, w, w, w };
			const size_t n = meshopt_simplifyWithAttributes(coarser.data(), level.data(), level.size(), positions.data(), vertices, sizeof(float) * 3,
					attributes.data(), sizeof(float) * 5, weights, 5, nullptr, 0, target, OPTIONS, nullptr);
			if (n == 0) {
				break;
			}
			if (n > level.size() * WORTH) {
				continue;
			}
			error += target;
			level.assign(coarser.begin(), coarser.begin() + n);
			std::vector<uint32_t> ordered(n);
			meshopt_optimizeVertexCache(ordered.data(), level.data(), n, vertices);
			levels[s].push_back({ error * DRAWN_MARGIN, to_indices(ordered, n) });
		}
	}
	return levels;
}

std::shared_ptr<const TileDetail> TileDetailCache::get(const std::string& key, const std::function<TileDetail()>& make) {
	std::shared_ptr<Entry> entry;
	{
		std::lock_guard<std::mutex> lock(m_mutex);
		if (m_entries.size() >= 4096 && m_entries.count(key) == 0) {
			m_entries.clear(); // (those in use live on with their users)
		}
		std::shared_ptr<Entry>& slot = m_entries[key];
		if (slot == nullptr) {
			slot = std::make_shared<Entry>();
		}
		entry = slot;
	}
	std::call_once(entry->once, [&] { entry->detail = std::make_shared<const TileDetail>(make()); });
	return entry->detail;
}
