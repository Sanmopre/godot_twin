#pragma once
// What the parts of the loader that read glTF have in common.

#include "CesiumGDModelLoader.h"

#include <CesiumGeometry/Transforms.h>
#include <CesiumGeospatial/Ellipsoid.h>
#include <CesiumGltf/AccessorUtility.h>
#include <CesiumGltf/AccessorView.h>
#include <CesiumGltf/BufferView.h>
#include <CesiumGltf/ExtensionCesiumRTC.h>
#include <CesiumGltf/ExtensionExtInstanceFeatures.h>
#include <CesiumGltf/ExtensionExtMeshFeatures.h>
#include <CesiumGltf/ExtensionExtMeshGpuInstancing.h>
#include <CesiumGltf/ExtensionKhrMaterialsUnlit.h>
#include <CesiumGltf/ExtensionKhrTextureTransform.h>
#include <CesiumGltf/ExtensionModelExtStructuralMetadata.h>
#include <CesiumGltf/PropertyTableView.h>
#include <CesiumGltfContent/GltfUtilities.h>
#include <CesiumUtility/JsonValue.h>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/quaternion.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <optional>
#include <string>
#include <unordered_map>
#include <variant>
#include <vector>

#undef OPAQUE

namespace tile_loader {

using CesiumGltf::Accessor;
using CesiumGltf::AccessorView;
using CesiumGltf::AccessorViewStatus;
using CesiumGltf::CountFromAccessor;
using CesiumGltf::ExtensionExtMeshGpuInstancing;
using CesiumGltf::ExtensionKhrMaterialsUnlit;
using CesiumGltf::GpuCompressedPixelFormat;
using CesiumGltf::ImageAsset;
using CesiumGltf::IndexAccessorType;
using CesiumGltf::MaterialPBRMetallicRoughness;
using CesiumGltf::MeshPrimitive;
using CesiumGltf::Model;
using CesiumGltf::NormalAccessorType;
using CesiumGltf::PositionAccessorType;
using CesiumGltf::QuaternionAccessorType;
using CesiumGltf::Sampler;
using CesiumGltf::StatusFromAccessor;
using CesiumGltf::TexCoordAccessorType;
using CesiumGltf::TexCoordFromAccessor;
using CesiumGltf::getIndexAccessorView;
using CesiumGltf::getNormalAccessorView;
using CesiumGltf::getPositionAccessorView;
using CesiumGltf::getQuaternionAccessorView;
using CesiumGltf::getTexCoordAccessorView;
using CesiumGltf::AccessorTypes;

inline std::string hex(uint64_t value) {
	char buffer[17];
	snprintf(buffer, sizeof(buffer), "%016llx", static_cast<unsigned long long>(value));
	return buffer;
}

} // namespace tile_loader
