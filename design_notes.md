# Godot Render Tuner Design Notes

This file is for contributors. It explains what the plugin is, how the pieces
fit together, how the module ports differ from reference implementations, Godot limitations, and design decisions.


## 1 Repository layout


```text
Files within addons/render_tuner/
plugin.cfg                 plugin manifest

src/
  editor_plugin.gd         registers the autoload + shader globals
  grt_autoload.gd          apply/save settings, tuner hotkey, tuner session
  grt_tuner.gd             spawns hud/control panel/flycam, hotkeys, save batching
  grt_panel.gd             control panel - reads from grt_settings
  grt_hud.gd               top-left fps/gpu-time/fov
  grt_fly_camera.gd        fly camera
  grt_input_shim.gd        root-level look/wheel/hotkey shim; grabs input from the host
  grt_scene.gd             resolved host view: environment/sun/lights/camera (tiered search)
  grt_scene_toggles.gd     diagnostic toggles: textures/lighting/sky off (whole-tree walk)
  grt_config_store.gd      read/write grt_config.ini in res:// or user://
  grt_log.gd               GRT_DEBUG-gated logging helpers
  grt_prefs.gd             GRT's own prefs (hotkey, apply-at-start, persist)

src/effects/
  grt_effects.gd           effect family/selection model (ao, gi; built-ins + modules)
  grt_effect_provider.gd   one discovered module's settings interface (schema, apply)

src/settings/
  grt_settings.gd          keyed facade: get_value/set_value/reset per source; deltas
  grt_settings_catalog.gd  section registry: merges interface contributions, orders sections
  grt_settings_provider.gd provider base: live object, baseline, defaults, contributions
  grt_schema_builder.gd    ClassDB introspection: filters, auto-labels, ranges
  grt_property_enum.gd     live-Object interface (Environment/Viewport/sun properties)
  grt_rendering_server.gd  RenderingServer quality interface (seeded, no getters)
  grt_project_settings.gd  restart-required ProjectSettings interface (used sparingly)

modules/                   optional, deletable effects; only referenced at runtime
  xegtao/                  XeGTAO module (effect + shaders)
  cortao/                  CORTAO module (effect + shaders + ray tables)

extras/materials/
  ao_demo_material.gdshader   demo ShaderMaterial for Materials mode
  ao_globals.gdshaderinc      deletion-safe globals/helpers used by the demo + Sponza

shared/white.png             1x1 white default for both shader globals

tools/
  headless_check.gd/.tscn    hermetic runtime smoke test (all Godot versions)
  gpu_check.gd/.tscn         llvmpipe/GPU render + module diagnostic
  extract_sponza_materials.* one-shot demo asset maintenance
  generate_cortao_shaders.py regenerates the CORTAO compute shaders
  cortao_upstream/*.h        pinned CORTAO v1.0.3 headers for the generator

grt_demo/                   demo scene (Sponza + host camera + demo game logic)
```

The whole app is an overlay: the top-left frame-stats readout is the **hud**,
the right-hand settings list is the **panel**, and the fly camera + input shim
+ session wiring together form the **tuner session**.

**Section/panel layering:** the settings catalog is generic — it only stores,
orders, and persists section metadata. All engine-specific knowledge lives in
the interface files (`grt_property_enum.gd`, `grt_rendering_server.gd`,
`grt_project_settings.gd`, `grt_effect_provider.gd`), which declare
contributions: a section id, a filter or explicit key list, and optional
per-key overrides. The panel renders whatever the merged schema exposes, so
adding a setting or a section never touches the panel.



## 3. Runtime architecture

### Editor plugin

`render_tuner_plugin.gd` runs only in the editor. On activation and on every
editor start it:

1. Ensures the `GRT` autoload points at `src/grt_runtime.gd`.
2. Ensures the two shader globals (`xe_gtao_texture`, `cortao_texture`) are
   registered, with `shared/white.png` as the default.
3. Removes both on deactivation so an exported project does not keep dead
   settings.

Registration is idempotent. The globals are also declared in
`project.godot`'s `[shader_globals]` section, because the RenderingServer
loads globals from project settings at startup; the plugin call covers
projects where the entry is missing or was removed.

### Autoload (`GRTRuntime`)

The autoload is the plugin's only footprint in a running game. With the
plugin installed and no session open it consumes **no per-frame time**: there
is no polling `_process` at all. It reacts to events only:

- **Scene content arriving** — `SceneTree.node_added`, filtered cheaply to
  `WorldEnvironment` nodes and direct children of the root (scene roots,
  loading screens, UI layers). A deferred apply then wires the providers for
  the current scene (environment, sun, camera) and — when the overlay's
  "load environment settings at start" setting is on — restores the saved
  config (`[global]`, then the scene's section over per-key). While a tuner
  session is open the providers are re-wired but saved state is **not**
  re-applied, so it cannot clobber the operator's live changes.
- **The overlay hotkey** — `Ctrl+Alt+<key>` (default F1, rebindable in the
  overlay), detected from unhandled key events; no InputMap entries. The
  combo is deliberately awkward so host games are unlikely to consume it. In
  exported builds the hotkey only works when the overlay's "overlay in
  exported game" setting is on (default off).

The scene's existing SSAO state is always **read** (adoption) so the panel
mirrors reality, but nothing is written until the operator changes something.
If the plugin is disabled, the autoload early-exits.

### Tuner session (`GRTTuner`)

There is no scene node. Pressing the hotkey makes the autoload spawn a
`GRTTuner` session, which:

- snapshots the host state (tree pause, mouse mode) and pauses the game;
- spawns a `GRTFlyCamera` copying the currently active camera's transform and
  FOV (never reparenting or reconfiguring the game's camera), with its own
  camera-attributes copy so the host's DOF cannot blur the tuner view;
- builds the settings panel, HUD and root-level input catcher in a root
  `CanvasLayer` raised above the game's UI, using Godot's default theme;
- re-points the AO manager's camera to the fly camera.

Closing (the hotkey again, or the X button in the panel corner) frees all of
that, restores the snapshotted pause state and mouse mode, and hands the AO
manager's camera back to the game's current camera — the game resumes exactly
as it was, with whatever tuning the operator saved (or changed in-session).

### Adopting the host environment

With no saved `grt_config.ini`, GRT starts from its defaults (everything
disabled) and then **reads** the scene's existing state instead of
overwriting it:

- **AO/SSAO** — `GRTAOManager.configure()` adopts the environment's SSAO: if
  the host already has SSAO enabled, that becomes the active mode with the
  environment's own values; otherwise the mode stays Disabled and the
  environment is untouched.
- **AA (MSAA/FXAA/TAA/debanding), SSIL, SSR, contact shadows** — these are
  read live from the viewport, environment and sun, so the panel shows the
  host's current values with no adoption step and writes nothing until the
  user moves a control.
- **SSAO/SSIL quality** — global renderer state with no getter; seeded once
  from ProjectSettings.

Saved `grt_config.ini` state is restored after adoption and wins over the
host's values.

Hosts can swap their environment or sun after startup (boot code may free the
scene's `Sky3D` and add a replacement wherever it owns its world). The tuner
session re-resolves the live environment/sun — immediately when a cached light is
freed, and otherwise on a 2-second recheck — and the providers replay what
had been applied: the AO manager re-applies its active mode, the render
options replay their SSIL/SSR/contact values onto the replacement, the
sky/lighting/textures toggles re-apply to the new scene, and the panel's sun
sliders are (re)targeted at the new light. Re-adoption of the host SSAO
happens only while nothing has been restored or user-edited yet, so a swap
can never override the user's choices.

### No host depth of field

A camera without its own attributes inherits the World3D's
`camera_attributes` (set by `WorldEnvironment`), and a host may drive DOF on
that shared resource (an autofocus camera rig can). The fly camera
therefore always carries its **own copy** of the host attributes with both
DOF directions forced off — exposure/auto-exposure are kept, blur is not.
When the host has no attributes (or its WorldEnvironment goes away), the
camera carries none. The copy is re-synced when the host's attributes
instance changes; the host can never re-enable DOF on the tuner's camera.

### Hotkeys

GRT never touches InputMap. Hotkeys are raw physical keycodes. A root-level
`GRTInputCatcher` (`_input`) handles look, wheel and hotkeys, with
`GRTTuner._unhandled_input` as a fallback. The session keeps its UI layer as
the **last root child** (re-asserted via `child_order_changed` and the
periodic recheck), because `_input` propagates in reverse tree order — a game
UI added after the tuner (a host UI that consumes the wheel, for example for
map zoom) must not get input first.

Wheel behavior by mouse state:

| Mouse state | Wheel over the tuner UI | Wheel over the game view |
| --- | --- | --- |
| Captured (flying) | FOV zoom | FOV zoom (consumed first) |
| Released, pointer over tuner UI | Routed to the slider under the pointer, else to the panel's scroll view | — |
| Released, pointer over the game view | — | Passes through (minimap zoom etc.) |

Routing is a deterministic hit-test against the tuner's own controls
(`_tuner_control_at`), not hover state, and is done in `_input` because the
game's handlers `accept_event()` the wheel before the GUI stage could deliver
it to the panel.

Hotkeys (raw physical keycodes, active while a session is open):

| Key | Action |
| --- | --- |
| `Ctrl+Alt+<key>` | Open / close the tuner session (default F1, rebindable in the overlay; also works while the game runs, via unhandled key events) |
| `F11` | Toggle fullscreen |
| `F9` / `F12` | Toggle panel / HUD |
| `Esc` / right mouse | Release or recapture the mouse |
| `R` | Reset camera pose |
| `T` / `L` / `K` | Toggle textures / lighting / sky |
| `1`–`4` | Select an **available** mode positionally |
| `Tab` | Cycle available modes |

Because `1`–`4` are positional, deleting a module shifts the mapping. There
is deliberately **no quit key** in the tuner: quitting the game belongs to
the host (the demo scene owns its own F8). The panel labels show the keys
inline where the word allows it — `(T)extures`, `(L)ighting`, `(K) sky`,
`(1) Disabled`… — and a footer line lists the rest.

### AO effects follow the live camera

The AO compositor effects must live on the camera that is actually
rendering. Two things keep them there:

- `GRTAOManager.configure()` re-attaches the active module whenever its
  camera is re-pointed (scene change, freed camera, the boot applier's guess),
  and switching a mode **off** detaches its effect from the compositor
  instead of leaving an inactive entry behind.
- The boot applier (`GRTRuntime._apply_for_scene`) prefers the camera of an
  open tuner session over whichever camera happens to be current, and the
  session re-asserts its own camera into the manager whenever it notices the
  manager pointing elsewhere. On session close the manager is handed back to
  the game's current camera.

Without this, a saved module mode (e.g. CORTAO) showed as selected in the
panel while rendering nothing, because the effect stayed on the previous
scene's camera or on a camera the game later made non-current.

### Theme

The panel and HUD roots carry `ThemeDB.get_default_theme()` — the engine's
**built-in** default theme, which is a separate resource from the project's
`gui/theme/custom` theme. Assigning it satisfies every theme lookup at the
tuner's roots, so the chain never reaches the game's theme and the tuner uses
Godot's default look (opaque panel background included). An *empty* `Theme`
is not sufficient: theme lookups walk past themes that lack an item, so the
game's theme would still style everything. `get_default_theme()` exists from
4.2 on and is ClassDB-guarded; the fallback is an empty theme. A mode that
adopts the host theme may come later.

The panel, HUD and input catcher live in a root `CanvasLayer`, raised above
every game `CanvasLayer` in the root viewport and re-scanned periodically for
layers added later. This matters for games that render their world through a
`SubViewport`: a tuner UI parented inside that world would draw below the
game's root-level HUD and lose clicks to it.

The session always spawns its own `GRTFlyCamera` and makes it current. At
open it copies the transform and FOV of whatever camera is currently active —
the operator's view at that moment — as the fly camera's home pose (`R`
resets to it). The game's camera is never adopted, reparented or
reconfigured, so a custom camera script cannot break the tuner.

Because game code can undo the pause while the session is open (a host
unpausing once its loading screen finishes, for example), `_process`
re-asserts the tree pause, the mouse capture and the own-camera current
state. The panel, HUD and AO compositor therefore always drive the camera
that is rendering. The fly camera polls physical keycodes directly (WASD,
Space/E, Ctrl/Q, Shift, mouse wheel FOV) — and only while it exists — so
host bindings are neither used nor modified, and an idle install (plugin
enabled, hotkey never pressed) costs nothing per frame.

### Panel and HUD

`GRTPanel` renders every settings section from schemas: the AO mode section
comes from `GRTAOManager.get_mode_schema()`, and the persistent sections come
from `GRTRenderOptions`. A schema entry is
`{key, label, type, min, max, step, default}`; `type` is `float`, `int`,
`bool` or `enum` (with `options`, and optional `values` when the enum's
display names and stored values differ). Clicking a slider's label resets it
to its default.

Settings rows register refresh closures. They are re-read after
`state_restored`, because `restore()` deliberately suppresses change signals.
The mode buttons are also refreshed after restore; otherwise a saved mode can
be active while the panel still highlights the fallback button.

`GRTOverlay` shows smoothed FPS, GPU frame time, AO mode and FOV. GPU time is
read from `RenderingDevice` timestamp markers a couple of frames late; values
are nanoseconds despite the class docs saying microseconds.

### AO manager

`GRTAOManager` owns:

- the available mode list and the active mode;
- per-mode setting dictionaries seeded from each module's schema defaults;
- built-in SSAO (applied directly to the `Environment`);
- the per-scene visualization toggles (`textures`, `lighting`, `sky`);
- the Godot 4.8 multi-bounce project-setting toggle.

`configure()` reads the scene's existing environment: if SSAO is already
enabled it becomes the active mode with the environment's own values. That
adoption happens before any saved config is restored, and stops once something
has been restored or user-edited, so a host that swaps its environment later
cannot override the user's choices. A swap does re-apply the active mode (and
the sky/lighting/textures toggles) to the replacement environment. With no
existing SSAO the default mode is Disabled, leaving the environment untouched.

Only one AO mode is active at a time. Module settings survive mode switches
and are persisted even when the module folder is currently deleted.

`serialize()` writes `mode`, all per-mode `settings`, and the three toggles.
`restore()` applies settings first, activates a saved mode only if it is
available, applies toggles, then emits `state_restored`. It sets an internal
`_restoring` flag so a boot restore is not mistaken for a user edit; that is
what keeps a saved mode whose module is missing from being overwritten on
startup.

## 4. Persistence

`GRTConfigStore` owns a single `ConfigFile`, `grt_config.ini`, with:

```ini
[global]
render={ ... }        # aa / quality / ssil / ssr / contact
ao={ ... }            # mode / settings per mode / toggles
tuner={ ... }         # apply_at_start / persist / overlay_in_export / hotkey_key

[res://src/main.tscn] # same keys, overriding [global] per key
render={ ... }
ao={ ... }
```

Scene section names are the scene's `scene_file_path`. A scene with no file
path writes to `[global]`. Load order is `[global]` first, then the scene
section, key by key.

The file policy is **read and write the same file**:

- **Editor and editor playtests** (not `template`): `res://grt_config.ini`.
  Tuning lives in the project and can be committed. A stale `user://` file
  left by a test export can never shadow it.
- **Exported games** (`template`): writes go to `user://grt_config.ini`.
  `res://grt_config.ini`, if shipped in the PCK, is read-only defaults merged
  underneath per key. The first save creates the user file; later saves never
  touch the PCK.

If `res://` is not writable (for example, a read-only project install), the
store falls back to `user://` in the editor too. A failed write keeps the
store dirty so the next save retries instead of dropping the change.

`GRTTuner` batches changes into one write per frame and flushes a pending
write on close/exit, so the last frame's tweaks are not lost.

The overlay's own **meta settings** live in the `[global]` `tuner` dict and
are written immediately when toggled — they are not gated by the persist
toggle, otherwise it could never be turned back on. `persist` (the toggle)
governs only the render/ao state: off, session changes stay testing-only and
nothing is written for them.

## 5. Optional module contract

### Discovery

`GRTAOManager` probes:

- `res://addons/render_tuner/modules/xegtao/xe_gtao_effect.gd`
- `res://addons/render_tuner/modules/cortao/cortao_effect.gd`

A script counts as a module when it loads and
`get_instance_base_type() == &"CompositorEffect"`. Missing modules are absent
from `available_modes`; the panel hides them and shows a note. Deleting a
module folder must not break the addon or demo.

### Script interface

Each module extends `CompositorEffect` and implements:

- `get_schema() -> Array` — entries as described above; drives the panel.
- `apply_setting(key: String, value: Variant) -> void` — live update.
- `set_active(active: bool) -> void` — enable/disable the effect.
- optionally `get_hint() -> String` — a line shown under the mode settings.

The manager seeds defaults on first activation, attaches the effect to the
camera's `Compositor` (creating one if needed), and retains settings across
switches.

### Deletion-safety rules

1. Never include an optional module from always-loaded code (`src/`,
   `extras/`, `src/`, `tools/`).
2. Guarding an include with `#define` + `#ifdef` does not work: Godot has no
   project-level shader-define source, so the include would either always be
   present or always be skipped.
3. Keep shared resources (the white default texture, demo material, fallback
   data) outside module folders.
4. Module code may assume its own folder exists. Missing-folder behavior is
   owned by the manager and the available-mode list.
5. A saved mode whose module is deleted stays in the ini and is inert.
   Reinstalling the module brings it back. Choosing another mode overwrites
   it.

`extras/materials/ao_globals.gdshaderinc` is deliberately self-contained: it
declares both globals, the per-module `grt_xe_gtao()` / `grt_cortao()`
helpers, and the combined `grt_ao()`, so the demo and Sponza shaders compile
with either module or neither. A missing global stays white, which reads as
`AO = 1.0`, and `grt_ao()` ignores it.

### Apply modes

Both modules offer the same two modes:

- **Materials** — the effect writes an R8 occlusion texture and publishes it
  as a global shader sampler (`xe_gtao_texture` / `cortao_texture`). Spatial
  shaders sample it and write `AO`. This darkens ambient light (and direct
  light scaled by `AO_LIGHT_AFFECT`). It requires the material to read the
  global; `StandardMaterial3D` cannot, so use Multiply there or convert to a
  `ShaderMaterial`.
- **Multiply** — the effect darkens the resolved color after transparents.
  Works with any material, including `StandardMaterial3D`. It runs after
  lighting, so it cannot feed Godot 4.8's ambient multi-bounce (see §10).

Multiply is the default for both modules — it works out of the box on scenes
whose materials know nothing about GRT. Materials is opt-in once the project's
shaders read the published texture.

Materials publishes the largest view so far into a shared texture, then
wraps it for materials. Materials read by pixel rather than screen UV, so a
smaller view reads its own top-left region correctly; right after a view
grows beyond the published size, the clamp duplicates edge pixels for a
frame. Views write right before their own opaque pass so split-screen views
do not read each other's AO.

Materials mode requires a per-camera effect. A camera without one sees the
previous view's texture, if any. Inactive modules clear their shared texture
to white.

`ao_demo_material.gdshader` is applied to the demo's ground, crates and
stress corner. All Sponza surfaces are `ShaderMaterial`s using
`assets/sponza/materials/opaque.gdshader` or `transparency.gdshader`; both
include `ao_globals.gdshaderinc` and write `AO`, so the whole level shows
occlusion in Materials mode as well as Multiply mode. The demo sets
`AO_LIGHT_AFFECT = 1.0` to make occlusion visible on direct light; a game
should normally use `0.0`.

## 6. XeGTAO module

`xe_gtao_effect.gd` is a Godot compositor port of Intel's XeGTAO
(*Practical Real-Time Strategies for Accurate Indirect Occlusion*, Jimenez
et al. 2016), vendored from Tom Wor's Godot port.

### Pipeline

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

### Materials publishing

The effect maintains a render-thread R8 `_shared` texture and a `_published`
alias. Publishing has two Godot-specific constraints:

- `RenderingServer.global_shader_parameter_set()` must be called on the
  **main thread**; a call issued on the render thread does not reach material
  bindings.
- The per-frame clear-to-white must happen at the **start of the effect's own
  render callback**, not in a queued `frame_pre_draw` hook: the queued clear
  can execute after the effect's write and wipe the result before materials
  read it.

### Differences from Intel's XeGTAO / the vendored port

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
- **Godot integration:** the module is a plain folder under `modules/`, not a
  separate addon. Upstream's `plugin.gd`/`plugin.cfg`, READMEs and `.git` are
  stripped; shader paths resolve relative to the effect script; the white
  default lives at `shared/white.png`. This repository adds the schema/UI
  methods, the shader-global registration and the main-thread publishing
  described above.

## 7. CORTAO module

**Pinned version: CORTAO v1.0.3.** All references to “CORTAO” below mean that
reference implementation unless stated otherwise. `cortao_effect.gd` is a
Godot compositor port of CORTAO (Circular Occluder Ray-Traced Ambient
Occlusion).

### Pipeline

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

### Imported permutations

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

### Occluder lookup tables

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

### Projection, depth and normals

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

### Differences from upstream CORTAO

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

### Generator and pinned source

The addon folder contains only runtime code: the effect script, includes,
compiled shader sources, lookup tables, and licences. The upstream reference
files needed to *regenerate* the shaders live under `tools/` instead:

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

## 8. Shader globals and includes

Both globals are `sampler2D` with `shared/white.png` as the default:

- `xe_gtao_texture` — declared in `project.godot` and registered by the
  plugin; written by XeGTAO Materials mode.
- `cortao_texture` — same for CORTAO.

Module includes (`xe_gtao.gdshaderinc`, `cortao.gdshaderinc`) declare the
global and a `xe_gtao()` / `cortao()` helper. They are the recommended include
for user materials that use one module. The demo uses
`extras/materials/ao_globals.gdshaderinc` instead, which declares both globals,
both `grt_*` helpers, and `grt_ao()` without depending on either module folder.

Do not include a module include and `ao_globals.gdshaderinc` in the same
shader: the global uniform declarations would be duplicated.

A global sampler cannot be read by `StandardMaterial3D`; those materials need
Multiply mode or a `ShaderMaterial` conversion.

## 9. Engine compatibility

The addon targets Godot 4.3+ (the first version with `CompositorEffect`) and
is verified on 4.3–4.7.2, with 4.8 features gated at runtime. It does not
require 4.7.

Compatibility decisions:

- **`create_texture` argument count.** Godot 4.3 takes 9 arguments; 4.4+
  requires the `discardable` argument. Both modules call a small wrapper that
  appends `discardable = false` on 4.4+ through `callv`, so one code path
  parses everywhere. Do not simplify this to a direct 9- or 10-argument call.
- **Version gating is runtime, not the project features tag.** Contact
  shadows and multi-bounce gate on 4.8; SMAA on the 4.5+ `Viewport` enum;
  debanding on the `use_debanding` property. Those checks are version-only
  today; renderer support is a separate gate for Phase 2 (see
  `development_plan.md`). The `config/features` value is last-editor
  metadata: a newer editor rewrites it just by opening the project. The
  repository keeps it at the lowest supported value (`"4.3"`) so the shipped
  state advertises the real floor, but behavior never depends on it.
- **4.3 headless import limitation.** `--headless --import` refuses custom
  `.glsl` on 4.3. Run one GUI editor import before headless CI, or ship a
  pre-seeded `.godot`.
- **4.4 shutdown noise.** One engine-side `finalize` error can appear with
  `--quit-after`; 4.5+ do not do it and the addon never calls `finalize`.
- **Demo-only settings.** `physics/3d/physics_engine="Jolt Physics"` is not
  built into 4.3; that engine ignores it and falls back. The addon does not
  depend on it.

### Mobile and Compatibility

Godot's compositor is documented as supported by the **Mobile and Forward+**
renderers, not Compatibility. “Uses a CompositorEffect” therefore does not by
itself mean “Forward+ only”. These AO modules add a stricter requirement:
they read the `forward_clustered` scope's `normal_roughness` texture.

- In Mobile, `RenderForwardMobile::_render_buffers_get_normal_texture()`
  returns an invalid RID and the depth-normal pass is disabled. The
  `needs_normal_roughness` flag is not acted on there, and Godot's own
  `CompositorEffect` docs say that property is "only applicable for the
  Forward+ renderer." Both effects check for the texture before dispatching
  and no-op when it is absent, so Mobile shows no module AO rather than a
  broken frame.
- Mobile does run compute-based compositor effects. Its own limits include:
  the post-opaque callback is unsupported, and depth resolve for an effect is
  unsupported when MSAA is on. Those are not the current blocker; the missing
  normal buffer is.
- Porting either module to Mobile would need depth-derived normals (or a
  separate normal pass), because Forward+'s prepass normal buffer does not
  exist. The depth-derived normal path was tried and removed on Forward+ for
  shimmering in motion, so it would be a quality trade-off, not a drop-in
  renderer switch.
- Built-in SSAO is a separate story: Compatibility gained a GLES3 SSAO
  implementation in 4.6, while Mobile still has none (the Mobile renderer has
  no SSAO pass). On 4.3/4.4/4.5 neither Mobile nor Compatibility supports it.
  So on 4.3 Mobile there is no AO mode at all unless a new depth-only module
  is written.
- SMAA is a colour post-process and is available in Forward+ and Mobile from
  4.5; Compatibility lacks it. Debanding and TAA are also RenderingDevice
  renderer features, not Compatibility.
- Compatibility has no compositor effects, so there is no path there.

## 10. Godot limitations that shaped the design

- **Bent normals are per-material in Godot 4.5+.** `BaseMaterial3D` gained
  `bent_normal_enabled` and `bent_normal_texture`: an authored texture that
  controls the average incoming ambient direction per pixel. That is not a
  screen-space buffer, and a `CompositorEffect` has no public hook to feed
  computed bent normals into Forward+'s ambient lighting. Both AO ports
  therefore output occlusion only. Adding bent normals would require the
  engine to expose a render-scene-buffer channel and consume it in the
  forward ambient pass; an addon cannot do that from a compositor effect.
- **No temporal history infrastructure for compositor effects.** Godot
  exposes TAA, but not a general per-effect history/velocity buffer. CORTAO
  upstream has no temporal filter by design; XeGTAO relies on TAA too. Both
  ports offer `temporal_noise` so TAA can integrate the per-frame dither.
  A temporal denoiser would need its own history textures and reprojection;
  that is deferred.
- **Multi-bounce is 4.8+ and pipeline-order sensitive.** Godot's
  `rendering/lights_and_shadows/multi_bounce_occlusion/enabled` is a
  compile-time project setting (restart required). It runs once in the
  ambient-light finalize, reading scalar AO and albedo. Materials-mode AO is
  written before that step and shapes the bounce. Multiply-mode AO is
  applied after lighting, so the bounce has already run without it. The math
  is the same; only the pipeline position differs. There is no colored
  multiply substitute: post-opaque color is albedo × lighting, not albedo.
- **Materials mode is a global-texture convention, not an engine feature.**
  It needs a per-camera effect, a material that samples the global, and a
  shared texture sized for the largest view. `StandardMaterial3D` cannot
  participate.
- **Forward+ for the AO modules.** Godot's compositor exists in Mobile too,
  but these effects depend on Forward+'s `normal_roughness` buffer. Mobile
  returns no normal texture, so both modules skip. Compatibility has no
  compositor effects. On Vulkan, integer sampling is core; on D3D12, CORTAO
  needs Advanced Texture Ops.
- **No wave-size or immutable-sampler control** through RenderingDevice.
  CORTAO's AMD `WaveSize(64)` and inline-sampler optimizations are not
  expressible.
- **Normal precision.** The Forward+ `normal_roughness` buffer is 8-bit per
  component. CORTAO's decode is exact but cannot recover more precision.
  Depth reconstruction was rejected because it shimmers in motion.
- **llvmpipe limitations.** `RenderingServer.global_shader_parameter_set`
  sampler updates are not reflected in draws on llvmpipe, so Materials-mode
  screen comparisons there are informational. Real hardware works.
- **Version-gated features are opt-in by presence.** Contact shadows and
  multi-bounce are 4.8+; SMAA is 4.5+; debanding exists from 4.3 in the
  RenderingDevice-based renderers. The panel hides absent rows; Compatibility
  still needs a renderer gate for SMAA/debanding/TAA (Phase 2).

## 11. Tools

`tools/` holds development and verification helpers. None of it is needed to
run the addon in a game.

- **`headless_check.gd` / `.tscn`** — hermetic runtime smoke test. Backs up
  `grt_config.ini`, starts from no saved config, drives the runtime and the
  tuner session (opened via `GRT.open_tuner()`, the same API the overlay
  hotkey uses), and restores the ini. Covers the nodeless boot apply (event
  based, no session), the Disabled startup default, adoption of an existing
  environment SSAO (and that a restore stops re-adoption), provider replay
  across environment/sun swaps, module effects following the live camera,
  DOF-free fly-camera attributes, theme isolation from the host, the root
  `CanvasLayer`/input catcher (last root child, wheel routing), camera
  ownership and pose copying, the overlay hotkey (synthesized key events,
  including a rebind), the tuner meta settings (persist off writes nothing;
  apply_at_start gates the boot restore; overlay_in_export defaults off),
  session close handing the camera and pause state back, branding and
  keyboard-command labels, and the save/restore round trip. Passes on the
  4.3, 4.4, 4.5, 4.6 and 4.7.2 Linux binaries. Picks
  the best available AO mode (CORTAO → XeGTAO → SSAO), so it also passes when
  optional modules are deleted. Prints `HEADLESS CHECK: PASS` and exits 0 on
  success.
- **`gpu_check.gd` / `.tscn`** — GPU/llvmpipe diagnostic. Sweeps CORTAO sample
  counts and lookup-table ray counts, verifies Materials publishing, compares
  the final image with CORTAO off vs on, and measures filter passes. Flags are
  passed through `GPU_CHECK_FLAGS` (comma-separated); see §12.
- **`extract_sponza_materials.gd` / `.tscn`** — one-shot demo asset
  maintenance. Extracts Sponza's embedded glTF materials into `.tres` files,
  enables anisotropic filtering, and supplies the plaque texture; it skips
  files already converted to `ShaderMaterial`. The `Sponza.gltf.import`
  `_subresources` mapping is maintained by hand.
- **`generate_cortao_shaders.py`** — regenerates the four CORTAO compute
  shaders from the pinned headers. See §7.
- **`cortao_upstream/*.h`** — the four CORTAO v1.0.3 algorithm headers
  required by the generator. Not runtime code and not shipped with the addon.

## 12. Testing and verification

All commands run from the repository root. Replace `godot` with the desired
binary; Linux 4.3–4.7.2 binaries are expected under `/mnt/c/gd/bin/` in this
workspace.

```sh
# Parse gate for a touched script.
godot --headless --path . --check-only --script res://<file>

# Import / editor boot. Grep for errors.
godot --headless --path . --import

# Hermetic runtime suite. Backs up and restores grt_config.ini.
godot --headless --path . res://tools/headless_check.tscn

# llvmpipe render checks.
DISPLAY=:0 VK_DRIVER_FILES=/usr/share/vulkan/icd.d/lvp_icd.json \
  GPU_CHECK_FLAGS="screen,materials,denoise,ray8,ray16,ray32" \
  godot --rendering-driver vulkan --path . --resolution 320x180 \
  res://tools/gpu_check.tscn
```

`gpu_check.gd` flags:

- bare numbers (`4`, `8`, `16`, `32`) sweep CORTAO sample counts;
- `ray8` / `ray16` / `ray32` sweep the occluder lookup table ray count;
- `materials` verifies Materials publishing and that demo surfaces darken;
- `screen` compares the final image with CORTAO disabled vs enabled;
- `denoise` measures the filter-pass iteration count.

`headless_check.gd` backs up the real ini, starts from no saved config,
drives the runtime and panel, and restores the ini. It picks the best
available AO mode (CORTAO → XeGTAO → SSAO), so it also passes when optional
modules are deleted. It prints `HEADLESS CHECK: PASS` and exits 0 on success.

For the 4.3–4.6 smoke test, copy the project without `.godot`, set
`config/features` to that engine, run one GUI editor import, then the
headless suite and the llvmpipe harness. On 4.3 the GUI pass is mandatory for
`.glsl`. After any editor run, reset `config/features` to `"4.3"` if the
editor rewrote it upward.

