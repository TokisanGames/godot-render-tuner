class_name GRTLog
extends RefCounted
## Diagnostics for the plugin. Every message is gated by GRT_DEBUG=1 in the
## environment, so a normal run prints nothing and pays one environment lookup
## only where a caller already does something noteworthy.

static func debug(message: String) -> void:
	if OS.get_environment("GRT_DEBUG") == "1":
		print("GRT DEBUG: " + message)
