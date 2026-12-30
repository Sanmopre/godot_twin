#include "Loader/TileFeatureReader.h"

namespace tile_loader {

std::string feature_value(const Dictionary& row, const String& property) {
	return row.has(property) ? std::string(String(row[property]).utf8().get_data()) : std::string();
}

FeatureTables read_features(const Model& model, const HiddenFeatures* hidden) {
	FeatureTables result;
	const auto* metadata = model.getExtension<CesiumGltf::ExtensionModelExtStructuralMetadata>();
	if (metadata == nullptr || metadata->propertyTables.empty()) {
		return result;
	}
	result.rows = std::make_shared<TileFeatures>();
	for (const CesiumGltf::PropertyTable& table : metadata->propertyTables) {
		const int32_t first = static_cast<int32_t>(result.rows->size());
		result.firstRow.push_back(first);
		CesiumGltf::PropertyTableView view(model, table);
		const int64_t count = view.status() == CesiumGltf::PropertyTableViewStatus::Valid ? view.size() : 0;
		result.count.push_back(count);
		if (count <= 0) {
			continue;
		}
		result.rows->resize(first + static_cast<size_t>(count));
		view.forEachProperty([&](const std::string& id, auto property) {
			using Value = typename std::decay_t<decltype(property.get(0))>::value_type;
			const String name = String::utf8(id.c_str());
			if constexpr (CesiumGltf::IsMetadataString<Value>::value || CesiumGltf::IsMetadataScalar<Value>::value || CesiumGltf::IsMetadataBoolean<Value>::value) {
				if (property.status() != CesiumGltf::PropertyTablePropertyViewStatus::Valid) {
					return;
				}
				for (int64_t i = 0; i < count && i < property.size(); ++i) {
					const auto value = property.get(i);
					if (!value) {
						continue; // the property's "no data"
					}
					Dictionary& row = (*result.rows)[first + static_cast<size_t>(i)];
					if constexpr (CesiumGltf::IsMetadataString<Value>::value) {
						row[name] = String::utf8(value->data(), static_cast<int64_t>(value->size()));
					} else if constexpr (CesiumGltf::IsMetadataBoolean<Value>::value) {
						row[name] = static_cast<bool>(*value);
					} else if constexpr (std::is_floating_point_v<Value>) {
						row[name] = static_cast<double>(*value);
					} else {
						row[name] = static_cast<int64_t>(*value);
					}
				}
			}
		});
	}
	if (hidden != nullptr && !hidden->values.empty()) {
		const String property = String::utf8(hidden->property.c_str());
		result.hidden.resize(result.rows->size());
		for (size_t i = 0; i < result.rows->size(); ++i) {
			result.hidden[i] = hidden->values.count(feature_value((*result.rows)[i], property)) != 0;
		}
	}
	return result;
}

namespace {

/// The numbers of a SCALAR accessor (feature ids), or empty.
std::vector<double> read_scalars(const Model& model, const Accessor* accessor) {
	std::vector<double> out;
	if (accessor == nullptr || accessor->type != Accessor::Type::SCALAR) {
		return out;
	}
	CesiumGltf::createAccessorView(model, *accessor, [&](const auto& view) {
		using Element = std::decay_t<decltype(view[0])>;
		if constexpr (std::is_same_v<Element, AccessorTypes::SCALAR<float>> || std::is_same_v<Element, AccessorTypes::SCALAR<uint8_t>> ||
				std::is_same_v<Element, AccessorTypes::SCALAR<uint16_t>> || std::is_same_v<Element, AccessorTypes::SCALAR<uint32_t>>) {
			if (view.status() != AccessorViewStatus::Valid) {
				return;
			}
			out.resize(static_cast<size_t>(view.size()));
			for (int64_t i = 0; i < view.size(); ++i) {
				out[i] = static_cast<double>(view[i].value[0]);
			}
		}
	});
	return out;
}

} // namespace

std::vector<int32_t> primitive_features(const Model& model, const MeshPrimitive& primitive, const FeatureTables& tables, int64_t vertexCount) {
	std::vector<int32_t> out;
	const auto* ext = tables.any() ? primitive.getExtension<CesiumGltf::ExtensionExtMeshFeatures>() : nullptr;
	if (ext == nullptr) {
		return out;
	}
	for (const CesiumGltf::FeatureId& set : ext->featureIds) {
		if (set.propertyTable < 0) {
			continue;
		}
		std::vector<double> ids;
		if (set.attribute.has_value()) {
			auto it = primitive.attributes.find("_FEATURE_ID_" + std::to_string(*set.attribute));
			ids = it == primitive.attributes.end() ? ids : read_scalars(model, Model::getSafe(&model.accessors, it->second));
			if (static_cast<int64_t>(ids.size()) != vertexCount) {
				continue;
			}
		} else if (set.texture.has_value()) {
			continue; // ids in textures are not read
		}
		out.resize(static_cast<size_t>(vertexCount));
		for (int64_t i = 0; i < vertexCount; ++i) {
			const double id = ids.empty() ? static_cast<double>(i) : ids[i]; // neither: the vertex's number
			out[i] = set.nullFeatureId.has_value() && id == static_cast<double>(*set.nullFeatureId) ? -1 : tables.row(set.propertyTable, id);
		}
		break;
	}
	return out;
}

std::vector<int32_t> instance_features(const Model& model, const CesiumGltf::Node& node, const FeatureTables& tables, size_t count) {
	std::vector<int32_t> out;
	const auto* ext = tables.any() ? node.getExtension<CesiumGltf::ExtensionExtInstanceFeatures>() : nullptr;
	const auto* instancing = node.getExtension<ExtensionExtMeshGpuInstancing>();
	if (ext == nullptr || instancing == nullptr) {
		return out;
	}
	for (const CesiumGltf::ExtensionExtInstanceFeaturesFeatureId& set : ext->featureIds) {
		if (!set.propertyTable.has_value()) {
			continue;
		}
		const int32_t table = static_cast<int32_t>(*set.propertyTable);
		std::vector<double> ids;
		if (set.attribute.has_value()) {
			auto it = instancing->attributes.find("_FEATURE_ID_" + std::to_string(*set.attribute));
			ids = it == instancing->attributes.end() ? ids : read_scalars(model, Model::getSafe(&model.accessors, it->second));
			if (ids.size() < count) {
				continue;
			}
		}
		out.resize(count);
		for (size_t i = 0; i < count; ++i) {
			const double id = ids.empty() ? static_cast<double>(i) : ids[i];
			out[i] = set.nullFeatureId.has_value() && id == static_cast<double>(*set.nullFeatureId) ? -1 : tables.row(table, id);
		}
		break;
	}
	return out;
}

} // namespace tile_loader
