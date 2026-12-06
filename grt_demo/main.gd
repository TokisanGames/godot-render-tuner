extends Node3D
## The demo scene owns its own keys: F8 quits (the tuner never quits the host)
## and F11 toggles fullscreen / windowed. PROCESS_MODE_ALWAYS so they work
## while the tuner has the tree paused. While the tuner is open it consumes F11
## itself (same toggle), so the press is never handled twice.

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match (event as InputEventKey).physical_keycode:
		KEY_F8:
			get_tree().quit()
		KEY_F11:
			var win: Window = get_window()
			if win.mode == Window.MODE_FULLSCREEN \
					or win.mode == Window.MODE_EXCLUSIVE_FULLSCREEN:
				win.mode = Window.MODE_WINDOWED
			else:
				win.mode = Window.MODE_FULLSCREEN
			get_viewport().set_input_as_handled()
