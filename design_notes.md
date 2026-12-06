# Godot Render Tuner Design Notes

A short guide for new contributors: what GRT is, where the code lives, and how the main parts work. Installation and hotkeys are in `README.md`.


## 1. What GRT Is

Godot spreads its rendering settings across many places: the Environment, the Viewport, RenderingServer, Project Settings, camera attributes, and node parameters. Tuning a game's look means hunting through all of them, often while the game is running. GRT gathers them into one overlay that works on any game with no setup.

Install the plugin, run the game, press the hotkey, and you get a free-fly camera and an overlay to tune all settings, which are automatically saved and applied on future scene loads.

When the overlay is closed GRT costs nothing per frame.


## 2. File Layout

The GRT plugin lives in `addons/render_tuner/`

```text
plugin.cfg                         Plugin manifest

src/
  editor_plugin.gd                 Editor only: adds the GRT autoload and shader globals
  grt_autoload.gd                  GRTAutoload: the GRT autoload. Watches scenes, applies saved settings, opens the overlay, public API
  grt_log.gd                       GRTLog: debug logging

  core/                            Always running; no UI, no per-frame work
    grt_scene.gd                   GRTScene: finds what the game renders with: viewport, camera, environment, sun, lights, VoxelGI, probes
    grt_node_index.gd              GRTNodeIndex: keeps a list of the few node types GRT cares about
    grt_scene_toggles.gd           GRTSceneToggles: debug toggles: textures, lighting, sky off
    grt_config_store.gd            GRTConfigStore: reads and writes grt_config.ini

    effects/
      grt_effects.gd               GRTEffects: effect choices per section (AO, GI) and module discovery
      grt_compositor_host.gd       GRTCompositorHost: keeps module effects on the camera that renders
      grt_effect_provider.gd       GRTModuleEffectProvider: one module's settings

    settings/
      grt_settings.gd              GRTSettings: the one place to read, change, reset and save settings
      grt_settings_catalog.gd      GRTSettingsCatalog: the list of sections and their providers
      grt_settings_provider.gd     GRTSettingsProvider: base class for a source of settings
      grt_schema_builder.gd        GRTSchemaBuilder: turns Godot's property lists into rows
      grt_property_enum.gd         GRTPropertyEnum: Environment, Viewport and sun properties
      grt_group_provider.gd        GRTGroupProvider: one setting written to many objects (camera attributes, VoxelGI, reflection probe)
      grt_rendering_server.gd      GRTRenderingServer: RenderingServer settings
      grt_engine_settings.gd       GRTEngineSettings: FPS cap and vsync
      grt_project_settings.gd      GRTProjectSettings: project settings that need a restart
      grt_integration_provider.gd  GRTIntegrationProvider: settings of another plugin's node
      grt_layout.gd                GRTLayout: section order, hidden rows, renamed rows
      grt_prefs.gd                 GRTPrefs: GRT's own preferences (hotkey, save on/off)

  session/                         Exists only while the overlay is open
    grt_tuner.gd                   GRTTuner: opens and closes the overlay, saves changes
    grt_panel.gd                   GRTPanel: the settings panel
    grt_hud.gd                     GRTHud: FPS, GPU time and VRAM readout
    grt_fly_camera.gd              GRTFlyCamera: the free-fly camera
    grt_input_shim.gd              GRTInputShim: takes mouse and keys before the game sees them
    grt_history.gd                 GRTHistory: undo and redo

  integrations/                    Optional support for other plugins, safe to delete
    grt_sky3d.gd                   GRTSky3D: settings of the Sky3D plugin

  modules/                         Optional effects, safe to delete
    xegtao/                        XeGTAOEffect: XeGTAO ambient occlusion
    cortao/                        CortaoEffect: CORTAO ambient occlusion

extras/
  materials/                       Shader include and demo material for the AO modules

shared/
  white.png                        Default texture for the AO shader globals
```


## 3. How GRT Hooks Into A Game

- **Installation** - Enabling the editor plugin adds `GRT` as an autoload, and removes it on deactivation. The autoload is the only thing GRT inserts into a running game.


- **Forensic Analysis** - At game start, GRT reads the game's starting values you have set in project settings, code, or node parameters.

Next, GRT explores the tree to find what it needs. It listens to Godot's `node_added` and `node_removed` signals to capture things like cameras, WorldEnvironments, lights, SubViewports, VoxelGI, Reflection Probes, etc.

`retarget()` figures out how the game renders, e.g. the viewport (the root window, or a SubViewport if the game renders into one), the current camera, and the environment and lights that camera uses.


- **Applying Saved Settings** - When a scene loads from start up or via change_scene(), GRT discovers the nodes it needs, then applies any saved non-default settings for the global scope, then those for that scene. An `apply_scene()` is provided for custom scene loaders to manually apply scene settings (see the API section).


- **Overlay Activation** - GRT uses _input() to capture the activation hotkey. When pressed, it pauses the game, creates a `GRTTuner` node, spawns its own fly camera and the overlay. It doesn't touch the game's camera or any values in the editor scene. Changes are made to `grt_config.ini`, and the runtime nodes, RenderingServer, and Project Settings.


## 4. Where Settings Are Saved

Settings generally go in one file, `grt_config.ini`, with some specific settings saved in Project Settings.

- When run from the editor it uses: `res://grt_config.ini`, so changes can be committed in git with the project.
- On exported games, it reads `res://grt_config.ini` for defaults, then uses: `user://grt_config.ini` for the local configuration.

The file has a `[global]` section and one section per scene, named by the scene's path, or by an id passed to `apply_scene()`. Only changed values are saved, not everything. Profiles 1 ... 0 go in `[custom1]` ... `[custom0]`.

Saves are grouped into one write per frame. The "!" button in the panel clears the selected profile, this scene's section or `[global]`, and returns those settings to the game's starting value.


## 5. How Settings Are Found

Rows are not written by hand. Each provider class knows how to enumerate the settings from one type of source:

| Provider | Settings | How rows are found |
| --- | --- | --- |
| `GRTPropertyEnum` | Environment, Viewport, sun | Godot's property list for that class |
| `GRTGroupProvider` | Camera attributes, VoxelGI, reflection probes | Property list; writes go to every object |
| `GRTEngineSettings` | FPS cap, vsync | Fixed list |
| `GRTRenderingServer` | RenderingServer | A table of setters (no getters, values start from project settings) |
| `GRTProjectSettings` | Project settings | Fixed list; restart required (if not available elsewhere) |
| `GRTModuleEffectProvider` | Custom modules (AO, GI) | The module's `get_schema()` |
| `GRTIntegrationProvider` | Other plugins (Sky3D) | The node's property list, filtered by a spec |

Each provider sends its rows to a topic section (shadows, fog, AO...). `GRTSettingsCatalog` merges them, and `grt_layout.gd` sets the section order
and hides or renames rows that need it. The panel draws whatever the catalog has, so adding a setting never needs panel code.

`GRTSettings` is the single entry point: `get_value`, `set_value`, `reset` and `clear` by section and key. Each provider remembers the value it found at start, so a reset returns to the game's value, not Godot's default.

Some sections are only visible when the element they are responsible for exists, e.g. if VoxelGI or Reflection Probes are in the scene.


## 6. Public API

All of GRT classes have docs accessible in the help built into Godot. Classes are prefixed with GRT.


### Accessing GRT
Games and plugins reach GRT through the autoload.

When the plugin is disabled, GRT is not autoloaded and does nothing. You can check that it exists, so your game will run without GRT:

```gdscript
var grt: Node = get_node_or_null("/root/GRT")
if grt:
    grt.apply_scene(level_root)
```

Or if you plan to export your game with GRT, you can simply refer to it:
```gdscript
GRT.apply_scene(level_root)
```

### Notable functions

- **`open_tuner()` / `close_tuner()`** - Open or close the overlay via code.

- **`retarget()`** - Reconnects GRT to the scenes nodes. Use this after the game has changed cameras or environments.

- **`apply_scene(level_root: Node, scene_id: String = "")`** - For games with a custom scene loader that doesn't use change_scene(). Points GRT at the scene to explore and apply settings. `scene_id` matches the section in the ini. Empty uses the scene path.

- **`register_integration(spec: Dictionary) -> bool`**: Allows another plugin to add its node's settings to the panel. See `grt_integration_provider.gd` for the keys and `grt_sky3d.gd` for an example.


## 7. Writing A Custom Module

A module is an optional effect that uses the compositor, and exposes its settings to GRT. Included examples are the screen space AO implementations of XeGTAO and CORTAO. GRT adds the effect to the camera's `Compositor` when enabled and saves its settings in `grt_config.ini`.

Place files in a dedicated folder under `addons/render_tuner/src/modules/`.

Create a `.gd` file that extends `CompositorEffect` and implements this interface:

- `get_section() -> String` - The name of the overlay section the module appears in, e.g. `"Ambient Occlusion"`, `"Global Illumination"`, or `"My Custom Effect"`. Modules naming the same section share it, and a new name adds a new section. GRT skips a module without it.

- `get_schema() -> Array` - An ordered list of available module settings. Each element is a Dictionary describing one setting, which GRT displays as one row in the panel:
  - `key`: the setting's name, matching the property of the module.
  - `label`: the text shown in the panel.
  - `type`: `"float"`, `"int"`, `"bool"` or `"enum"`.
  - `min`, `max`, `step`: the slider range, for `"float"` and `"int"`.
  - `options`: the names shown in the dropdown, for `"enum"`. The value is the index.
  - `default`: the starting value.

- `apply_setting(key: String, value: Variant)` - Called when a setting changes in the panel, or when GRT loads a saved value. Apply it to the effect. GRT saves it.

- `set_active(active: bool)` - Optional. Called when the module is enabled or disabled.

- `get_hint() -> String` - Optional. Adds a note in the UI below its settings.


GRT reads the current values with the standard `get(key)`, so each setting needs a property of the name provided in the schema.


Example:

```gdscript
@tool
class_name MyAOEffect
extends CompositorEffect

var radius: float = 2.0
var quality: int = 1
var half_resolution: bool = false


func get_section() -> String:
    return "Ambient Occlusion"


func get_schema() -> Array:
    return [
        {"key": "radius", "label": "Radius", "type": "float",
            "min": 0.1, "max": 10.0, "step": 0.1, "default": 2.0},
        {"key": "quality", "label": "Quality", "type": "enum",
            "options": ["Low", "Medium", "High"], "default": 1},
        {"key": "half_resolution", "label": "Half Resolution", "type": "bool",
            "default": false},
    ]


func apply_setting(key: String, value: Variant) -> void:
    set(key, value)
    # Rebuild anything that depends on the setting here.


func _render_callback() -> void:
	# Does the rendering, like all CompositorEffect.

```

Rules:

- Nothing outside the module folder may load or `#include` files from it. We should be able to delete the folder without breaking GRT or the game.
- Shared files (default textures, includes used by other shaders) go in `shared/` or `extras/`.
- Saved settings of deleted modules stay in the ini and do nothing until the module is restored, or until Clear All.

