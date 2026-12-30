#ifndef VECTOR_UTILS_H
#define VECTOR_UTILS_H

#include <glm/ext/matrix_double4x4.hpp>
#include <glm/ext/matrix_transform.hpp>
#include <glm/ext/vector_double3.hpp>
#include <glm/ext/vector_float2.hpp>
#include <glm/ext/vector_float3.hpp>
#include <glm/trigonometric.hpp>
#if defined(CESIUM_GD_EXT)
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
using namespace godot;
#elif defined(CESIUM_GD_MODULE)
#include "core/math/vector2.h"
#include "core/math/vector3.h"
#endif

/// @brief Conversions between Godot's vectors and glm's
class CesiumMathUtils {
public:
	static inline Vector3 from_glm_vec3(const glm::vec3& vec) {
		return Vector3(vec.x, vec.y, vec.z);
	}

	static inline Vector3 from_glm_vec3(const glm::dvec3& vec) {
		return Vector3(vec.x, vec.y, vec.z);
	}

	static inline glm::dvec3 to_glm_dvec3(const Vector3& vec) {
		return glm::dvec3(vec.x, vec.y, vec.z);
	}

	static inline glm::vec2 to_glm_vec2(const Vector2& vec) {
		return glm::vec2(vec.x, vec.y);
	}
};

#endif // !VECTOR_UTILS_H
