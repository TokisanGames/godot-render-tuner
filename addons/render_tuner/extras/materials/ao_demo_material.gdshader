// Demo material that consumes BOTH AO modules' Materials-mode outputs through
// the combined helper:
//
//   AO = grt_ao(FRAGCOORD);
//
// It includes extras/materials/ao_globals.gdshaderinc instead of the modules'
// own includes, so deleting an optional module folder never breaks this
// material: an absent module leaves its global at white (AO = 1.0), which
// grt_ao() ignores. A module that is merely inactive publishes white too.
// The modules' .gdshaderinc files remain the recommended include for user
// materials that only need one module.
//
// Surfaces using this shader show occlusion in Materials mode. The Sponza
// level uses its own opaque/transparency shaders with the same include, so it
// shows Materials-mode occlusion too.
shader_type spatial;

#include "res://addons/render_tuner/extras/materials/ao_globals.gdshaderinc"

uniform vec4 albedo : source_color = vec4(0.85, 0.85, 0.85, 1.0);
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap, repeat_enable;
uniform bool use_albedo_texture = false;
uniform float uv_scale = 1.0;
uniform float roughness : hint_range(0.0, 1.0) = 0.9;
// 1.0 so the occlusion is visible on direct light in this demo; the
// physically correct value for a game is 0.0 (ambient light only).
uniform float ao_light_affect : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec3 base = albedo.rgb;
	if (use_albedo_texture) {
		base *= texture(albedo_texture, UV * uv_scale).rgb;
	}
	ALBEDO = base;
	ROUGHNESS = roughness;
	AO = grt_ao(FRAGCOORD);
	AO_LIGHT_AFFECT = ao_light_affect;
}
