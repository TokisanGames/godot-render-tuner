// CORTAO ambient occlusion for spatial shaders. Needs the `cortao_texture`
// shader global (declared in project.godot) and a CortaoEffect in MATERIALS
// mode on every camera that draws these materials, at intensity 0 for cameras
// that shouldn't show occlusion: a camera without one sees the occlusion of
// the view drawn before it, if any.
//
//   #include "res://addons/render_tuner/src/modules/cortao/cortao.gdshaderinc"
//
//   void fragment() {
//       AO = cortao(FRAGCOORD);
//       AO_LIGHT_AFFECT = 0.0; // 0 = ambient light only, 1 = direct light too
//   }
global uniform sampler2D cortao_texture;

// All views share the texture, which fits the largest one, so it's read by
// pixel rather than by screen UV. Right after a view grows it's briefly
// smaller than the view.
float cortao(vec4 frag_coord) {
	ivec2 last = textureSize(cortao_texture, 0) - 1;
	return texelFetch(cortao_texture, min(ivec2(frag_coord.xy), last), 0).r;
}
