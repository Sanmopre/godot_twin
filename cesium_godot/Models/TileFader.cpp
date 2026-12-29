#include "TileFader.h"

#include "Cesium3DTile.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/standard_material3d.hpp>
#include <godot_cpp/core/object.hpp>
#include <algorithm>
#include <cmath>

using namespace godot;

namespace {
void set_part_material(uint64_t node, int32_t surface, const Ref<Material>& material) {
	Object* object = ObjectDB::get_instance(node);
	if (surface < 0) {
		if (GeometryInstance3D* instance = Object::cast_to<GeometryInstance3D>(object)) {
			instance->set_material_override(material);
		}
	} else if (MeshInstance3D* instance = Object::cast_to<MeshInstance3D>(object)) {
		if (surface < instance->get_surface_override_material_count()) {
			instance->set_surface_override_material(surface, material);
		}
	}
}
} // namespace

std::vector<TileFader::Part> TileFader::parts_of(Cesium3DTile* tile) {
	std::vector<Part> parts;
	auto surfaces = [&](MeshInstance3D* node) {
		const Ref<Mesh> mesh = node->get_mesh();
		if (mesh.is_null() || node->get_material_override().is_valid()) {
			return; // (restyled from outside: left alone)
		}
		for (int32_t i = 0; i < mesh->get_surface_count(); ++i) {
			const Ref<Material> before = node->get_surface_override_material(i);
			parts.push_back({ node->get_instance_id(), i, before, before.is_valid() ? before : mesh->surface_get_material(i) });
		}
	};
	surfaces(tile);
	for (int32_t i = 0; i < tile->get_child_count(); ++i) {
		if (MeshInstance3D* extra = Object::cast_to<MeshInstance3D>(tile->get_child(i))) {
			surfaces(extra);
		}
	}
	const TypedArray<MultiMeshInstance3D> batches = tile->get_instanced_batches();
	for (int64_t i = 0; i < batches.size(); ++i) {
		MultiMeshInstance3D* node = Object::cast_to<MultiMeshInstance3D>(batches[i]);
		const Ref<MultiMesh> multimesh = node != nullptr ? node->get_multimesh() : Ref<MultiMesh>();
		const Ref<Mesh> mesh = multimesh.is_valid() ? multimesh->get_mesh() : Ref<Mesh>();
		// Tiles loaded before fading was switched on have prototypes with several materials: these cannot fade
		if (mesh.is_null() || mesh->get_surface_count() != 1) {
			continue;
		}
		const Ref<Material> before = node->get_material_override();
		parts.push_back({ node->get_instance_id(), -1, before, before.is_valid() ? before : mesh->surface_get_material(0) });
	}
	parts.erase(std::remove_if(parts.begin(), parts.end(), [](const Part& p) { return Object::cast_to<StandardMaterial3D>(p.material.ptr()) == nullptr; }), parts.end());
	return parts;
}

Ref<Material> TileFader::faded(const Ref<Material>& material, int32_t step) {
	Ref<Material>& copy = m_materials[{ material->get_instance_id(), step }];
	if (copy.is_null()) {
		Ref<StandardMaterial3D> m = material->duplicate();
		// The shader drops pixels by smoothstep(min, max, distance to the camera). The whole scene lies within a tiny part
		// of this range, so all of it gets the same share t: smoothstep(s) = t, solved for s.
		constexpr double RANGE = 1.0e6;
		const double t = static_cast<double>(step) / STEPS;
		const double s = 0.5 - std::sin(std::asin(1.0 - 2.0 * t) / 3.0);
		m->set_distance_fade(BaseMaterial3D::DISTANCE_FADE_PIXEL_DITHER);
		m->set_distance_fade_min_distance(static_cast<float>(-s * RANGE));
		m->set_distance_fade_max_distance(static_cast<float>((1.0 - s) * RANGE));
		copy = m;
		if (on_copy) {
			on_copy(copy);
		}
	}
	return copy;
}

void TileFader::show(Fade& fade, int32_t step) {
	if (step == fade.step) {
		return;
	}
	fade.step = step;
	for (const Part& part : fade.parts) {
		set_part_material(part.node, part.surface, step >= STEPS ? part.before : faded(part.material, std::max(step, 1)));
	}
}

TileFader::Fade& TileFader::start(Cesium3DTile* tile) {
	cancel(tile);
	Fade& fade = m_fades[tile->get_instance_id()];
	fade.parts = parts_of(tile);
	fade.step = STEPS;
	return fade;
}

void TileFader::fade_in(Cesium3DTile* tile) {
	show(start(tile), 1);
}

void TileFader::fade_out(Cesium3DTile* tile) {
	start(tile).out = true;
}

void TileFader::cancel(Cesium3DTile* tile) {
	auto it = m_fades.find(tile->get_instance_id());
	if (it != m_fades.end()) {
		show(it->second, STEPS);
		m_fades.erase(it);
	}
}

bool TileFader::is_fading_out(uint64_t tileId) const {
	auto it = m_fades.find(tileId);
	return it != m_fades.end() && it->second.out;
}

std::vector<Cesium3DTile*> TileFader::advance(double delta, double duration) {
	std::vector<Cesium3DTile*> gone;
	m_idle = m_fades.empty() ? m_idle + delta : 0.0;
	if (m_idle > 60.0 && !m_materials.empty()) {
		m_materials.clear();
	}
	for (auto it = m_fades.begin(); it != m_fades.end();) {
		Cesium3DTile* tile = Object::cast_to<Cesium3DTile>(ObjectDB::get_instance(it->first));
		Fade& fade = it->second;
		fade.age += duration > 0.0 ? delta / duration : 1.0;
		// The first half of the time is for the new tiles, the second for the old ones
		const double t = fade.out ? 2.0 - 2.0 * fade.age : 2.0 * fade.age;
		if (tile == nullptr || (fade.out ? t <= 0.0 : t >= 1.0)) {
			if (tile != nullptr) {
				show(fade, STEPS);
				if (fade.out) {
					gone.push_back(tile);
				}
			}
			it = m_fades.erase(it);
			continue;
		}
		show(fade, static_cast<int32_t>(std::lround(std::clamp(t, 0.0, 1.0) * STEPS)));
		++it;
	}
	return gone;
}

void TileFader::clear() {
	m_fades.clear();
	m_materials.clear();
}
