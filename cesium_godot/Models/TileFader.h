#ifndef TILE_FADER_H
#define TILE_FADER_H

#include <godot_cpp/classes/geometry_instance3d.hpp>
#include <godot_cpp/classes/material.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <cstdint>
#include <functional>
#include <map>
#include <vector>

class Cesium3DTile;

/// Soft changes between the levels of detail of a tileset. The tiles of the new level appear as a pattern of pixels over
/// the old ones, which stay whole meanwhile and then disappear the same way, so there is never a hole to see through.
/// Made with the distance fade of StandardMaterial3D; surfaces with other materials (water, light sprites) switch at once.
/// Main thread only.
class TileFader {
public:
	/// The tile has just been shown in place of another one.
	void fade_in(Cesium3DTile* tile);
	/// The tile has been replaced: it stays in the tree until advance() hands it back.
	void fade_out(Cesium3DTile* tile);
	/// Whole again, at once (a tile on its way out is needed again).
	void cancel(Cesium3DTile* tile);
	bool is_fading_out(uint64_t tileId) const;
	/// Moves all fades on by `delta` of a change that takes `duration` seconds. Returns the tiles that have faded out.
	std::vector<Cesium3DTile*> advance(double delta, double duration);
	size_t count() const { return m_fades.size(); }
	/// Forgets everything (the tiles are gone).
	void clear();
	/// Called with every copy of a material that is made for a fade, so that who changed the first can change it too.
	std::function<void(const godot::Ref<godot::Material>&)> on_copy;

private:
	static constexpr int32_t STEPS = 16;
	/// A surface that fades; surface -1: the material override of the node (multimeshes have no other).
	struct Part {
		uint64_t node = 0;
		int32_t surface = -1;
		godot::Ref<godot::Material> before; // the override it had, if any
		godot::Ref<godot::Material> material; // what it is drawn with
	};
	struct Fade {
		bool out = false;
		double age = 0.0; // 0 to 1 over the whole change
		int32_t step = -1;
		std::vector<Part> parts;
	};
	std::map<uint64_t, Fade> m_fades; // by the instance id of the tile
	/// Copies of the materials for each step, shared by all tiles, kept for a while: Godot compiles the shader of a
	/// copy again when the last one with the same settings has gone.
	std::map<std::pair<uint64_t, int32_t>, godot::Ref<godot::Material>> m_materials;
	double m_idle = 0.0;

	static std::vector<Part> parts_of(Cesium3DTile* tile);
	godot::Ref<godot::Material> faded(const godot::Ref<godot::Material>& material, int32_t step);
	void show(Fade& fade, int32_t step);
	Fade& start(Cesium3DTile* tile);
};

#endif
