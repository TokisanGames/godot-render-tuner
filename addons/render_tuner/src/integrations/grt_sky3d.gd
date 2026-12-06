class_name GRTSky3D
extends RefCounted
## Built-in integration spec for Sky3D (a WorldEnvironment subclass that owns
## the sky, sun and moon lights, exposure and ambient light). Its rows are
## routed by topic into GRT's own sections, plus a Sky section for the dome,
## clouds, time and reflections. While a Sky3D node is bound, the built-in
## rows it drives are superseded: Sky3D rewrites them on every update, so
## tuning them directly would be overwritten anyway.
##
## Found by the autoload at startup (any script in src/integrations/ with a static
## spec()) and registered when the project has the Sky3D class. Safe to delete.


static func spec() -> Dictionary:
	return {
		"id": "sky3d",
		"title": "Sky3D",
		"class": "Sky3D",
		"retarget_signals": ["environment_changed"],
		# The time of day keeps moving: tune it live, never save it.
		"no_persist": ["current_time"],
		"supersedes": {
			"light": ["light_energy", "shadow_opacity"],
			"camera": ["exposure_multiplier", "auto_exposure_enabled",
				"auto_exposure_scale", "auto_exposure_speed",
				"auto_exposure_min_sensitivity", "auto_exposure_max_sensitivity"],
			"environment": ["tonemap_exposure", "ambient_light_energy",
				"ambient_light_sky_contribution"],
		},
		"contributions": [
			{
				"section": {"id": "sky", "name": "Sky", "priority": 9},
				"keys": ["sky3d_enabled", "current_time", "minutes_per_day",
					"game_time_enabled", "update_interval", "skydome_energy",
					"cloud_intensity", "wind_speed", "wind_direction",
					"sky_enabled", "clouds_enabled", "fog_enabled", "sun_enabled",
					"moon_enabled", "stars_enabled", "sky_process_mode",
					"sky_radiance_size", "detailed_reflections"],
				"labels": {"sky3d_enabled": "Sky3D Enabled",
					"current_time": "Time of Day", "skydome_energy": "Sky Energy",
					"sky_enabled": "Show Sky", "clouds_enabled": "Show Clouds",
					"fog_enabled": "Show Fog", "sun_enabled": "Show Sun",
					"moon_enabled": "Show Moon", "stars_enabled": "Show Stars",
					"sky_process_mode": "Radiance Update",
					"sky_radiance_size": "Radiance Size"},
				# The hint is degrees for the inspector; the value is radians.
				"overrides": {"wind_direction": {"min": -PI, "max": PI, "step": 0.01}},
			},
			{
				"section": {"id": "light"},
				"keys": ["sun_energy", "moon_energy"],
				"labels": {"sun_energy": "Sun Energy (Sky3D)",
					"moon_energy": "Moon Energy (Sky3D)"},
			},
			{
				"section": {"id": "shadows"},
				"gate_exempt": true,
				"keys": ["sun_shadow_opacity", "moon_shadow_opacity"],
				"labels": {"sun_shadow_opacity": "Sun Shadow Opacity (Sky3D)",
					"moon_shadow_opacity": "Moon Shadow Opacity (Sky3D)"},
			},
			{
				"section": {"id": "ambient"},
				"keys": ["ambient_energy", "sky_contribution", "night_ambient_boost",
					"night_sky_contribution"],
				"labels": {"ambient_energy": "Energy (Sky3D)",
					"sky_contribution": "Sky Contribution (Sky3D)",
					"night_ambient_boost": "Night Boost (Sky3D)",
					"night_sky_contribution": "Night Sky Contribution (Sky3D)"},
			},
			{
				"section": {"id": "tonemap"},
				"keys": ["tonemap_exposure"],
				"labels": {"tonemap_exposure": "Exposure (Sky3D)"},
			},
			{
				"section": {"id": "camera"}, "scope": "exposure",
				"keys": ["camera_exposure", "auto_exposure",
					"auto_exposure_scale", "auto_exposure_min", "auto_exposure_max",
					"auto_exposure_speed"],
				"labels": {"camera_exposure": "Camera Exposure (Sky3D)",
					"auto_exposure": "Auto Exposure (Sky3D)",
					"auto_exposure_scale": "Auto Exposure Scale",
					"auto_exposure_min": "Auto Exposure Min",
					"auto_exposure_max": "Auto Exposure Max",
					"auto_exposure_speed": "Auto Exposure Speed"},
			},
		],
	}
