class_name GRTOverlay
extends Label
## Top-left HUD: smoothed FPS, GPU frame time (via RenderingDevice timestamp
## markers, read back a couple of frames late), current AO mode and FOV.

const MARKER_NAME := "ao_demo_frame"

var _ao: GRTAOManager
var _camera: GRTFlyCamera
var _fps: float = 60.0
var _gpu_ms: float = -1.0
var _last_gpu_ns: float = -1.0
var _refresh_timer: float = 0.0
var _rd: RenderingDevice


func _ready() -> void:
	offset_left = 12.0
	offset_top = 12.0
	add_theme_font_size_override("font_size", 15)
	add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.85))
	add_theme_constant_override("shadow_offset_x", 1)
	add_theme_constant_override("shadow_offset_y", 1)
	add_theme_constant_override("shadow_outline_size", 2)
	# RenderingDevice is unavailable in headless / Compatibility mode.
	_rd = RenderingServer.get_rendering_device()


func setup(ao: GRTAOManager, camera: GRTFlyCamera) -> void:
	_ao = ao
	_camera = camera


func _process(delta: float) -> void:
	_fps = lerpf(_fps, 1.0 / maxf(delta, 0.0001), 0.08)
	_poll_gpu()
	_refresh_timer += delta
	if _refresh_timer >= 0.2:
		_refresh_timer = 0.0
		_update_text()


func _poll_gpu() -> void:
	if _rd == null:
		return
	# GPU timestamps are in NANOSECONDS (Vulkan timestampPeriod), despite the
	# class docs saying microseconds — the CPU variant really is microseconds.
	# Track the maximum seen value: marker timestamps are absolute and
	# monotonically increasing, so this is safe even if the buffer wraps.
	_rd.capture_timestamp(MARKER_NAME)
	var count: int = _rd.get_captured_timestamps_count()
	var newest: float = -1.0
	for i: int in count:
		if _rd.get_captured_timestamp_name(i) == MARKER_NAME:
			newest = maxf(newest, float(_rd.get_captured_timestamp_gpu_time(i)))
	if newest >= 0.0:
		if _last_gpu_ns >= 0.0 and newest > _last_gpu_ns:
			var frame_ms: float = (newest - _last_gpu_ns) / 1000000.0
			_gpu_ms = frame_ms if _gpu_ms < 0.0 else lerpf(_gpu_ms, frame_ms, 0.1)
		_last_gpu_ns = newest


func _update_text() -> void:
	var lines: Array[String] = ["FPS: %d" % roundi(_fps)]
	if _gpu_ms >= 0.0:
		lines.append("GPU: %.2f ms" % _gpu_ms)
	else:
		lines.append("GPU: n/a")
	if _ao != null:
		lines.append("Mode: %s" % _ao.get_mode_name(_ao.get_mode()))
	if _camera != null:
		lines.append("FOV: %d" % roundi(_camera.fov))
	var out: String = ""
	for line: String in lines:
		out += line + "\n"
	text = out.strip_edges()
