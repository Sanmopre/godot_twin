#pragma once
// Lamps in the tiles: their light points, and the shaders that draw them.

#include <godot_cpp/classes/shader.hpp>
#include "Loader/TileGltf.h"

namespace tile_loader {

/// TileSurfaceData::ups for the lamps that are drawn by the lamp shader. Any thread.
void add_lamp_ups(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces);

/// A light sprite surface for each light material surface: the lamps are its connected triangles, with vertices at
/// the same position (within 1 cm) joined, since a lamp's faces have their own vertices for their normals. Any thread.
void add_light_sprites(const std::vector<TileMaterialData>& materials, const glm::dvec3& anchorEcef, std::vector<TileSurfaceData>& surfaces);

/// The shader of the light sprites (TileBuildOptions::lightSprites).
Ref<Shader> create_light_sprite_shader();
/// The shader of the lamps whose look depends on the viewer or the time (TileMaterialData::behaves).
Ref<Shader> create_light_lamp_shader();
/// Sets the energy, time and extinction of a light material (the lamps' or their sprites') to `state`.
void update_light_material(Material* material, const TileLightState& state);

} // namespace tile_loader
