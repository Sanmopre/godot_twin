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

void TileFader::set_step(StandardMaterial3D* copy, int32_t step) {
	// The shader drops pixels by smoothstep(min, max, distance to the camera). The whole scene lies within a tiny part
	// of this range, so all of it gets the same share t: smoothstep(s) = t, solved for s.
	constexpr double RANGE = 1.0e6;
	const double t = static_cast<double>(step) / STEPS;
	const double s = 0.5 - std::sin(std::asin(1.0 - 2.0 * t) / 3.0);
	copy->set_distance_fade_min_distance(static_cast<float>(-s * RANGE));
	copy->set_distance_fade_max_distance(static_cast<float>((1.0 - s) * RANGE));
}

int32_t TileFader::step_of(const Group& group) {
	// The first half of the time is for the new tiles, the second for the old ones
	const double t = group.out ? 2.0 - 2.0 * group.age : 2.0 * group.age;
	return static_cast<int32_t>(std::lround(std::clamp(t, 0.0, 1.0) * STEPS));
}

Ref<Material> TileFader::faded(const Ref<Material>& material, Group& group) {
	const uint64_t id = material->get_instance_id();
	Ref<StandardMaterial3D>& copy = group.copies[id];
	if (copy.is_valid()) {
		return copy;
	}
	auto spare = m_spare.find(id);
	const bool made = spare == m_spare.end();
	if (made) {
		copy = material->duplicate();
		copy->set_distance_fade(BaseMaterial3D::DISTANCE_FADE_PIXEL_DITHER);
	} else {
		// What may have changed since it was used last: lamps and rooms are switched
		copy = spare->second;
		m_spare.erase(spare);
		const StandardMaterial3D* now = Object::cast_to<StandardMaterial3D>(material.ptr());
		copy->set_feature(BaseMaterial3D::FEATURE_EMISSION, now->get_feature(BaseMaterial3D::FEATURE_EMISSION));
		copy->set_emission(now->get_emission());
		copy->set_emission_energy_multiplier(now->get_emission_energy_multiplier());
		copy->set_next_pass(now->get_next_pass());
	}
	set_step(copy.ptr(), std::max(group.step, 1));
	if (made && on_copy) {
		on_copy(copy);
	}
	return copy;
}

void TileFader::draw_faded(Fade& fade) {
	if (!fade.drawn_faded) {
		fade.drawn_faded = true;
		for (const Part& part : fade.parts) {
			set_part_material(part.node, part.surface, faded(part.material, *fade.group));
		}
	}
}

void TileFader::draw_whole(Fade& fade) {
	if (fade.drawn_faded) {
		fade.drawn_faded = false;
		for (const Part& part : fade.parts) {
			set_part_material(part.node, part.surface, part.before);
		}
	}
}

void TileFader::start(Cesium3DTile* tile, bool out) {
	cancel(tile);
	std::shared_ptr<Group>& group = m_open[out ? 1 : 0];
	if (group == nullptr) {
		group = std::make_shared<Group>();
		group->out = out;
		group->step = out ? STEPS : 1;
		m_groups.push_back(group);
	}
	Fade& fade = m_fades[tile->get_instance_id()];
	fade.group = group;
	fade.parts = parts_of(tile);
	if (!out) {
		draw_faded(fade);
	}
}

void TileFader::fade_in(Cesium3DTile* tile) {
	start(tile, false);
}

void TileFader::fade_out(Cesium3DTile* tile) {
	start(tile, true);
}

void TileFader::cancel(Cesium3DTile* tile) {
	auto it = m_fades.find(tile->get_instance_id());
	if (it != m_fades.end()) {
		draw_whole(it->second);
		m_fades.erase(it);
	}
}

bool TileFader::is_fading_out(uint64_t tileId) const {
	auto it = m_fades.find(tileId);
	return it != m_fades.end() && it->second.group->out;
}

std::vector<Cesium3DTile*> TileFader::advance(double delta, double duration) {
	std::vector<Cesium3DTile*> gone;
	m_open[0] = m_open[1] = nullptr;
	m_idle = m_fades.empty() ? m_idle + delta : 0.0;
	if (m_idle > 60.0) {
		m_spare.clear();
	}
	for (const std::shared_ptr<Group>& group : m_groups) {
		group->age += duration > 0.0 ? delta / duration : 1.0;
		const int32_t step = step_of(*group);
		if (step != group->step && step > 0 && step < STEPS) {
			for (auto& [id, copy] : group->copies) {
				set_step(copy.ptr(), step);
			}
		}
		group->step = step;
	}
	for (auto it = m_fades.begin(); it != m_fades.end();) {
		Fade& fade = it->second;
		const Group& group = *fade.group;
		Cesium3DTile* tile = Object::cast_to<Cesium3DTile>(ObjectDB::get_instance(it->first));
		if (tile == nullptr || group.age >= (group.out ? 1.0 : 0.5)) {
			if (tile != nullptr) {
				draw_whole(fade);
				if (group.out) {
					gone.push_back(tile);
				}
			}
			it = m_fades.erase(it);
			continue;
		}
		if (group.out && group.step < STEPS) {
			draw_faded(fade); // (whole until the new tiles are)
		}
		++it;
	}
	// The copies of the groups that are through are free again
	for (size_t i = 0; i < m_groups.size();) {
		if (m_groups[i].use_count() == 1) {
			for (auto& [id, copy] : m_groups[i]->copies) {
				m_spare.emplace(id, copy);
			}
			m_groups.erase(m_groups.begin() + i);
		} else {
			++i;
		}
	}
	return gone;
}

void TileFader::clear() {
	m_fades.clear();
	m_groups.clear();
	m_open[0] = m_open[1] = nullptr;
	m_spare.clear();
}
