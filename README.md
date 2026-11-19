# Godot Render Tuner (GRT)

GRT is a persistent run-time tuner of the Godot renderer's post effects.

Run in game, tune the renderer, and save the config for future runs.


## Features

* AO Implementations: CORTAO, XeGTAO
* Runtime configuration of custom and built in screen space effects
* Setting persist globally or per scene

Supported effects include:
* Ambient Occlusion: CORTAO, XeGTAO, SSAO
* Anti Aliasing: TAA, MSAA, FXAA, SMAA
* GI: SSIL
* Reflections: SSR

* More coming...


## Requirements

### Basic Requirements

* Godot 4.3+

GRT can be used to configure supported built-in settings on any renderer.


### Optional Ambient Occlusion Module Requirements

* Forward+ renderer (Vulkan or D3D12)
* CORTAO + D3D12 needs `Advanced Texture Ops`. Use Vulkan if not available.
  * Shader Model 6.7
  * GT 1030 (Pascal); AMD Vega 10 (Vega) / RX 5300 (RDNA); Intel Arc B570 (Xe2)

All modern NVidia and AMD _desktop_ cards and the newest Intel cards should work fine. Older desktop cards can use Vulkan.

The optional AO modules use the CompositorEffect, compute, and the normal-roughness buffer available only in the Forward+ renderer. They do not run on Mobile or Compatibility. The tuner core and built-in Environment settings still work there.


## Renderer Support

Availability of individual features depends on the renderer and Godot version:

| Feature 				| Forward+ 	| Mobile 	| Compatibility	| GRT Manages |
| --- 					| --- 		| --- 		| --- 			| --- |
| AO					|			|			|				| |
| Built-in SSAO 		| ✔️ 		| ❌ 		| ✔️ (4.6+) 		| ✔️ |
| CORTAO 		 		| ✔️ 		| ❌ 		| ❌ 			| ✔️ |
| XeGTAO 				| ✔️ 		| ❌ 		| ❌ 			| ✔️ |
| GI					|			|			|				| |
| SSIL 					| ✔️ 		| ❌ 		| ❌ 			| ✔️ |
| SDFGI 				| ✔️ 		| ❌ 		| ❌ 			| ❌ |
| VoxelGI 				| ✔️ 		| ❌ 		| ❌ 			| ❌ |
| Fog					|			|			|				| |
| Depth/height fog 		| ✔️ 		| ✔️ 		| ✔️ 			| ❌ |
| Volumetric fog 		| ✔️ 		| ❌ 		| ❌ 			| ❌ |
| Lighting				|			|			|				| |
| Contact shadows 		| ✔️ (4.8+)	| ❌ 		| ❌ 			| ✔️ |
| Sky/Ambient Light		| ✔️ 		| ✔️ 		| ✔️ 			| ❌ |
| Multi-bounce AO		| ✔️ (4.8+)	| ❌ 		| ❌ 			| ✔️ |
| Tonemapping 			| ✔️ 		| ✔️ 		| ✔️ 			| ❌ |
| Adjustments 			| ✔️ 		| ✔️ 		| ✔️ 			| ❌ |
| AA					|			|			|				| |
| MSAA	 				| ✔️ 		| ✔️ 		| ✔️ 			| ✔️ |
| FXAA 					| ✔️ 		| ✔️ 		| ❌ 			| ✔️ |
| SMAA 					| ✔️ (4.5+)	| ✔️ (4.5+)	| ❌ 			| ✔️ |
| TAA 					| ✔️ 		| ❌ 		| ❌ 			| ✔️ |
| Debanding 			| ✔️ 		| ✔️ 		| ❌ 			| ✔️ |
| Misc FX				|			|			|				| |
| SSR 					| ✔️ 		| ❌ 		| ❌ 			| ✔️ |
| Glow 					| ✔️ 		| ✔️ 		| ✔️ 			| ❌ |
| CompositorEffect  	| ✔️ 		| ✔️ 		| ❌ 			| ✔️ |
| Normal/rough buffer	| ✔️ 		| ❌ 		| ❌ 			| ✔️ |


Noteworthy new features in Godot 4.8 that we have switches for:

* DirectionalLights contact shadows toggle

* Multi-bounce: Godot added a [multi-bounce](https://github.com/godotengine/godot/pull/115426) ambient occlusion approximation to the project settings that reads AO and Albedo and scales ambient light. It works with all AO modes or none. SSAO, and CORTAO/XeGTAO in material mode feed output into the AO channel, so affects multi-bounce before its calculation. In multiply mode, AO is applied after multi-bounce.


## Instructions

* Download the plugin so the files live in `addons/render_tuner`.
* Activate the plugin in Project Settings / Plugins. GRT registers itself as an autoload, and deregisters on deactivation.
* Add a GRTConfig node into your scene.
* Run the scene. GRT should take over with its own camera and controls.
* Set the scope to global or per scene and configure the desired settings.
* The config file is saved, which the Autoload reads on start.
* When satisfied, delete the GRTConfig node from your scene.


Notes:
* The config file is written to res://grt_config.ini if run from the editor, or user://grt_config.ini in an export build.
* Optional modules found in `addons/render_tuner/modules/` are detected at startup and safe to delete.
* CORTAO and XeGTAO have two modes:
  * Multiply (default) applies AO to the whole screen, after transparent objects. It works with all materials, but also darkens direct light, emission, and transparent surfaces in front of occluded areas.
  * Material feeds AO into the AO channel of materials. This runs after the depth prepass. You must use ShaderMaterials and the snippet found in `addons/render_tuner/extras/materials/ao_demo_material.gdshader`. It more correctly handles occluded areas, darkens ambient light, and combines AO with the material's AO.
  

## GRTConfig Controls

Running with a GRTConfig node in your scene, the game is paused, so its scripts and input handlers receive nothing.

The following controls are available:

| Key | Action |
| --- | --- |
| `Esc` | Toggle mouse capture (also click viewport to recapture) |
| `W A S D` | Fly |
| `Space` / `E` / `Ctrl` / `Q` | Fly up / down |
| `Shift` | Sprint |
| Mouse wheel | FOV 30°–110° |
| `1` / `2` / `3` / `4` | AO mode: Disabled / SSAO / XeGTAO / CORTAO |
| `Tab` | Cycle AO mode |
| `T` / `L` / `K` | Toggle textures / lighting / sky |
| `R` | Reset camera |
| `F8` | Quit the demo (works even while the game is paused) |
| `F9` | Toggle settings panel |
| `F11` | Fullscreen |
| `F12` | Toggle FPS/GPU overlay |

Other notes:
* Slider **labels are clickable** and reset the slider to its
default value
* The Light section has azimuth/elevation sliders for any directional light found in the scene


## Future Plans

* Clean up / move AO example shader
* Hotkeys by options
* Expose editor shortcut key that spawns GRTConfig
* Save Camera, Sun settings, expand sun ranges
* GRTConfig - disable autoload
* Special key command that pauses the game and takes over
* Adjusts shadows, quality, map, etc
* CORTAO: Add support for shader model 6.6 workarounds (R32_SFLOAT packed buffer + UNORM LUT copies (upstream ships UNORM tables) + the RGBA8 filter path)
* CORTAO: 16-bit option for more performance, less comptability
* Implement SSGI and/or SSIL, maybe with VBAO base
* Expose all Environment parameters (e.g. tonemapping, lut, adjustments)
* Add profiles
* Add LUTs
* More extras examples
* Add more per setting API


## Attribution

* Circular Occluder Ray-Traced Ambient Occlusion - CORTAO v1.0.3
Reference implementation, Daniel Isheden, MIT https://github.com/theagentd/CORTAO

* Intel Ground Truth Ambient Occlusion - XeGTAO
Reference implementation, Intel Corporation, MIT https://github.com/GameTechDev/XeGTAO

* XeGTAO Godot implementation, Tom Wor, MIT https://github.com/tomwor/godot-xegtao

* Sponza Atrium Palace
Original model by Marko Dabrovic, 2002.
Improved version by Frank Meinl at Crytek.
CRYENGINE Limited License Agreement https://www.cryengine.com/ce-terms
https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/Sponza 
https://www.cryengine.com/asset-db/product/crytek/sponza-sample-scene


## License

MIT License, see LICENSE.txt
