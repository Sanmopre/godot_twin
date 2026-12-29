// Areas of the ground whose city lights the host dims or switches off (NightLights.set_light_area): circles seen from
// above. The last one that holds a point decides.
const int MAX_LIGHT_AREAS = 16;
uniform int light_area_count = 0;
uniform vec4 light_areas[MAX_LIGHT_AREAS]; // world centre, radius (m)
uniform vec4 light_area_levels[MAX_LIGHT_AREAS]; // world up there, brightness 0..1

float light_area_level(vec3 world) {
	float level = 1.0;
	for (int i = 0; i < min(light_area_count, MAX_LIGHT_AREAS); i++) {
		vec3 d = world - light_areas[i].xyz;
		d -= light_area_levels[i].xyz * dot(d, light_area_levels[i].xyz);
		if (dot(d, d) <= light_areas[i].w * light_areas[i].w) {
			level = light_area_levels[i].w;
		}
	}
	return level;
}
