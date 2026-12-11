// Reads what the traffic module needs from binary glTF tiles: accessors, the node transform, and the
// EXT_structural_metadata property tables that EXT_mesh_features / EXT_instance_features point to.
#pragma once

#include "json.h"

#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace twin_traffic {

struct Glb {
	json::Value doc;
	std::vector<uint8_t> bin;
};

// Loads a .glb file. Returns false and sets `error` on failure.
bool load_glb(const std::string &path, Glb &out, std::string &error);

// The accessor's elements as floats (normalized integer types are scaled to 0..1 / -1..1); `components` is set to the
// number of components per element (1..16). Empty on errors.
std::vector<float> accessor_floats(const Glb &glb, int accessor, int &components);

// A node's local transform as a column-major 4x4 matrix (from `matrix`, or translation / rotation / scale).
std::array<double, 16> node_matrix(const json::Value &node);
// m * p (p a point).
std::array<double, 3> transform_point(const std::array<double, 16> &m, double x, double y, double z);

// One property table of EXT_structural_metadata, decoded by name.
class PropertyTable {
public:
	PropertyTable(const Glb &glb, int table_index);
	size_t count() const { return count_; }
	bool has(const std::string &name) const;
	// Strings (STRING properties); empty strings when absent.
	std::vector<std::string> strings(const std::string &name) const;
	// Numbers (SCALAR numeric properties and BOOLEAN as 0/1); `fallback` when absent.
	std::vector<double> numbers(const std::string &name, double fallback) const;

private:
	const Glb &glb_;
	const json::Value *table_ = nullptr;
	const json::Value *klass_ = nullptr;
	size_t count_ = 0;
};

} // namespace twin_traffic
