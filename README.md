# Godot Render Tuner (GRT)

GRT is a persistent run-time overlay tuner for the Godot renderer post effects.

Run in game, tune the renderer, and save the config for future runs.


## Features

* AO Implementations: CORTAO, XeGTAO
* Runtime overlay to configure lighting & post effects
* Setting persist globally or per scene


## Requirements

### Core Requirements

* Godot 4.3+

GRT can be used to configure available built-in settings on any renderer.


### Optional Module Requirements

The optional modules use the CompositorEffect, Compute, and the normal-roughness buffer available only in the Forward+ renderer. They do not work on Mobile or Compatibility.

All Modules
* Forward+ renderer (Vulkan or D3D12)

CORTAO + D3D12
* Shader Model 6.7 w/ `Advanced Texture Ops`. Use Vulkan if not available.
* GT 1030 (Pascal); AMD Vega 10 (Vega) / RX 5300 (RDNA); Intel Arc B570 (Xe2)

All modern NVidia and AMD _desktop_ cards and the newest Intel cards should work fine. Use Vulkan for older desktop cards.


## Installation Instructions

* Download the plugin and place `addons/render_tuner` in your project.
* Activate the plugin in Project Settings / Plugins. GRT registers itself as an autoload, and deregisters on deactivation.
* Run your game or a scene.
* Press the GRT overlay activation key (Alt+\` by default).
* Change settings as desired, which are saved and loaded at start.


Notes:
* The config file is written to res://grt_config.ini if run from the editor, or user://grt_config.ini in an export build.
* Optional modules in `addons/render_tuner/modules/` are detected at startup and safe to delete.
* CORTAO and XeGTAO have two modes:
  * Multiply (default) applies AO to the whole screen, after transparent objects. It works with all materials, but also darkens direct light, emission, and transparent surfaces in front of occluded areas.
  * Material feeds AO into the AO channel of materials. This runs after the depth prepass. You must use ShaderMaterials and the snippet found in `addons/render_tuner/extras/materials/ao_demo_material.gdshader`. It more correctly handles occluded areas, darkens ambient light, and combines AO with the material's AO.
  

## GRT Overlay Controls

Press the overlay activation key (Alt+\` by default) to bring up the overlay. The following controls are available:

| Key | Action |
| --- | --- |
| `Esc` | Toggle mouse capture (also left/right click viewport) |
| `W A S D Q E` | Fly |
| `Shift` | Sprint |
| Mouse wheel | Camera FOV 30°–110° |
| `1` / `2` / `3` / `4` | Switch AO mode |
| `Tab` | Cycle AO mode |
| `T` / `L` / `K` | Toggle textures / lighting / sky |
| `R` | Reset camera |
| `F8` | Quit the demo |
| `F9` | Toggle settings panel |
| `F11` | Fullscreen |
| `F12` | Toggle FPS/GPU HUD |

Note:
* Slider **labels are clickable** and reset the slider to its default value



## Renderer Support

Availability of individual features depends on the renderer and Godot version:

| Feature 				| Forward+ 	| Mobile 	| Compatibility	|
| --- 					| --- 		| --- 		| --- 			|
| Lighting				|			|			|				|
| Lights/Shadows		| ✔️ 		| ✔️ 		| ✔️ 			|
| Sky/Ambient Light		| ✔️ 		| ✔️ 		| ✔️ 			|
| Contact shadows 		| ✔️ (4.8+)	| ❌ 		| ❌ 			|
| Multi-bounce AO		| ✔️ (4.8+)	| ❌ 		| ❌ 			|
| Ambient Occlusion		|			|			|				|
| Built-in SSAO 		| ✔️ 		| ❌ 		| ✔️ (4.6+) 		|
| CORTAO 		 		| ✔️ 		| ❌ 		| ❌ 			|
| XeGTAO 				| ✔️ 		| ❌ 		| ❌ 			|
| Global Illumination	|			|			|				|
| SSIL 					| ✔️ 		| ❌ 		| ❌ 			|
| SDFGI 				| ✔️ 		| ❌ 		| ❌ 			|
| VoxelGI 				| ✔️ 		| ❌ 		| ❌ 			|
| Tonemapping 			| ✔️ 		| ✔️ 		| ✔️ 			|
| Anti-Aliasing			|			|			|				|
| MSAA	 				| ✔️ 		| ✔️ 		| ✔️ 			|
| FXAA 					| ✔️ 		| ✔️ 		| ❌ 			|
| SMAA 					| ✔️ (4.5+)	| ✔️ (4.5+)	| ❌ 			|
| TAA 					| ✔️ 		| ❌ 		| ❌ 			|
| Debanding 			| ✔️ 		| ✔️ 		| ❌ 			|
| Fog					|			|			|				|
| Depth/height fog 		| ✔️ 		| ✔️ 		| ✔️ 			|
| Volumetric fog 		| ✔️ 		| ❌ 		| ❌ 			|
| Misc Post FX			|			|			|				|
| SS Reflections 		| ✔️ 		| ❌ 		| ❌ 			|
| Glow 					| ✔️ 		| ✔️ 		| ✔️ 			|
| Color Adjustments 	| ✔️ 		| ✔️ 		| ✔️ 			|


* There are still many directional light, environment, project and rendering server settings not yet implemented.

Noteworthy new features in Godot 4.8 that we have switches for:

* DirectionalLights contact shadows toggle

* Multi-bounce: Godot added a [multi-bounce](https://github.com/godotengine/godot/pull/115426) ambient occlusion approximation to the project settings that reads AO and Albedo and scales ambient light. It works with all AO modes or none. SSAO, and CORTAO/XeGTAO in material mode feed output into the AO channel, so affects multi-bounce before its calculation. In multiply mode, AO is applied after multi-bounce.


## Future Plans


* Move mb-ao out of ssao
* Review environment, expose reflection source
* Clean up / move AO example shader
* Save profiles (ctrl+1, 2, 3), for comparison 1, 2, 3
* Save screenshots
* Hotkeys by options
* Expose editor shortcut key that spawns GRTConfig
* Save Camera, Sun settings, expand sun ranges
* GRTConfig - disable autoload
* Special key command that pauses the game and takes over
* Adjusts shadows, quality, map, etc
* CORTAO: Add support for shader model 6.6 workarounds (R32_SFLOAT packed buffer + UNORM LUT copies (upstream ships UNORM tables) + the RGBA8 filter path)
* CORTAO: 16-bit option for more performance, less comptability
* Implement SSGI (+cortao) and/or new SSIL (+vbao)
* Expose remaining Environment parameters (e.g. lut)
* Add user profiles (overcast, sunny)
* Add LUTs
* Refine API
* Integrate with Sky3D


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

MIT License
