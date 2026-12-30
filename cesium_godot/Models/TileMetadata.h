#ifndef TILE_METADATA_H
#define TILE_METADATA_H

#include "CesiumPropertyInfo.h"
#include "CesiumGltf/PropertyTableView.h"
#include "CesiumGltf/PropertyTypeTraits.h"
#include "glm/detail/qualifier.hpp"
#include "godot_cpp/classes/ref_counted.hpp"
#include "godot_cpp/classes/ref.hpp"
#include "godot_cpp/classes/wrapped.hpp"
#include "godot_cpp/variant/array.hpp"
#include "godot_cpp/variant/dictionary.hpp"
#include "godot_cpp/variant/string.hpp"
#include "godot_cpp/variant/variant.hpp"
#include "godot_cpp/variant/vector2.hpp"
#include "godot_cpp/variant/vector2i.hpp"
#include "godot_cpp/variant/vector3.hpp"
#include <cstddef>
#include <cstdint>
#include <string>
#include <type_traits>
#include <unordered_map>
#include <vector>
#if defined (CESIUM_GD_EXT)
using namespace godot;
#endif


// using CesiumPropertyTable_t = std::unordered_map<std::string, CesiumPropertyInfo>;
using CesiumPropertyTable_t = Dictionary;

class TileMetadata  {

public:

	void init(size_t tableCount);

	void add_table(const CesiumGltf::PropertyTableView& tableView);

	const Dictionary& get_table(int32_t index) const;

	int32_t get_table_count() const;

private:

	template<class T>
	Ref<CesiumPropertyInfo> make_metadata_value(const T& nativeValue) {
		Ref<CesiumPropertyInfo> result;
		result.instantiate();
		//CesiumGltf::PropertyType nativeType = nativeValue.propertyType();
		int64_t rowCount = nativeValue.size();
		if (rowCount == 0) {
			return result;
		}

		using OptionalType = std::decay_t<decltype(nativeValue.get(0))>;
		using ValueType = typename OptionalType::value_type;

		if constexpr (CesiumGltf::IsMetadataString<ValueType>::value) {
			
			std::string result_str;
			std::string str_temp = "";
			std::string last_str = "";
			for (int64_t idx = 0; idx < rowCount; idx++) {
				auto data_value = nativeValue.get(idx);
				
				if (!data_value) continue;
				if (!data_value.has_value()) continue;
				
				std::string_view sv = *data_value;
				auto first_value = sv.data();
				str_temp = std::string(sv.data(), sv.size());
				if (str_temp == last_str) continue;
				if (str_temp.empty()) continue;

				result_str += std::string(sv.data(), sv.size());
				last_str = std::string(sv.data(), sv.size());
			}
			//printf(" string_value: %s\n", result_str.c_str());
			
			result->componentType = EComponentType::None;
			result->propertyType = EPropertyType::String;
			result->data = godot::Variant(godot::String(result_str.c_str()));
		}
		else if constexpr (CesiumGltf::IsMetadataScalar<ValueType>::value) {

			auto data_value = nativeValue.get(0);
			if (data_value && data_value.has_value()) {
				if constexpr (std::is_same_v<ValueType, float>) {
					float num_data = static_cast<float>(*data_value);
					result->data = godot::Variant(num_data);
					result->componentType = EComponentType::Float32;
				}
				else if constexpr (std::is_same_v<ValueType, double>) {
					double num_data = static_cast<double>(*data_value);
					result->data = godot::Variant(num_data);
					result->componentType = EComponentType::Float64;
				}
				else if constexpr (std::is_same_v<ValueType, int>) {
					int num_data = static_cast<int>(*data_value);
					result->data = godot::Variant(num_data);
					result->componentType = EComponentType::Int32;
				}

				result->propertyType = EPropertyType::Scalar;
				//printf(" scalar_value: %s\n", std::string(godot::String(result->data).utf8().get_data()).c_str());
			}

		}
		else if constexpr (CesiumGltf::IsMetadataArray<ValueType>::value) {
			// TODO: Make an array here
			// result = this->make_array_type(nativeValue);
			// Warn once per array type, not once per tile
			static bool warned = false;
			if (!warned) {
				warned = true;
				WARN_PRINT("The metadata array type is not yet implemented.");
			}
		}
		else if constexpr (CesiumGltf::IsMetadataVecN<ValueType>::value) {
			// Like scalars, only the first row is read
			auto data_value = nativeValue.get(0);
			if (data_value && data_value.has_value()) {
				const ValueType& v = *data_value;
				using Component = typename ValueType::value_type;
				constexpr glm::length_t length = ValueType::length();
				if constexpr (std::is_floating_point_v<Component>) {
					result->componentType = std::is_same_v<Component, double> ? EComponentType::Float64 : EComponentType::Float32;
					if constexpr (length == 2) {
						result->data = Variant(Vector2(v[0], v[1]));
					} else if constexpr (length == 3) {
						result->data = Variant(Vector3(v[0], v[1], v[2]));
					} else {
						result->data = Variant(Vector4(v[0], v[1], v[2], v[3]));
					}
				} else {
					// Integer components: Vector*i holds int32, wider values are truncated
					result->componentType = std::is_unsigned_v<Component> ? EComponentType::Uint32 : EComponentType::Int32;
					if constexpr (length == 2) {
						result->data = Variant(Vector2i(int32_t(v[0]), int32_t(v[1])));
					} else if constexpr (length == 3) {
						result->data = Variant(Vector3i(int32_t(v[0]), int32_t(v[1]), int32_t(v[2])));
					} else {
						result->data = Variant(Vector4i(int32_t(v[0]), int32_t(v[1]), int32_t(v[2]), int32_t(v[3])));
					}
				}
				result->propertyType = length == 2 ? EPropertyType::Vec2 : (length == 3 ? EPropertyType::Vec3 : EPropertyType::Vec4);
			}
		}
		else if constexpr (CesiumGltf::IsMetadataBoolean<ValueType>::value) {
			auto data_value = nativeValue.get(0);
			if (data_value && data_value.has_value()) {
				bool bool_data = static_cast<bool>(*data_value);
				result->propertyType = EPropertyType::Boolean;
				result->data = godot::Variant(bool_data);
			}
		}

		return result;
	}

	std::vector<CesiumPropertyTable_t> m_tables;

	Dictionary m_empty;
	
};


#endif
