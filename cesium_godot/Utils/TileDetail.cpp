#include "Utils/TileDetail.h"

#include <meshoptimizer.h>

#include <algorithm>
#include <bit>
#include <cmath>
#include <cstdint>
#include <iterator>
#include <numeric>
#include <unordered_map>

using namespace godot;

namespace {

/// What the shadow shapes may be off by at any distance (m). A texel of the sharpest sun shadow is more than 0.1 m.
constexpr float SHADOW_ERROR = 0.03f;
/// The further levels, for casters where the error is less than a pixel.
constexpr float SHADOW_LEVELS[] = { 0.1f, 0.3f, 1.0f };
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

/// Whether its vertices move (extras.motion); lamps that change, rippling water and the mouths of chimneys stay where they are.
bool moves(const TileMaterialData* material) {
	return material != nullptr && !material->motion.empty() && material->motion != "signal" && material->motion != "ripples" &&
			material->motion != "smoke" && material->motion != "steam";
}

/// Casts its own shape: a picture cuts it out, or it moves (the trunk's shadow bends with the one of its leaves).
bool is_cutout(const TileSurfaceData& surface, const std::vector<TileMaterialData>& materials) {
	const TileMaterialData* material = material_of(surface, materials);
	return !surface.feet.is_empty() || (material != nullptr && material->alphaMode == 1) || moves(material);
}

/// The indices in the order that suits the graphics card's vertex cache.
PackedInt32Array to_indices(const std::vector<uint32_t>& indices, size_t vertices) {
	PackedInt32Array out;
	out.resize(static_cast<int64_t>(indices.size()));
	meshopt_optimizeVertexCache(reinterpret_cast<uint32_t*>(out.ptrw()), indices.data(), indices.size(), vertices);
	return out;
}

/// Adds a level when it leaves out enough of the one before.
void add_level(std::vector<std::pair<float, std::vector<uint32_t>>>& levels, float error, const std::vector<uint32_t>& indices, size_t before) {
	if (!indices.empty() && (before == SIZE_MAX || indices.size() <= before * WORTH)) {
		levels.push_back({ error, indices });
	}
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

/// Simplifies a mesh to several errors, without losing any of its parts. The simplifier measures how far surfaces move, and
/// a thin plate (an awning, a sign, a balcony's floor) whose two sides have met can shrink to nothing without moving at all.
/// So each connected part is compared with the original: one that lost some of what it covers as seen along an axis keeps the triangles of the finer level.
class PartSimplifier {
public:
	PartSimplifier(const float* positions, size_t vertices, const std::vector<uint32_t>& indices) :
			m_positions(positions), m_vertices(vertices), m_original(indices), m_level(indices), m_part(vertices) {
		// Parts: connected through shared positions, whatever seams the drawn vertices have
		std::vector<uint32_t> parent(vertices);
		std::vector<uint32_t> same(vertices);
		meshopt_generateVertexRemap(same.data(), nullptr, vertices, positions, vertices, sizeof(float) * 3);
		std::iota(parent.begin(), parent.end(), 0u);
		const auto root = [&](uint32_t v) {
			while (parent[v] != v) {
				v = parent[v] = parent[parent[v]];
			}
			return v;
		};
		for (size_t i = 0; i + 2 < indices.size(); i += 3) {
			const uint32_t a = root(same[indices[i]]);
			parent[root(same[indices[i + 1]])] = a;
			parent[root(same[indices[i + 2]])] = a;
		}
		std::vector<uint32_t> number(vertices, UINT32_MAX);
		for (size_t v = 0; v < vertices; ++v) {
			uint32_t& n = number[root(same[v])];
			if (n == UINT32_MAX) {
				n = m_parts++;
			}
			m_part[v] = n;
		}
		make_boxes();
	}

	/// The next coarser level. `simplify(out, in, error)` returns how many indices it wrote.
	template <typename Simplify>
	const std::vector<uint32_t>& next(float error, Simplify simplify) {
		const std::vector<Outline> whole = outlines(m_original, error);
		std::vector<bool> open(m_parts, true); // no triangles for this level yet
		std::vector<uint32_t> level;
		level.reserve(m_level.size());
		const auto take = [&](const std::vector<uint32_t>& from, const std::vector<bool>& parts, std::vector<uint32_t>& to) {
			for (size_t i = 0; i + 2 < from.size(); i += 3) {
				if (parts[m_part[from[i]]]) {
					to.insert(to.end(), { from[i], from[i + 1], from[i + 2] });
				}
			}
		};
		// A part that does not survive this error may still have flat detail to lose with a smaller one
		for (const float share : { 1.0f, 0.25f, 0.06f }) {
			std::vector<uint32_t> rest;
			take(m_original, open, rest);
			if (rest.empty()) {
				break;
			}
			std::vector<uint32_t> coarser(rest.size());
			coarser.resize(simplify(coarser.data(), rest, error * share));
			const std::vector<Outline> now = outlines(coarser, error);
			std::vector<bool> good(m_parts);
			for (uint32_t p = 0; p < m_parts; ++p) {
				// (what is smaller than the error may disappear)
				good[p] = open[p] && (m_boxes[p].size() <= error * 2.0f || !lost_some(whole[p], now[p]));
				open[p] = open[p] && !good[p];
			}
			take(coarser, good, level);
		}
		take(m_level, open, level);
		m_level = std::move(level);
		return m_level;
	}

private:
	static constexpr int GRID = 32;
	struct Box {
		float low[3] = { INFINITY, INFINITY, INFINITY };
		float high[3] = { -INFINITY, -INFINITY, -INFINITY };
		float size() const { return std::max({ high[0] - low[0], high[1] - low[1], high[2] - low[2] }); }
	};
	/// What a part covers as seen along each axis: a bit per cell of a grid over the part.
	struct Outline {
		uint32_t rows[3][GRID] = {};
	};

	void make_boxes() {
		m_boxes.resize(m_parts);
		for (const uint32_t i : m_original) {
			Box& box = m_boxes[m_part[i]];
			for (int axis = 0; axis < 3; ++axis) {
				box.low[axis] = std::min(box.low[axis], m_positions[i * 3 + axis]);
				box.high[axis] = std::max(box.high[axis], m_positions[i * 3 + axis]);
			}
		}
	}

	float cell(const Box& box, float error) const { return std::max(box.size() / (GRID - 1), error); }

	std::vector<Outline> outlines(const std::vector<uint32_t>& indices, float error) const {
		std::vector<Outline> parts(m_parts);
		for (size_t i = 0; i + 2 < indices.size(); i += 3) {
			const uint32_t part = m_part[indices[i]];
			const Box& box = m_boxes[part];
			const float scale = 1.0f / cell(box, error);
			float a[3], u[3], v[3];
			float longest = 0.0f;
			for (int axis = 0; axis < 3; ++axis) {
				a[axis] = (m_positions[indices[i] * 3 + axis] - box.low[axis]) * scale;
				u[axis] = (m_positions[indices[i + 1] * 3 + axis] - box.low[axis]) * scale - a[axis];
				v[axis] = (m_positions[indices[i + 2] * 3 + axis] - box.low[axis]) * scale - a[axis];
				longest = std::max({ longest, std::abs(u[axis]), std::abs(v[axis]), std::abs(u[axis] - v[axis]) });
			}
			const int steps = std::max(1, static_cast<int>(std::ceil(longest)));
			for (int s = 0; s <= steps; ++s) {
				for (int t = 0; s + t <= steps; ++t) {
					int at[3];
					for (int axis = 0; axis < 3; ++axis) {
						at[axis] = std::clamp(static_cast<int>(a[axis] + (u[axis] * s + v[axis] * t) / steps), 0, GRID - 1);
					}
					for (int axis = 0; axis < 3; ++axis) {
						parts[part].rows[axis][at[(axis + 1) % 3]] |= 1u << at[(axis + 2) % 3];
					}
				}
			}
		}
		return parts;
	}

	/// Whether a twentieth or more of what the part covered is now more than a cell away from what it covers.
	static bool lost_some(const Outline& whole, const Outline& now) {
		for (int axis = 0; axis < 3; ++axis) {
			int covered = 0;
			int lost = 0;
			for (int row = 0; row < GRID; ++row) {
				uint32_t near = now.rows[axis][row] | (row > 0 ? now.rows[axis][row - 1] : 0u) | (row + 1 < GRID ? now.rows[axis][row + 1] : 0u);
				near |= near << 1 | near >> 1;
				covered += std::popcount(whole.rows[axis][row]);
				lost += std::popcount(whole.rows[axis][row] & ~near);
			}
			if (lost * 20 > covered) {
				return true;
			}
		}
		return false;
	}

	const float* m_positions;
	size_t m_vertices;
	const std::vector<uint32_t>& m_original;
	std::vector<uint32_t> m_level;
	std::vector<uint32_t> m_part; // of each vertex
	uint32_t m_parts = 0;
	std::vector<Box> m_boxes;
};

TileSurfaceData to_surface(Shape& shape) {
	TileSurfaceData surface;
	surface.shadowOnly = true;
	size_t vertices = shape.positions.size() / 3;
	if (vertices == 0) {
		return surface;
	}
	std::vector<std::pair<float, std::vector<uint32_t>>> levels;
	PartSimplifier parts(shape.positions.data(), vertices, shape.indices);
	const auto simplify = [&](uint32_t* out, const std::vector<uint32_t>& in, float error) {
		return meshopt_simplify(out, in.data(), in.size(), shape.positions.data(), vertices, sizeof(float) * 3, 0, error, OPTIONS, nullptr);
	};
	add_level(levels, SHADOW_ERROR, parts.next(SHADOW_ERROR, simplify), SIZE_MAX);
	if (levels.empty()) {
		return surface; // nothing a shadow map could show
	}
	for (const float error : SHADOW_LEVELS) {
		add_level(levels, error, parts.next(error, simplify), levels.back().second.size());
	}
	std::vector<uint32_t> joined;
	for (const auto& [error, indices] : levels) {
		joined.insert(joined.end(), indices.begin(), indices.end());
	}
	std::vector<uint32_t> place(vertices);
	const size_t used = meshopt_optimizeVertexFetchRemap(place.data(), joined.data(), joined.size(), vertices);
	surface.vertices.resize(static_cast<int64_t>(used));
	Vector3* out = surface.vertices.ptrw();
	for (size_t i = 0; i < vertices; ++i) {
		if (place[i] != UINT32_MAX) {
			out[place[i]] = Vector3(shape.positions[i * 3], shape.positions[i * 3 + 1], shape.positions[i * 3 + 2]);
		}
	}
	for (auto& [error, indices] : levels) {
		for (uint32_t& i : indices) {
			i = place[i];
		}
		const PackedInt32Array ordered = to_indices(indices, used);
		if (surface.indices.is_empty()) {
			surface.indices = ordered;
		} else {
			surface.levels.push_back({ error, ordered });
		}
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
			cutout.feet = surface.feet;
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
		const uint32_t* first = reinterpret_cast<const uint32_t*>(surface.indices.ptr());
		const std::vector<uint32_t> whole(first, first + surface.indices.size());
		PartSimplifier parts(positions.data(), vertices, whole);
		std::vector<std::pair<float, std::vector<uint32_t>>> made;
		for (const float target : DRAWN_LEVELS) {
			const std::vector<uint32_t>& level = parts.next(target, [&](uint32_t* out, const std::vector<uint32_t>& in, float error) {
				const float w = error * 0.5f;
				const float weights[5] = { w, w, w, w, w };
				return meshopt_simplifyWithAttributes(out, in.data(), in.size(), positions.data(), vertices, sizeof(float) * 3,
						attributes.data(), sizeof(float) * 5, weights, 5, nullptr, 0, error, OPTIONS, nullptr);
			});
			add_level(made, target, level, made.empty() ? whole.size() : made.back().second.size());
		}
		for (const auto& [error, indices] : made) {
			levels[s].push_back({ error * DRAWN_MARGIN, to_indices(indices, vertices) });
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
