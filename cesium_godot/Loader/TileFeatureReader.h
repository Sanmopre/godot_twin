#pragma once
// Reads the features of a glTF (EXT_structural_metadata, EXT_mesh_features, EXT_instance_features). Any thread.

#include "Loader/TileGltf.h"

namespace tile_loader {

/// The features of a glTF: the rows of its property tables, and which of them are left out.
struct FeatureTables {
	std::vector<int32_t> firstRow; // per property table: its first row in `rows`
	std::vector<int64_t> count; // per property table
	std::shared_ptr<TileFeatures> rows;
	std::vector<bool> hidden; // per row; empty = nothing is hidden

	bool any() const { return rows != nullptr; }
	bool is_hidden(int32_t row) const { return row >= 0 && static_cast<size_t>(row) < hidden.size() && hidden[row]; }
	/// The row of a feature id of a table, or -1.
	int32_t row(int32_t table, double id) const {
		if (table < 0 || static_cast<size_t>(table) >= firstRow.size() || !(id >= 0.0) || id >= static_cast<double>(count[table])) {
			return -1;
		}
		return firstRow[table] + static_cast<int32_t>(id + 0.5);
	}
};

/// A property of a row as text, "" without it.
std::string feature_value(const Dictionary& row, const String& property);

FeatureTables read_features(const Model& model, const HiddenFeatures* hidden);

/// The feature row of each vertex of a primitive, or empty when it has none.
std::vector<int32_t> primitive_features(const Model& model, const MeshPrimitive& primitive, const FeatureTables& tables, int64_t vertexCount);

/// The feature row of each instance of a node with EXT_mesh_gpu_instancing, or empty when they have none.
std::vector<int32_t> instance_features(const Model& model, const CesiumGltf::Node& node, const FeatureTables& tables, size_t count);

} // namespace tile_loader
