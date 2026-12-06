#[compute]

// CORTAO "multiply" apply mode (test-ao port): darkens the rendered HDR
// colour by the occlusion, for materials that can't sample the AO themselves.
// Upstream algorithm: Copyright (c) 2026 Daniel Isheden, MIT licence
// (see addons/render_tuner/src/modules/cortao/LICENSE.txt). Sky pixels
// (reverse-Z depth 0.0) are left alone.

#version 450

#extension GL_EXT_samplerless_texture_functions : require

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform restrict image2D color_image;
layout(set = 0, binding = 1) uniform sampler2D ao_texture;
layout(set = 0, binding = 2) uniform texture2D depth_buffer;

layout(push_constant, std430) uniform Params {
	ivec2 size;
	float pad0;
	float pad1;
} params;

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(pixel, params.size))) {
		return;
	}
	// Reverse-Z: the sky is cleared to exactly 0.0. The filter pass has
	// already applied the intensity.
	if (texelFetch(depth_buffer, pixel, 0).r <= 0.0) {
		return;
	}
	float ao = texelFetch(ao_texture, pixel, 0).r;
	vec4 color = imageLoad(color_image, pixel);
	color.rgb *= ao;
	imageStore(color_image, pixel, color);
}
