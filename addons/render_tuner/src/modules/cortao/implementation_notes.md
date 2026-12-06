# CORTAO implementation notes

How this module works and how it differs from upstream CORTAO. For the
module contract GRT expects, see `design_notes.md` at the repository root.

**Pinned version: CORTAO v1.0.3.** All references to “CORTAO” below mean that
reference implementation unless stated otherwise. `cortao_effect.gd` is a
Godot compositor port of CORTAO (Circular Occluder Ray-Traced Ambient
Occlusion).

## Pipeline

Four imported compute shaders:

1. `cortao_prepass.glsl` — packs linear view-space depth and a low-precision
   normal into a mipmapped `R32_UINT` buffer (`packed_data`). Sky is encoded
   as zero.
2. `cortao_main.glsl` — raytraces circular occluders against the mipmapped
   packed data, using the occluder lookup table. Writes R8 occlusion.
3. `cortao_filter.glsl` — depth/normal-sensitive spatial filter with
   configurable passes; applies `pow(occlusion, intensity)` at output.
4. `cortao_apply.glsl` — Multiply mode: reads resolved HDR color and darkens
   it. Sky pixels (reverse-Z depth exactly 0) are left alone.

In Materials mode the filter result is published as `cortao_texture` right
after the depth prepass. In Multiply mode the apply pass runs after
transparents. Both modes share the same filter output, so intensity is
applied once, in the filter.

## Imported permutations

CORTAO used to compile GLSL text at runtime with defines injected. It now
uses imported SPIR-V exactly like XeGTAO:

- Every `.glsl` starts with `#[compute]` (required for Godot's GLSL importer
  to recognize the stage).
- `cortao_main.glsl` begins with a `#[versions]` table containing all 12
  `(sample_count, ray_count)` pairs in `AO_SCHEMA`: `s4_r8` … `s32_r32`.
  `VERSION_DEFINES` appears immediately after `#version`.
- The effect calls `get_spirv("s%d_r%d")` and creates a pipeline for the
  selected version. Changing sample/ray count at runtime swaps pipelines; no
  glslang initialization or text compile happens in-game.
- The table and `AO_SCHEMA` must stay in sync. The other three shaders have
  one default version.

The importer requires `#[versions]` before `#[compute]`. The importer supports
this on 4.3 through 4.8 (verified on 4.3 and 4.7.2). The `cortao_main.res` is
about 334 KiB because it contains 12 compiled permutations.

## Occluder lookup tables

All three `tables/*.bin` files are used and needed:

| Rays | File | Format |
| --- | --- | --- |
| 8 | `24x24x16x8_R8_UINT.bin` | `R8_UINT` |
| 16 | `24x24x16x16_R16_UINT.bin` | `R16_UINT` |
| 32 | `24x24x16x32_R32_UINT.bin` | `R32_UINT` |

They are 24×24×16 (width × height × occluder-radius slices). The main pass
precomputes which rays are blocked for a given tangent-space direction and
radius, which is what makes CORTAO competitive. The table's ray count must
match `CORTAO_RAY_COUNT`; the UI exposes 8/16/32, so all three are reachable.
Higher-resolution tables in upstream are only useful above 32 samples and are
not shipped.

Integer-texture `SampleLevel`/`Gather` is core on Vulkan. On Godot's D3D12
backend (SPIR-V → NIR → DXIL), it requires the optional
`AdvancedTextureOpsSupported` capability from
`D3D12_FEATURE_DATA_D3D12_OPTIONS14`. A GPU can report Shader Model 6.7 and
still lack it. Vulkan has no such requirement. Godot's D3D12 init does not
query OPTIONS14, so the failure would surface at pipeline creation.

## Projection, depth and normals

- Godot Forward+ uses **reverse-Z**: depth 0 is the far plane, 1 is the near
  plane. CORTAO's `nearPlane`/`farPlane` are named along the depth axis, so
  the effect passes the depth-0 distance (far plane) as `nearPlane` and the
  depth-1 distance (near plane) as `farPlane`. Both come from the projection
  matrix (`m23/m22` and `m23/(m22+1)`), including infinite-far-plane cases.
- `flipY` is derived from the sign of the projection matrix's Y entry, since
  Godot bakes the Vulkan Y flip into its projection.
- The port compiles with `CORTAO_PERSPECTIVE_PROJECTION 1`; orthographic
  cameras are not supported.
- Normals are read from Godot's `normal_roughness` buffer, which stores the
  view-space normal best-fit scaled and quantized to 8 bits per component.
  `normalize(xyz * 2 - 1)` decodes it exactly; the 8-bit quantization is the
  precision floor. A depth-derived reconstruction was tried and removed: as a
  screen-space derivative it shifts with the camera and shimmers in motion.
- The packed data is sampled nearest + clamp-to-border with border 0, so
  off-screen reads become sky.
- Sky pixels are written as full visibility in both the main and filter
  passes, so neither Materials nor Multiply consumers read stale data.

## Differences from upstream CORTAO

- **Occlusion-only port.** Upstream v1.0.3 supports optional bent normals
  (analytic, or dedicated 8/16-ray bent-normal LUTs). This port's
  `cortao_writeResult()` ignores the bent-normal and tangent-space
  arguments and writes only the occlusion value to `R8_UNORM`. No
  bent-normal tables are shipped.
- **No temporal filter.** This is upstream behavior, not a missing Godot
  feature: CORTAO v1.0.3 has a spatial filter and explicitly relies on
  external TAA/upscalers for temporal accumulation. `temporal_noise` only
  rerandomizes the dither pattern (`Engine.get_frames_drawn()` feeds the
  seed); it is useful with TAA, not a replacement for it.
- **16-bit math off.** The generator hardcodes `CORTAO_16_BIT 0` to keep the
  GLSL simple and avoid DXIL `shaderFloat16`/`storageBuffer16BitAccess`
  validation risk. Upstream reports a performance gain (not a quality gain)
  from fp16 on native-fp16 hardware.
- **Filter flags.** The port compiles with `CORTAO_LARGE_FILTER 1` and
  `CORTAO_FILTER_SYMMETRY 1` (upstream defaults are 0), giving a wider,
  symmetric spatial filter. `denoise_passes` repeats the filter.
- **No pre-SM 6.7 workaround.** Upstream's integer-texture workarounds
  (float-packed depth, UNORM tables, RGBA8 gather) are deferred. The fast
  path is the only path, so D3D12 needs Advanced Texture Ops.
- **A standalone CACAO-style edge-aware denoiser was tried and removed.** An
  edge-aware blur preserves interior detail *by design* (its softness knob
  only governs blur across silhouettes), so it could not smooth the interior
  noise that dominates without temporal accumulation. The built-in filter
  with more passes (plus TAA) does that better.
- **Perspective only**, as noted above.
- **Godot wrapper:** view-space convention matches CORTAO (-Z forward), sky
  handling, reverse-Z remapping, imported permutations, shared-texture
  publishing and the `intensity` exponent are integration choices.
- **"v1" is the port's scope label**, not an upstream version number. Upstream
  is v1.0.3; there is no "v2" being withheld.

## Generator and pinned source

The addon folder contains only runtime code: the effect script, includes,
compiled shader sources, lookup tables, and licences. The upstream reference
files needed to *regenerate* the shaders live under `tools/` instead (a
local development folder, not part of the published repository):

- `tools/generate_cortao_shaders.py` — the generator.
- `tools/cortao_upstream/CORTAOBase.h`, `CORTAOPrepass.h`,
  `CORTAOMainPass.h`, `CORTAOFilterPass.h` — the four pinned CORTAO v1.0.3
  algorithm headers the generator concatenates.

These headers are **not** compute shaders and are never loaded at runtime.
They are C-preprocessor-style text shared by the reference implementation;
Godot's `RDShaderFile` importer has no include system, so the generator
flattens `CORTAOBase.h` + the relevant pass header into each single-file
shader, strips the upstream license from included headers, and emits it once.
Other upstream files (the reference `.glsl` entry points, parameter structs,
README) are not needed for generation and are not vendored.

Run from the repository root after replacing the headers with a new upstream
version:

```sh
python3 tools/generate_cortao_shaders.py
```

It emits:

- the `#[compute]` stage marker;
- the `#[versions]` table and `VERSION_DEFINES` for the main pass;
- the Godot wrapper for each pass (bindings, input/output callbacks, main
  function);
- the current filter/16-bit/projection defines.

The algorithm code is upstream-verbatim apart from those wrappers. The
generated files are checked against the repository; rerunning the generator
without an upstream change must produce byte-identical output. If a new
version adds or changes `AO_SCHEMA` permutations, update the `VERSIONS` table
in the generator and keep it in sync with `CortaoEffect.AO_SCHEMA`.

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
- No wave-size or immutable-sampler control in RenderingDevice, so upstream's
  AMD `WaveSize(64)` and inline-sampler optimizations are not expressible.
