# XeGTAO implementation notes

How this module works and how it differs from the reference
implementations. For the module contract GRT expects, see
`design_notes.md` at the repository root.

`xe_gtao_effect.gd` is a Godot compositor port of Intel's XeGTAO
(*Practical Real-Time Strategies for Accurate Indirect Occlusion*, Jimenez
et al. 2016), vendored from Tom Wor's Godot port.

## Pipeline

Five imported compute shaders, one pipeline each:

1. `xe_gtao_prefilter_depths.glsl` — converts hardware reverse-Z depth into
   view-space depth.
2. `xe_gtao_depth_mip.glsl` — builds the 5-level view-space depth MIP chain.
3. `xe_gtao_main.glsl` — ground-truth AO from the depth MIPs and the depth
   prepass normals; also writes depth edges. Output is R8 occlusion scaled by
   `XE_GTAO_OCCLUSION_TERM_SCALE` to stay in range before denoising.
4. `xe_gtao_denoise.glsl` — edge-aware 3×3 blur driven by the depth edges;
   the last pass restores the occlusion term scale.
5. `xe_gtao_apply.glsl` — Multiply mode: darkens resolved HDR color.

Quality presets are `(slices, steps)` = Low `(1,2)`, Medium `(2,2)`,
High `(3,3)`, Ultra `(9,3)`, matching XeGTAO's presets. The effect uses
`access_resolved_depth`, normal-roughness access and, for Multiply,
resolved color.

## Materials publishing

The effect maintains a render-thread R8 `_shared` texture and a `_published`
alias. Publishing has two Godot-specific constraints:

- `RenderingServer.global_shader_parameter_set()` must be called on the
  **main thread**; a call issued on the render thread does not reach material
  bindings.
- The per-frame clear-to-white must happen at the **start of the effect's own
  render callback**, not in a queued `frame_pre_draw` hook: the queued clear
  can execute after the effect's write and wipe the result before materials
  read it.

## Differences from Intel's XeGTAO / the vendored port

Tom Wor's Godot port targets Forward+ with compositor effects and
`Texture2DRD`. It chooses an AO-only compositor module: Intel's optional
directional/bent-normal component and the reference implementation's
HLSL/D3D12-specific paths are not part of the Godot port. Mobile can run
compositor effects, but this port depends on Forward+'s normal-roughness
buffer; Compatibility cannot run compositor effects.

- **AO only.** The ports implement the AO integral and spatial denoise, not
  XeGTAO's optional directional component / bent normals (normal cones).
  Output is a single R8 occlusion value; there is no bent-normal buffer.
- **No temporal accumulation.** Upstream XeGTAO also relies on external TAA
  for temporal accumulation; the port provides the spatial denoiser only.
  The `temporal_noise` setting rerandomizes the sample pattern for TAA; it is
  not a temporal filter.
- **Depth MIP chain** is used instead of the upstream compute path's full
  resource set, matching the Godot compute port.
- **Godot integration:** the module is a plain folder under `src/modules/`, not a
  separate addon. Upstream's `plugin.gd`/`plugin.cfg`, READMEs and `.git` are
  stripped; shader paths resolve relative to the effect script; the white
  default lives at `shared/white.png`. This repository adds the schema/UI
  methods, the shader-global registration and the main-thread publishing
  described above.

## Shared Godot limits

- Forward+ only: both modules read Forward+'s `normal_roughness` buffer.
  Mobile has none, so the effect skips; Compatibility has no compositor
  effects.
- No bent normals: Godot has no compositor hook to feed them into Forward+
  ambient lighting (4.5+ bent normals are a per-material texture).
- No temporal history buffers for compositor effects; `temporal_noise` only
  helps TAA integrate the per-frame dither.
- `create_texture` takes 9 arguments on 4.3 and 10 on 4.4+; both modules use a
  `callv` wrapper. Do not replace it with a direct call.
