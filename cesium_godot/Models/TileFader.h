#ifndef TILE_FADER_H
#define TILE_FADER_H

#include <godot_cpp/classes/geometry_instance3d.hpp>
#include <godot_cpp/classes/standard_material3d.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <vector>

class Cesium3DTile;

/// Soft changes between the levels of detail of a tileset. The tiles of the new level appear as a pattern of pixels over
/// the old ones, which stay whole meanwhile and then disappear the same way, so there is never a hole to see through.
/// Made with the distance fade of StandardMaterial3D; surfaces with other materials (water, light sprites) switch at once.
/// Every tile that is changing is drawn with copies of its materials, set once when its change begins and taken away at its
/// end; in between only the copies' fade moves on. Main thread only.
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
	/// The tiles whose change began together: they share one faded copy of each material, whose fade moves on with them.
	struct Group {
		bool out = false;
		double age = 0.0; // 0 to 1 over the whole change
		int32_t step = -1; // of the copies, 1 to STEPS
		std::map<uint64_t, godot::Ref<godot::StandardMaterial3D>> copies; // by the instance id of the material
	};
	struct Fade {
		std::shared_ptr<Group> group;
		bool drawn_faded = false;
		std::vector<Part> parts;
	};
	std::map<uint64_t, Fade> m_fades; // by the instance id of the tile
	std::vector<std::shared_ptr<Group>> m_groups;
	/// Groups that tiles still join: those begun since the last advance(), one for each direction.
	std::shared_ptr<Group> m_open[2];
	/// Copies no group uses now, for the next fades. Kept for a while: Godot compiles the shader of a copy again when the
	/// last one with the same settings has gone.
	std::multimap<uint64_t, godot::Ref<godot::StandardMaterial3D>> m_spare;
	double m_idle = 0.0;

	static std::vector<Part> parts_of(Cesium3DTile* tile);
	godot::Ref<godot::Material> faded(const godot::Ref<godot::Material>& material, Group& group);
	static void set_step(godot::StandardMaterial3D* copy, int32_t step);
	/// How far the tiles of a group have appeared, 0 to STEPS.
	static int32_t step_of(const Group& group);
	void draw_faded(Fade& fade);
	void draw_whole(Fade& fade);
	void start(Cesium3DTile* tile, bool out);
};

#endif
