extends Node3D
## The demo scene owns its own quit key (F8): the tuner never quits the host.
## PROCESS_MODE_ALWAYS so F8 works while the tuner has the tree paused.

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo \
			and (event as InputEventKey).physical_keycode == KEY_F8:
		get_tree().quit()
