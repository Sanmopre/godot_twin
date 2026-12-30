#include "Utils/TilePlants.h"

#include <glm/gtc/packing.hpp>

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <numeric>
#include <unordered_map>

using namespace godot;

namespace {

/// Shorter pieces of bark are twigs, never trunks (m).
constexpr float SHORTEST_TRUNK = 0.8f;
/// A piece that begins this much higher than a trunk nearby (plus the slope of the ground) is one of its boughs (m).
constexpr float LOWEST_BOUGH = 0.5f;
constexpr float STEEPEST_GROUND = 0.25f;
/// How far a crown reaches from its trunk at most, and leaves from the bark they grow on (m).
constexpr float WIDEST_CROWN = 9.0f;
constexpr float CELL = 0.6f;

struct Cell {
	int64_t x, y, z;
	bool operator==(const Cell& o) const { return x == o.x && y == o.y && z == o.z; }
};
struct Hash {
	size_t operator()(const Cell& k) const { return static_cast<size_t>((k.x * 73856093LL) ^ (k.y * 19349663LL) ^ (k.z * 83492791LL)); }
};

Cell cell_of(const Vector3& v, float size) {
	return { static_cast<int64_t>(std::floor(v.x / size)), static_cast<int64_t>(std::floor(v.y / size)), static_cast<int64_t>(std::floor(v.z / size)) };
}

TileMaterialData::Plant kind_of_surface(const TileSurfaceData& surface, const std::vector<TileMaterialData>& materials) {
	const int32_t m = surface.materialIndex;
	return m >= 0 && m < static_cast<int32_t>(materials.size()) && surface.primitiveType == Mesh::PRIMITIVE_TRIANGLES && !surface.lightSprites && !surface.rayOnly
			? materials[m].plant
			: TileMaterialData::PLANT_NONE;
}

/// The number of the connected piece each vertex belongs to; vertices at the same millimetre are one.
std::vector<uint32_t> pieces_of(const TileSurfaceData& surface, uint32_t& count) {
	const size_t n = static_cast<size_t>(surface.vertices.size());
	const Vector3* v = surface.vertices.ptr();
	std::vector<uint32_t> parent(n);
	std::unordered_map<Cell, uint32_t, Hash> at;
	at.reserve(n);
	for (size_t i = 0; i < n; ++i) {
		parent[i] = at.try_emplace(cell_of(v[i] + Vector3(0.0005f, 0.0005f, 0.0005f), 0.001f), static_cast<uint32_t>(i)).first->second;
	}
	const auto root = [&](uint32_t i) {
		while (parent[i] != i) {
			i = parent[i] = parent[parent[i]];
		}
		return i;
	};
	const int32_t* idx = surface.indices.ptr();
	for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
		const uint32_t a = root(idx[i]);
		parent[root(idx[i + 1])] = a;
		parent[root(idx[i + 2])] = a;
	}
	std::vector<uint32_t> number(n, UINT32_MAX);
	std::vector<uint32_t> piece(n);
	count = 0;
	for (size_t i = 0; i < n; ++i) {
		uint32_t& k = number[root(static_cast<uint32_t>(i))];
		if (k == UINT32_MAX) {
			k = count++;
		}
		piece[i] = k;
	}
	return piece;
}

/// Four half floats per vertex: the foot of its plant, and how tall it is (below 0: stalks without wood).
void put_foot(PackedByteArray& feet, int64_t vertex, const Vector3& foot, float height) {
	const uint16_t half[4] = { glm::packHalf1x16(static_cast<float>(foot.x)), glm::packHalf1x16(static_cast<float>(foot.y)),
		glm::packHalf1x16(static_cast<float>(foot.z)), glm::packHalf1x16(height) };
	std::memcpy(feet.ptrw() + vertex * sizeof(half), half, sizeof(half));
}

} // namespace

TileMaterialData::Plant TilePlants::kind_of(const std::string& materialName) {
	std::string name = materialName;
	std::transform(name.begin(), name.end(), name.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
	const auto has = [&](const char* part) { return name.find(part) != std::string::npos; };
	const auto starts = [&](const char* part) { return name.rfind(part, 0) == 0; };
	if (has("_far") || has("billboard") || has("hedge")) {
		return TileMaterialData::PLANT_NONE;
	}
	if (starts("foliage_") || starts("leaves_") || starts("crop_leaf") || starts("crop_field_") || starts("crop_dry_grass") || starts("crop_weed")) {
		return TileMaterialData::PLANT_LEAVES;
	}
	if (starts("bark") || starts("crop_bark") || starts("crop_fruit") || starts("orange_fruit") || name == "tree") {
		return TileMaterialData::PLANT_WOOD;
	}
	return TileMaterialData::PLANT_NONE;
}

void TilePlants::mark_prototype(std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials) {
	float height = 0.0f;
	bool wood = false;
	for (const TileSurfaceData& surface : surfaces) {
		const TileMaterialData::Plant kind = kind_of_surface(surface, materials);
		wood = wood || kind == TileMaterialData::PLANT_WOOD;
		if (kind != TileMaterialData::PLANT_NONE) {
			for (int64_t i = 0; i < surface.vertices.size(); ++i) {
				height = std::max(height, static_cast<float>(surface.vertices.ptr()[i].y));
			}
		}
	}
	if (height <= 0.0f) {
		return;
	}
	for (TileSurfaceData& surface : surfaces) {
		if (kind_of_surface(surface, materials) == TileMaterialData::PLANT_NONE) {
			continue;
		}
		surface.feet.resize(surface.vertices.size() * 8);
		for (int64_t i = 0; i < surface.vertices.size(); ++i) {
			put_foot(surface.feet, i, Vector3(), wood ? height : -height);
		}
	}
}

void TilePlants::mark_merged(std::vector<TileSurfaceData>& surfaces, const std::vector<TileMaterialData>& materials, const Vector3& up) {
	struct Piece {
		size_t surface;
		bool bark;
		float low = std::numeric_limits<float>::max();
		float high = -std::numeric_limits<float>::max();
		Vector3 foot; // the middle of its lowest vertices
		int32_t tree = -1;
	};
	struct Tree {
		Vector3 foot;
		float low;
		float high;
	};
	std::vector<Piece> pieces;
	std::vector<std::vector<uint32_t>> pieceOf(surfaces.size()); // vertex -> piece, for the plants
	bool bark = false;
	for (size_t s = 0; s < surfaces.size(); ++s) {
		const TileMaterialData::Plant kind = kind_of_surface(surfaces[s], materials);
		bark = bark || (kind == TileMaterialData::PLANT_WOOD && !surfaces[s].indices.is_empty());
	}
	if (!bark) {
		return;
	}
	for (size_t s = 0; s < surfaces.size(); ++s) {
		const TileSurfaceData& surface = surfaces[s];
		const TileMaterialData::Plant kind = kind_of_surface(surface, materials);
		if (kind == TileMaterialData::PLANT_NONE || surface.indices.is_empty()) {
			continue;
		}
		uint32_t count = 0;
		pieceOf[s] = pieces_of(surface, count);
		const size_t first = pieces.size();
		pieces.resize(first + count, Piece{ s, kind == TileMaterialData::PLANT_WOOD });
		const Vector3* v = surface.vertices.ptr();
		for (size_t i = 0; i < pieceOf[s].size(); ++i) {
			pieceOf[s][i] += static_cast<uint32_t>(first);
			Piece& p = pieces[pieceOf[s][i]];
			const float h = static_cast<float>(v[i].dot(up));
			p.low = std::min(p.low, h);
			p.high = std::max(p.high, h);
		}
		std::vector<int32_t> lowest(count, 0);
		for (size_t i = 0; i < pieceOf[s].size(); ++i) {
			Piece& p = pieces[pieceOf[s][i]];
			if (v[i].dot(up) <= p.low + 0.05f) {
				p.foot += v[i];
				lowest[pieceOf[s][i] - first]++;
			}
		}
		for (uint32_t k = 0; k < count; ++k) {
			pieces[first + k].foot /= static_cast<real_t>(std::max(lowest[k], 1));
		}
	}

	// Trunks, from the lowest piece up: what begins well above a trunk nearby is a bough of it
	const auto across = [&](const Vector3& a, const Vector3& b) {
		const Vector3 d = a - b;
		return static_cast<float>((d - up * d.dot(up)).length());
	};
	std::vector<uint32_t> order;
	for (uint32_t p = 0; p < pieces.size(); ++p) {
		if (pieces[p].bark && pieces[p].high - pieces[p].low >= SHORTEST_TRUNK) {
			order.push_back(p);
		}
	}
	std::sort(order.begin(), order.end(), [&](uint32_t a, uint32_t b) { return pieces[a].low < pieces[b].low; });
	std::vector<Tree> trees;
	for (const uint32_t p : order) {
		Piece& piece = pieces[p];
		bool bough = false;
		for (size_t t = 0; t < trees.size() && piece.tree < 0; ++t) {
			const float d = across(piece.foot, trees[t].foot);
			const float above = piece.low - trees[t].low;
			if (d < 0.5f && above < LOWEST_BOUGH) {
				piece.tree = static_cast<int32_t>(t); // the same trunk again: the simpler one for the shadows
			}
			bough = bough || (d < WIDEST_CROWN && above > LOWEST_BOUGH + STEEPEST_GROUND * d);
		}
		if (piece.tree < 0 && !bough) {
			piece.tree = static_cast<int32_t>(trees.size());
			trees.push_back({ piece.foot, piece.low, piece.high });
		}
	}
	if (trees.empty()) {
		return;
	}

	// The other pieces go to the tree of the bark they touch, the bark first: trunks, boughs on them, twigs on those
	std::unordered_map<Cell, std::vector<std::pair<Vector3, int32_t>>, Hash> grid;
	std::vector<std::vector<Vector3>> points(pieces.size());
	for (size_t s = 0; s < surfaces.size(); ++s) {
		for (size_t i = 0; i < pieceOf[s].size(); ++i) {
			points[pieceOf[s][i]].push_back(surfaces[s].vertices.ptr()[i]);
		}
	}
	const auto keep = [&](uint32_t p) {
		for (const Vector3& v : points[p]) {
			grid[cell_of(v, CELL)].push_back({ v, pieces[p].tree });
		}
	};
	const auto nearest = [&](uint32_t p, float& best) {
		int32_t tree = -1;
		best = CELL * CELL;
		// (a dozen points of a piece tell where it is attached)
		const size_t step = std::max<size_t>(1, points[p].size() / 12);
		for (size_t i = 0; i < points[p].size(); i += step) {
			const Cell c = cell_of(points[p][i], CELL);
			for (int64_t x = -1; x <= 1; ++x) {
				for (int64_t y = -1; y <= 1; ++y) {
					for (int64_t z = -1; z <= 1; ++z) {
						const auto found = grid.find({ c.x + x, c.y + y, c.z + z });
						if (found == grid.end()) {
							continue;
						}
						for (const auto& [v, t] : found->second) {
							const float d = static_cast<float>(v.distance_squared_to(points[p][i]));
							if (d < best) {
								best = d;
								tree = t;
							}
						}
					}
				}
			}
		}
		return tree;
	};
	const auto closest_trunk = [&](const Piece& piece) {
		int32_t tree = 0;
		float best = std::numeric_limits<float>::max();
		for (size_t t = 0; t < trees.size(); ++t) {
			const float d = across(piece.foot, trees[t].foot) + (piece.low < trees[t].low - 1.0f ? WIDEST_CROWN : 0.0f);
			if (d < best) {
				best = d;
				tree = static_cast<int32_t>(t);
			}
		}
		return tree;
	};
	std::vector<uint32_t> open;
	std::vector<uint32_t> leaves;
	for (uint32_t p = 0; p < pieces.size(); ++p) {
		if (pieces[p].tree >= 0) {
			keep(p);
		} else {
			(pieces[p].bark ? open : leaves).push_back(p);
		}
	}
	for (int round = 0; round < 6 && !open.empty(); ++round) {
		std::vector<uint32_t> later;
		std::vector<uint32_t> placed;
		for (const uint32_t p : open) {
			float d;
			pieces[p].tree = nearest(p, d);
			(pieces[p].tree >= 0 ? placed : later).push_back(p);
		}
		for (const uint32_t p : placed) {
			keep(p);
		}
		open = std::move(later);
		if (placed.empty()) {
			break;
		}
	}
	for (const uint32_t p : open) {
		pieces[p].tree = closest_trunk(pieces[p]);
	}
	for (const uint32_t p : leaves) {
		float d;
		pieces[p].tree = nearest(p, d);
		if (pieces[p].tree < 0) {
			pieces[p].tree = closest_trunk(pieces[p]);
		}
	}
	for (const Piece& piece : pieces) {
		trees[piece.tree].high = std::max(trees[piece.tree].high, piece.high);
	}
	for (size_t s = 0; s < surfaces.size(); ++s) {
		if (pieceOf[s].empty()) {
			continue;
		}
		PackedByteArray feet;
		feet.resize(surfaces[s].vertices.size() * 8);
		for (size_t i = 0; i < pieceOf[s].size(); ++i) {
			const Tree& tree = trees[pieces[pieceOf[s][i]].tree];
			put_foot(feet, static_cast<int64_t>(i), tree.foot, tree.high - tree.low);
		}
		surfaces[s].feet = feet;
	}
}
