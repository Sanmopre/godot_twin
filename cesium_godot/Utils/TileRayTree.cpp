#include "Utils/TileRayTree.h"

#include <glm/common.hpp>
#include <algorithm>
#include <cmath>
#include <limits>
#include <numeric>

namespace {

/// The tiles' own boxes are in single precision
constexpr double MARGIN = 0.01;
constexpr double NONE = std::numeric_limits<double>::infinity();

} // namespace

void TileRayTree::clear() {
	m_tiles.clear();
	m_nodes.clear();
}

void TileRayTree::build(std::vector<Tile> tiles) {
	m_tiles = std::move(tiles);
	m_nodes.clear();
	if (m_tiles.empty()) {
		return;
	}
	const uint32_t count = static_cast<uint32_t>(m_tiles.size());
	std::vector<glm::dvec3> lows(count), highs(count);
	for (uint32_t i = 0; i < count; ++i) {
		const AABB box = m_tiles[i].data->get_bounds();
		const Vector3 end = box.position + box.size;
		lows[i] = m_tiles[i].anchor + glm::dvec3(box.position.x, box.position.y, box.position.z) - MARGIN;
		highs[i] = m_tiles[i].anchor + glm::dvec3(end.x, end.y, end.z) + MARGIN;
	}
	std::vector<uint32_t> order(count);
	std::iota(order.begin(), order.end(), 0u);

	// Median split on the longest axis of the boxes' centres, down to single tiles
	struct Task {
		uint32_t node, begin, end;
	};
	m_nodes.reserve(2 * static_cast<size_t>(count));
	m_nodes.push_back({});
	std::vector<Task> stack{ { 0, 0, count } };
	while (!stack.empty()) {
		const Task task = stack.back();
		stack.pop_back();
		glm::dvec3 lo(NONE), hi(-NONE), clo(NONE), chi(-NONE);
		for (uint32_t i = task.begin; i < task.end; ++i) {
			const glm::dvec3 centre = lows[order[i]] + highs[order[i]];
			lo = glm::min(lo, lows[order[i]]);
			hi = glm::max(hi, highs[order[i]]);
			clo = glm::min(clo, centre);
			chi = glm::max(chi, centre);
		}
		Node& node = m_nodes[task.node];
		node.min = lo;
		node.max = hi;
		node.leaf = task.end - task.begin == 1;
		if (node.leaf) {
			node.first = order[task.begin];
			continue;
		}
		const glm::dvec3 extent = chi - clo;
		const int axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : (extent.y >= extent.z ? 1 : 2);
		const uint32_t mid = task.begin + (task.end - task.begin) / 2;
		std::nth_element(order.begin() + task.begin, order.begin() + mid, order.begin() + task.end,
				[&](uint32_t a, uint32_t b) { return lows[a][axis] + highs[a][axis] < lows[b][axis] + highs[b][axis]; });
		const uint32_t left = static_cast<uint32_t>(m_nodes.size());
		node.first = left;
		m_nodes.push_back({}); // (`node` may dangle from here on)
		m_nodes.push_back({});
		stack.push_back({ left, task.begin, mid });
		stack.push_back({ left + 1, mid, task.end });
	}
}

bool TileRayTree::intersect(const glm::dvec3& from, const glm::dvec3& direction, const std::function<bool(const Tile&)>& accept, Hit& hit) const {
	hit.tile = nullptr;
	if (m_nodes.empty()) {
		return false;
	}
	const glm::dvec3 inverse = 1.0 / direction;
	const Vector3 directionF(static_cast<float>(direction.x), static_cast<float>(direction.y), static_cast<float>(direction.z));
	float best = 1.0f;
	auto entry = [&](const Node& n) {
		double t0 = 0.0, t1 = best;
		for (int a = 0; a < 3; ++a) {
			double n0 = (n.min[a] - from[a]) * inverse[a];
			double n1 = (n.max[a] - from[a]) * inverse[a];
			if (n0 > n1) {
				std::swap(n0, n1);
			}
			// NaN (0 * inf, ray in the slab's plane) compares false: keep the bounds of before
			t0 = n0 > t0 ? n0 : t0;
			t1 = n1 < t1 ? n1 : t1;
			if (t0 > t1) {
				return NONE;
			}
		}
		return t0;
	};
	struct Item {
		uint32_t node;
		double t;
	};
	// Balanced: one node per level waits at most
	Item stack[72];
	int top = 0;
	const double root = entry(m_nodes[0]);
	if (root == NONE) {
		return false;
	}
	stack[top++] = { 0, root };
	while (top > 0) {
		const Item item = stack[--top];
		if (item.t > best) {
			continue; // a nearer hit has been found since
		}
		const Node& node = m_nodes[item.node];
		if (node.leaf) {
			const Tile& tile = m_tiles[node.first];
			if (!accept(tile)) {
				continue;
			}
			const glm::dvec3 local = from - tile.anchor;
			TileRayHit found;
			if (tile.data->intersect(Vector3(static_cast<float>(local.x), static_cast<float>(local.y), static_cast<float>(local.z)), directionF, best, found)) {
				best = found.t;
				hit.tile = &tile;
				hit.hit = found;
			}
			continue;
		}
		Item nearer{ node.first, entry(m_nodes[node.first]) };
		Item farther{ node.first + 1, entry(m_nodes[node.first + 1]) };
		if (farther.t < nearer.t) {
			std::swap(nearer, farther);
		}
		if (farther.t != NONE) {
			stack[top++] = farther;
		}
		if (nearer.t != NONE) {
			stack[top++] = nearer;
		}
	}
	return hit.tile != nullptr;
}
