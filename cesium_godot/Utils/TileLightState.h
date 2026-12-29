#pragma once

#include <cstdint>
#include <map>
#include <string>

/// What the host and the time of day make of the lights (glTF material extras.light): the energy of a light material is
/// its glTF strength times energy_of(its group, its hours).
struct TileLightState {
	float scale = 1.0f; // Cesium3DTileset::light_emission_scale
	float night = 1.0f; // 0 by day .. 1 at night, for the lights with extras.light_hours
	float time = 0.0f; // s, for the flashing ones
	float extinction = 0.0f; // 1/m: haze and fog between the lights and the camera
	std::map<std::string, float> levels; // group (a path such as "airport/SVQ", or the start of one) -> brightness

	/// The level of the longest entry that `group` is or lies under; 1 without one.
	float level(const std::string& group) const {
		for (size_t end = group.size(); end != std::string::npos && end > 0; end = group.rfind('/', end - 1)) {
			auto it = levels.find(group.substr(0, end));
			if (it != levels.end()) {
				return it->second;
			}
		}
		return 1.0f;
	}

	/// hours: 0 always, 1 at night only, 2 by day only (TileMaterialData::lightHours).
	float energy_of(const std::string& group, int32_t hours) const {
		return scale * level(group) * (hours == 1 ? night : hours == 2 ? 1.0f - night : 1.0f);
	}
};
