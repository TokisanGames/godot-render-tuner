// AO globals and helpers for the demo and Sponza shaders, independent of the
// optional modules.
//
// The modules' own includes (src/modules/xegtao/xe_gtao.gdshaderinc,
// src/modules/cortao/cortao.gdshaderinc) declare these same globals and their
// helpers. This file exists so extras/ never breaks: these shaders must keep
// compiling when a module folder is deleted. An absent module simply leaves
// its global at the white default, which reads as AO = 1.0.
//
// Don't combine this file with a module include in the same shader: the
// global uniform declarations would be duplicated. A shader that wants a
// module's helper should include that module instead.
global uniform sampler2D xe_gtao_texture;
global uniform sampler2D cortao_texture;

float grt_xe_gtao(vec4 frag_coord) {
	ivec2 last = textureSize(xe_gtao_texture, 0) - 1;
	return texelFetch(xe_gtao_texture, min(ivec2(frag_coord.xy), last), 0).r;
}

float grt_cortao(vec4 frag_coord) {
	ivec2 last = textureSize(cortao_texture, 0) - 1;
	return texelFetch(cortao_texture, min(ivec2(frag_coord.xy), last), 0).r;
}

// Combined occlusion for a surface: the darker of the two module outputs.
// A shader cannot test whether a module folder exists, but it does not need
// to: a missing or inactive module publishes white (1.0), which min() ignores.
float grt_ao(vec4 frag_coord) {
	return min(grt_xe_gtao(frag_coord), grt_cortao(frag_coord));
}
