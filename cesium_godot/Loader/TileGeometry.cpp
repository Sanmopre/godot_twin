#include "Loader/TileGeometry.h"

#include "Loader/TileSlivers.h"

namespace tile_loader {

namespace {

/// Index list as triangle list / line list / points. Returns false on bad data.
bool read_indices(const Model& model, const MeshPrimitive& primitive, int64_t vertexCount, std::vector<uint32_t>& out) {
	out.clear();
	IndexAccessorType indexView = getIndexAccessorView(model, primitive);
	std::vector<uint32_t> raw;
	if (std::holds_alternative<std::monostate>(indexView)) {
		if (primitive.indices >= 0) {
			return false; // indices declared but unreadable
		}
		raw.resize(static_cast<size_t>(vertexCount));
		for (int64_t i = 0; i < vertexCount; ++i) {
			raw[i] = static_cast<uint32_t>(i);
		}
	} else {
		bool ok = true;
		std::visit(
				[&](auto&& view) {
					using ViewT = std::decay_t<decltype(view)>;
					if constexpr (!std::is_same_v<ViewT, std::monostate>) {
						if (view.status() != AccessorViewStatus::Valid) {
							ok = false;
							return;
						}
						raw.resize(static_cast<size_t>(view.size()));
						for (int64_t i = 0; i < view.size(); ++i) {
							raw[i] = static_cast<uint32_t>(view[i]);
						}
					}
				},
				indexView);
		if (!ok) {
			return false;
		}
	}

	switch (primitive.mode) {
		case MeshPrimitive::Mode::TRIANGLE_STRIP:
			for (size_t i = 2; i < raw.size(); ++i) {
				if (i % 2 == 0) {
					out.insert(out.end(), { raw[i - 2], raw[i - 1], raw[i] });
				} else {
					out.insert(out.end(), { raw[i - 1], raw[i - 2], raw[i] });
				}
			}
			break;
		case MeshPrimitive::Mode::TRIANGLE_FAN:
			for (size_t i = 2; i < raw.size(); ++i) {
				out.insert(out.end(), { raw[0], raw[i - 1], raw[i] });
			}
			break;
		case MeshPrimitive::Mode::LINE_LOOP:
			for (size_t i = 0; i + 1 < raw.size(); ++i) {
				out.insert(out.end(), { raw[i], raw[i + 1] });
			}
			if (raw.size() > 2) {
				out.insert(out.end(), { raw.back(), raw.front() });
			}
			break;
		case MeshPrimitive::Mode::LINE_STRIP:
			for (size_t i = 0; i + 1 < raw.size(); ++i) {
				out.insert(out.end(), { raw[i], raw[i + 1] });
			}
			break;
		case MeshPrimitive::Mode::TRIANGLES:
			out = std::move(raw);
			out.resize(out.size() - out.size() % 3);
			break;
		case MeshPrimitive::Mode::LINES:
			out = std::move(raw);
			out.resize(out.size() - out.size() % 2);
			break;
		default: // POINTS
			out = std::move(raw);
			break;
	}
	for (uint32_t idx : out) {
		if (static_cast<int64_t>(idx) >= vertexCount) {
			return false;
		}
	}
	return true;
}

Mesh::PrimitiveType godot_primitive_type(int32_t mode) {
	switch (mode) {
		case MeshPrimitive::Mode::POINTS:
			return Mesh::PRIMITIVE_POINTS;
		case MeshPrimitive::Mode::LINES:
		case MeshPrimitive::Mode::LINE_LOOP:
		case MeshPrimitive::Mode::LINE_STRIP:
			return Mesh::PRIMITIVE_LINES;
		default:
			return Mesh::PRIMITIVE_TRIANGLES;
	}
}

// Reads COLOR_0 (VEC3/VEC4; FLOAT, or normalized UNSIGNED_BYTE / UNSIGNED_SHORT)
// into linear colors. Leaves `out` empty if the accessor is unsupported or invalid.
template <typename T>
bool read_colors_as(const Model& model, const Accessor& accessor, int64_t vertexCount, double scale, std::vector<Color>& out) {
	if (accessor.type == Accessor::Type::VEC4) {
		AccessorView<AccessorTypes::VEC4<T>> view(model, accessor);
		if (view.status() != AccessorViewStatus::Valid || view.size() != vertexCount) {
			return false;
		}
		out.resize(vertexCount);
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& c = view[i].value;
			out[i] = Color(c[0] * scale, c[1] * scale, c[2] * scale, c[3] * scale);
		}
		return true;
	}
	if (accessor.type == Accessor::Type::VEC3) {
		AccessorView<AccessorTypes::VEC3<T>> view(model, accessor);
		if (view.status() != AccessorViewStatus::Valid || view.size() != vertexCount) {
			return false;
		}
		out.resize(vertexCount);
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& c = view[i].value;
			out[i] = Color(c[0] * scale, c[1] * scale, c[2] * scale, 1.0);
		}
		return true;
	}
	return false;
}

void read_vertex_colors(const Model& model, const Accessor& accessor, int64_t vertexCount, std::vector<Color>& out) {
	switch (accessor.componentType) {
		case Accessor::ComponentType::FLOAT:
			read_colors_as<float>(model, accessor, vertexCount, 1.0, out);
			break;
		case Accessor::ComponentType::UNSIGNED_BYTE:
			read_colors_as<uint8_t>(model, accessor, vertexCount, 1.0 / 255.0, out);
			break;
		case Accessor::ComponentType::UNSIGNED_SHORT:
			read_colors_as<uint16_t>(model, accessor, vertexCount, 1.0 / 65535.0, out);
			break;
		default:
			break;
	}
}

} // namespace

std::vector<glm::dmat4> read_gpu_instances(const Model& model, const CesiumGltf::Node& node) {
	std::vector<glm::dmat4> result;
	const ExtensionExtMeshGpuInstancing* ext = node.getExtension<ExtensionExtMeshGpuInstancing>();
	if (ext == nullptr || ext->attributes.empty()) {
		return result;
	}
	auto accessorFor = [&](const char* name) -> const Accessor* {
		auto it = ext->attributes.find(name);
		return it == ext->attributes.end() ? nullptr : Model::getSafe(&model.accessors, it->second);
	};
	const Accessor* translations = accessorFor("TRANSLATION");
	const Accessor* rotations = accessorFor("ROTATION");
	const Accessor* scales = accessorFor("SCALE");
	int64_t count = 0;
	for (const Accessor* a : { translations, rotations, scales }) {
		if (a != nullptr) {
			count = count == 0 ? a->count : std::min(count, a->count);
		}
	}
	if (count <= 0) {
		return result;
	}
	result.assign(static_cast<size_t>(count), glm::dmat4(1.0));
	if (translations != nullptr) {
		AccessorView<AccessorTypes::VEC3<float>> view(model, *translations);
		if (view.status() == AccessorViewStatus::Valid) {
			for (int64_t i = 0; i < count; ++i) {
				const auto& v = view[i].value;
				result[i] = glm::translate(result[i], glm::dvec3(v[0], v[1], v[2]));
			}
		}
	}
	if (rotations != nullptr) {
		QuaternionAccessorType quatView = getQuaternionAccessorView(model, rotations);
		std::visit(
				[&](auto&& view) {
					using ViewT = std::decay_t<decltype(view)>;
					if constexpr (!std::is_same_v<ViewT, std::monostate>) {
						if (view.status() != AccessorViewStatus::Valid) {
							return;
						}
						for (int64_t i = 0; i < count && i < view.size(); ++i) {
							const auto& q = view[i].value;
							using C = std::decay_t<decltype(q[0])>;
							auto norm = [](C c) -> double {
								if constexpr (std::is_floating_point_v<C>) {
									return static_cast<double>(c);
								} else {
									return std::max(static_cast<double>(c) / std::numeric_limits<C>::max(), -1.0);
								}
							};
							// glTF stores x, y, z, w; glm::dquat takes w, x, y, z
							glm::dquat quat(norm(q[3]), norm(q[0]), norm(q[1]), norm(q[2]));
							result[i] = result[i] * glm::mat4_cast(glm::normalize(quat));
						}
					}
				},
				quatView);
	}
	if (scales != nullptr) {
		AccessorView<AccessorTypes::VEC3<float>> view(model, *scales);
		if (view.status() == AccessorViewStatus::Valid) {
			for (int64_t i = 0; i < count; ++i) {
				const auto& v = view[i].value;
				result[i] = glm::scale(result[i], glm::dvec3(v[0], v[1], v[2]));
			}
		}
	}
	return result;
}

void bake_primitive(const Model& model, const MeshPrimitive& primitive, const glm::dmat4& local, std::vector<TileSurfaceData>& surfaces, std::vector<uint32_t>& indices, const FeatureTables& tables, int32_t feature) {
	PositionAccessorType positions = getPositionAccessorView(model, primitive);
	if (positions.status() != AccessorViewStatus::Valid || positions.size() == 0) {
		return;
	}
	const int64_t sourceCount = positions.size();
	if (!read_indices(model, primitive, sourceCount, indices) || indices.empty()) {
		return;
	}
	std::vector<int32_t> features = feature >= 0 ? std::vector<int32_t>(sourceCount, feature) : primitive_features(model, primitive, tables, sourceCount);
	// Without the hidden features: their triangles go, and the vertices only they used
	std::vector<uint32_t> kept; // the vertices that stay; empty = all of them
	if (std::any_of(features.begin(), features.end(), [&](int32_t f) { return tables.is_hidden(f); })) {
		const size_t corners = godot_primitive_type(primitive.mode) == Mesh::PRIMITIVE_TRIANGLES ? 3 : (godot_primitive_type(primitive.mode) == Mesh::PRIMITIVE_LINES ? 2 : 1);
		std::vector<uint32_t> number(static_cast<size_t>(sourceCount), UINT32_MAX);
		size_t out = 0;
		for (size_t i = 0; i + corners <= indices.size(); i += corners) {
			if (tables.is_hidden(features[indices[i]])) {
				continue;
			}
			for (size_t c = 0; c < corners; ++c) {
				uint32_t& n = number[indices[i + c]];
				if (n == UINT32_MAX) {
					n = static_cast<uint32_t>(kept.size());
					kept.push_back(indices[i + c]);
				}
				indices[out++] = n;
			}
		}
		indices.resize(out);
		if (kept.empty()) {
			return;
		}
	}
	const int64_t vertexCount = kept.empty() ? sourceCount : static_cast<int64_t>(kept.size());
	auto from = [&](int64_t i) { return kept.empty() ? i : static_cast<int64_t>(kept[i]); };

	NormalAccessorType normals = getNormalAccessorView(model, primitive);
	const bool hasNormals = normals.status() == AccessorViewStatus::Valid && normals.size() == sourceCount;
	TexCoordAccessorType uv0 = getTexCoordAccessorView(model, primitive, 0);
	const bool hasUv0 = std::visit(CountFromAccessor{}, uv0) == sourceCount &&
			std::visit(StatusFromAccessor{}, uv0) == AccessorViewStatus::Valid;
	TexCoordAccessorType uv1 = getTexCoordAccessorView(model, primitive, 1);
	const bool hasUv1 = std::visit(CountFromAccessor{}, uv1) == sourceCount &&
			std::visit(StatusFromAccessor{}, uv1) == AccessorViewStatus::Valid;
	// COLOR_0 is linear in glTF. Godot treats vertex colors as linear too
	// (unless FLAG_SRGB_VERTEX_COLOR is set), so pass them through unchanged.
	std::vector<Color> colors;
	auto colorIt = primitive.attributes.find("COLOR_0");
	if (colorIt != primitive.attributes.end()) {
		const Accessor* accessor = Model::getSafe(&model.accessors, colorIt->second);
		if (accessor != nullptr) {
			read_vertex_colors(model, *accessor, sourceCount, colors);
		}
	}
	const bool hasColors = !colors.empty();
	std::optional<AccessorView<AccessorTypes::VEC4<float>>> tangents;
	auto tangentIt = primitive.attributes.find("TANGENT");
	if (hasNormals && tangentIt != primitive.attributes.end()) {
		if (const Accessor* accessor = Model::getSafe(&model.accessors, tangentIt->second)) {
			tangents.emplace(model, *accessor);
			if (tangents->status() != AccessorViewStatus::Valid || tangents->size() != sourceCount) {
				tangents.reset();
			}
		}
	}
	const bool hasTangents = tangents.has_value();

	const Mesh::PrimitiveType primitiveType = godot_primitive_type(primitive.mode);
	const int32_t materialIndex = primitive.material >= 0 && primitive.material < static_cast<int32_t>(model.materials.size()) ? primitive.material : -1;

	// Merge into an existing surface with the same material and layout
	TileSurfaceData* surface = nullptr;
	for (TileSurfaceData& s : surfaces) {
		if (s.materialIndex == materialIndex && s.primitiveType == primitiveType && s.hasNormals == hasNormals &&
				s.hasUv0 == hasUv0 && s.hasUv1 == hasUv1 && s.hasColors == hasColors && s.hasTangents == hasTangents) {
			surface = &s;
			break;
		}
	}
	if (surface == nullptr) {
		TileSurfaceData& s = surfaces.emplace_back();
		s.primitiveType = primitiveType;
		s.materialIndex = materialIndex;
		s.hasNormals = hasNormals;
		s.hasUv0 = hasUv0;
		s.hasUv1 = hasUv1;
		s.hasColors = hasColors;
		s.hasTangents = hasTangents;
		surface = &s;
	}

	const glm::dmat3 linear(local);
	const glm::dmat3 normalMatrix = glm::transpose(glm::inverse(linear));
	const bool mirrored = glm::determinant(linear) < 0.0;

	const int64_t baseVertex = surface->vertices.size();
	surface->vertices.resize(baseVertex + vertexCount);
	Vector3* outVertices = surface->vertices.ptrw() + baseVertex;
	for (int64_t i = 0; i < vertexCount; ++i) {
		const auto& v = positions[from(i)].value;
		const glm::dvec3 pos(local * glm::dvec4(v[0], v[1], v[2], 1.0));
		outVertices[i] = Vector3(pos.x, pos.y, pos.z);
	}
	// Single-sided surfaces keep theirs: a triangle without width faces away or nowhere and is culled
	if (primitiveType == Mesh::PRIMITIVE_TRIANGLES && materialIndex >= 0 && model.materials[materialIndex].doubleSided) {
		remove_slivers(outVertices, static_cast<size_t>(vertexCount), indices);
	}
	if (hasNormals) {
		surface->normals.resize(baseVertex + vertexCount);
		Vector3* outNormals = surface->normals.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& n = normals[from(i)].value;
			glm::dvec3 normal = normalMatrix * glm::dvec3(n[0], n[1], n[2]);
			const double len = glm::length(normal);
			normal = len > 0.0 ? normal / len : glm::dvec3(0.0, 0.0, 1.0);
			outNormals[i] = Vector3(normal.x, normal.y, normal.z);
		}
	}
	if (hasTangents) {
		surface->tangents.resize((baseVertex + vertexCount) * 4);
		float* outTangents = surface->tangents.ptrw() + baseVertex * 4;
		for (int64_t i = 0; i < vertexCount; ++i) {
			const auto& t = (*tangents)[from(i)].value;
			glm::dvec3 tangent = linear * glm::dvec3(t[0], t[1], t[2]);
			const double len = glm::length(tangent);
			tangent = len > 0.0 ? tangent / len : glm::dvec3(1.0, 0.0, 0.0);
			outTangents[4 * i] = static_cast<float>(tangent.x);
			outTangents[4 * i + 1] = static_cast<float>(tangent.y);
			outTangents[4 * i + 2] = static_cast<float>(tangent.z);
			outTangents[4 * i + 3] = mirrored ? -t[3] : t[3];
		}
	}
	auto appendUvs = [&](const TexCoordAccessorType& view, PackedVector2Array& out) {
		out.resize(baseVertex + vertexCount);
		Vector2* outUvs = out.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			std::optional<glm::dvec2> uv = std::visit(TexCoordFromAccessor{ from(i) }, view);
			outUvs[i] = uv ? Vector2(uv->x, uv->y) : Vector2();
		}
	};
	if (hasUv0) {
		appendUvs(uv0, surface->uv0);
	}
	if (hasUv1) {
		appendUvs(uv1, surface->uv1);
	}
	if (hasColors) {
		surface->colors.resize(baseVertex + vertexCount);
		Color* outColors = surface->colors.ptrw() + baseVertex;
		for (int64_t i = 0; i < vertexCount; ++i) {
			outColors[i] = colors[from(i)];
		}
	}

	if (!features.empty()) {
		surface->features.resize(static_cast<size_t>(baseVertex), -1); // of the primitives before it, which had none
		for (int64_t i = 0; i < vertexCount; ++i) {
			surface->features.push_back(features[from(i)]);
		}
	}

	// glTF front faces are counter-clockwise, Godot's are clockwise. The
	// ECEF -> engine basis is a pure rotation, so flip the winding once
	// (unless the transform already mirrors the geometry).
	const int64_t baseIndex = surface->indices.size();
	surface->indices.resize(baseIndex + static_cast<int64_t>(indices.size()));
	int32_t* outIndices = surface->indices.ptrw() + baseIndex;
	const int32_t offset = static_cast<int32_t>(baseVertex);
	if (primitiveType == Mesh::PRIMITIVE_TRIANGLES && !mirrored) {
		for (size_t i = 0; i < indices.size(); i += 3) {
			outIndices[i] = offset + static_cast<int32_t>(indices[i]);
			outIndices[i + 1] = offset + static_cast<int32_t>(indices[i + 2]);
			outIndices[i + 2] = offset + static_cast<int32_t>(indices[i + 1]);
		}
	} else {
		for (size_t i = 0; i < indices.size(); ++i) {
			outIndices[i] = offset + static_cast<int32_t>(indices[i]);
		}
	}
}

void add_missing_tangents(const std::vector<TileMaterialData>& materials, std::vector<TileSurfaceData>& surfaces) {
	for (TileSurfaceData& surface : surfaces) {
		const bool mapped = surface.materialIndex >= 0 && surface.materialIndex < static_cast<int32_t>(materials.size()) &&
				materials[surface.materialIndex].normalImage >= 0;
		if (!mapped || surface.hasTangents || !surface.hasNormals || !surface.hasUv0 || surface.lightSprites || surface.rayOnly ||
				surface.primitiveType != Mesh::PRIMITIVE_TRIANGLES) {
			continue;
		}
		const int64_t n = surface.vertices.size();
		const Vector3* v = surface.vertices.ptr();
		const Vector3* normals = surface.normals.ptr();
		const Vector2* uv = surface.uv0.ptr();
		const int32_t* idx = surface.indices.ptr();
		std::vector<Vector3> alongU(n), alongV(n);
		for (int64_t i = 0; i + 2 < surface.indices.size(); i += 3) {
			const int32_t a = idx[i], b = idx[i + 1], c = idx[i + 2];
			const Vector3 e1 = v[b] - v[a], e2 = v[c] - v[a];
			const Vector2 d1 = uv[b] - uv[a], d2 = uv[c] - uv[a];
			const double det = double(d1.x) * d2.y - double(d2.x) * d1.y;
			if (std::abs(det) < 1.0e-12) {
				continue;
			}
			// The direction of u is needed, not its scale: weighted by the triangle's area, whatever the texture density
			const real_t sign = det < 0.0 ? -1.0f : 1.0f;
			const real_t area = e1.cross(e2).length();
			const Vector3 t = ((e1 * d2.y - e2 * d1.y) * sign).normalized() * area;
			const Vector3 w = ((e2 * d1.x - e1 * d2.x) * sign).normalized() * area;
			for (int32_t k : { a, b, c }) {
				alongU[k] += t;
				alongV[k] += w;
			}
		}
		surface.tangents.resize(n * 4);
		float* out = surface.tangents.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			const Vector3& normal = normals[i];
			Vector3 t = alongU[i] - normal * normal.dot(alongU[i]);
			if (t.length_squared() < 1.0e-16f) { // no usable UVs here: any direction in the surface
				t = normal.cross(std::abs(normal.x) < 0.9f ? Vector3(1, 0, 0) : Vector3(0, 1, 0));
			}
			t.normalize();
			out[4 * i] = t.x;
			out[4 * i + 1] = t.y;
			out[4 * i + 2] = t.z;
			out[4 * i + 3] = normal.cross(t).dot(alongV[i]) > 0.0f ? -1.0f : 1.0f;
		}
		surface.hasTangents = true;
	}
}

std::optional<glm::dvec3> primitive_local_center(const Model& model, const MeshPrimitive& primitive) {
	auto posIt = primitive.attributes.find("POSITION");
	if (posIt == primitive.attributes.end()) {
		return std::nullopt;
	}
	const Accessor* accessor = Model::getSafe(&model.accessors, posIt->second);
	if (accessor == nullptr) {
		return std::nullopt;
	}
	if (accessor->min.size() == 3 && accessor->max.size() == 3) {
		return glm::dvec3(
				(accessor->min[0] + accessor->max[0]) * 0.5,
				(accessor->min[1] + accessor->max[1]) * 0.5,
				(accessor->min[2] + accessor->max[2]) * 0.5);
	}
	PositionAccessorType view = getPositionAccessorView(model, primitive);
	if (view.status() != AccessorViewStatus::Valid || view.size() == 0) {
		return std::nullopt;
	}
	return glm::dvec3(view[0].value[0], view[0].value[1], view[0].value[2]);
}

} // namespace tile_loader
