#include "Loader/TileSlivers.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <unordered_map>

using godot::Vector3;

namespace tile_loader {

namespace {

// Points on one edge each need a pass of their own; more than this in one line is not worth it
constexpr int PASSES = 16;

using Triangle = std::array<uint32_t, 3>;

uint64_t edge_key(uint32_t from, uint32_t to) {
	return static_cast<uint64_t>(from) << 32 | to;
}

/// Double precision: a sliver is as thin as the rounding of its corners.
double length_squared(const Vector3& a, const Vector3& b) {
	const double x = static_cast<double>(b.x) - a.x, y = static_cast<double>(b.y) - a.y, z = static_cast<double>(b.z) - a.z;
	return x * x + y * y + z * z;
}

/// The height over the longest side is at most `width`.
bool is_sliver(const Vector3* v, const Triangle& t, double width) {
	const Vector3 &a = v[t[0]], &b = v[t[1]], &c = v[t[2]];
	const double ux = static_cast<double>(b.x) - a.x, uy = static_cast<double>(b.y) - a.y, uz = static_cast<double>(b.z) - a.z;
	const double wx = static_cast<double>(c.x) - a.x, wy = static_cast<double>(c.y) - a.y, wz = static_cast<double>(c.z) - a.z;
	const double x = uy * wz - uz * wy, y = uz * wx - ux * wz, z = ux * wy - uy * wx;
	const double longest = std::max({ length_squared(a, b), length_squared(b, c), length_squared(c, a) });
	return x * x + y * y + z * z <= width * width * longest;
}

} // namespace

size_t remove_slivers(const Vector3* v, size_t vertexCount, std::vector<uint32_t>& indices, double width) {
	const size_t count = indices.size() / 3;
	float farthest = 0.0f;
	for (size_t i = 0; i < vertexCount; ++i) {
		farthest = std::max({ farthest, std::abs(v[i].x), std::abs(v[i].y), std::abs(v[i].z) });
	}
	width = std::max(width, 2.0 * std::numeric_limits<float>::epsilon() * farthest);
	std::vector<Triangle> triangles;
	std::vector<uint32_t> slivers;
	for (size_t t = 0; t < count; ++t) {
		if (is_sliver(v, { indices[3 * t], indices[3 * t + 1], indices[3 * t + 2] }, width)) {
			slivers.push_back(static_cast<uint32_t>(t));
		}
	}
	const size_t found = slivers.size();
	if (found == 0) {
		return 0;
	}

	// Who has an edge, for the triangles around the slivers
	std::vector<bool> touched(vertexCount, false);
	for (uint32_t t : slivers) {
		for (size_t c = 0; c < 3; ++c) {
			touched[indices[3 * t + c]] = true;
		}
	}
	triangles.resize(count);
	std::unordered_map<uint64_t, uint32_t> owner;
	for (size_t t = 0; t < count; ++t) {
		triangles[t] = { indices[3 * t], indices[3 * t + 1], indices[3 * t + 2] };
		for (size_t c = 0; c < 3; ++c) {
			const uint32_t from = triangles[t][c], to = triangles[t][(c + 1) % 3];
			if (touched[from] || touched[to]) {
				owner[edge_key(from, to)] = static_cast<uint32_t>(t);
			}
		}
	}

	std::vector<bool> gone(count, false);
	for (int pass = 0; pass < PASSES && !slivers.empty(); ++pass) {
		std::vector<uint32_t> next;
		bool changed = false;
		for (uint32_t t : slivers) {
			if (gone[t] || !is_sliver(v, triangles[t], width)) {
				continue; // cut in the meantime
			}
			const Triangle sliver = triangles[t];
			size_t side = 0;
			double longest = -1.0;
			for (size_t c = 0; c < 3; ++c) {
				const double length = length_squared(v[sliver[c]], v[sliver[(c + 1) % 3]]);
				if (length > longest) {
					longest = length;
					side = c;
				}
			}
			const uint32_t a = sliver[side], b = sliver[(side + 1) % 3], middle = sliver[(side + 2) % 3];
			if (length_squared(v[a], v[middle]) <= width * width || length_squared(v[b], v[middle]) <= width * width) {
				gone[t] = true; // two corners in one place: the other two sides are the same edge, no gap
				changed = true;
				continue;
			}
			const auto it = owner.find(edge_key(b, a));
			if (it == owner.end() || it->second == t || gone[it->second]) {
				next.push_back(t);
				continue;
			}
			const uint32_t other = it->second;
			const Triangle& across = triangles[other];
			size_t corner = 0;
			while (corner < 3 && !(across[corner] == b && across[(corner + 1) % 3] == a)) {
				++corner;
			}
			if (corner == 3) {
				next.push_back(t); // it has been cut there since
				continue;
			}
			const uint32_t tip = across[(corner + 2) % 3];
			triangles[t] = { a, tip, middle };
			triangles[other] = { tip, b, middle };
			changed = true;
			for (uint32_t cut : { t, other }) {
				for (size_t c = 0; c < 3; ++c) {
					owner[edge_key(triangles[cut][c], triangles[cut][(c + 1) % 3])] = cut;
				}
				next.push_back(cut);
			}
		}
		slivers = std::move(next);
		if (!changed) {
			break;
		}
	}
	for (uint32_t t : slivers) {
		gone[t] = gone[t] || is_sliver(v, triangles[t], width);
	}

	indices.clear();
	for (size_t t = 0; t < count; ++t) {
		if (!gone[t]) {
			indices.insert(indices.end(), triangles[t].begin(), triangles[t].end());
		}
	}
	return found;
}

} // namespace tile_loader
