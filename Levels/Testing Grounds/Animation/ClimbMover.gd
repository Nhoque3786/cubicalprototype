# ClimbMover.gd - Loops one AnimatedSprite3D along a path to test Cubic's climb animations.
# Attach to an AnimatedSprite3D. Background modes use Climb_ver / Climb_hor,
# SIDE mode uses the Climb_side_* animations (flip_h mirrors it for left-facing walls).
extends AnimatedSprite3D

enum Mode { CIRCLE, VERTICAL, HORIZONTAL, DIAGONAL, SIDE }

@export var mode: Mode = Mode.VERTICAL
@export var distance: float = 1.5 ## Line length / circle radius (world units).
@export var duration: float = 3.0 ## Seconds for one full loop (circle) or one way (line).
@export var pause_duration: float = 0.8 ## Idle pause at the ends of SIDE mode.
@export var anim_ver: StringName = &"Climb_ver"
@export var anim_hor: StringName = &"Climb_hor"
@export var anim_idle: StringName = &"Climb_idle"
@export var anim_side_up: StringName = &"Climb_side_up"
@export var anim_side_down: StringName = &"Climb_side_down"
@export var anim_side_idle: StringName = &"Climb_side_idle"
@export var diagonal_dir: Vector2 = Vector2(1, 1) ## Direction of DIAGONAL mode.
@export var mirrored: bool = false ## Flips the sprite horizontally.

var _origin: Vector3
var _t: float = 0.0
var _last_pos: Vector3

func _ready() -> void:
	flip_h = mirrored
	_origin = position
	_last_pos = position
	if mode == Mode.SIDE:
		_run_side_loop()

func _process(delta: float) -> void:
	if mode == Mode.SIDE:
		return
	_t += delta / duration
	var offset := Vector2.ZERO
	match mode:
		Mode.CIRCLE:
			var a := _t * TAU
			# Start at the bottom of the circle so the loop is seamless around _origin.
			offset = Vector2(sin(a), 1.0 - cos(a)) * distance * 0.5
			offset.y -= distance * 0.5
		Mode.VERTICAL:
			offset = Vector2(0, _ping_pong(_t)) * distance
		Mode.HORIZONTAL:
			offset = Vector2(_ping_pong(_t), 0) * distance
		Mode.DIAGONAL:
			offset = diagonal_dir.normalized() * _ping_pong(_t) * distance
	position = _origin + Vector3(offset.x, offset.y, 0)
	_update_anim(position - _last_pos)
	_last_pos = position

# Triangle wave 0 -> 1 -> 0 over t in [0, 2], centered on -0.5..0.5 for symmetry.
func _ping_pong(t: float) -> float:
	return pingpong(t, 1.0) - 0.5

func _update_anim(vel: Vector3) -> void:
	if vel.length() < 0.00001:
		return
	var horizontal := absf(vel.x) > absf(vel.y) * 1.01 # Margin avoids hor/ver flicker on exact diagonals.
	var anim: StringName = anim_hor if horizontal else anim_ver
	# Face the travel direction when moving sideways; play backwards when descending.
	if horizontal and not mirrored:
		flip_h = vel.x < 0.0
	var backwards := (not horizontal and vel.y < 0.0)
	if animation != anim or is_playing() == false or (backwards != (get_playing_speed() < 0.0)):
		if backwards:
			play_backwards(anim)
		else:
			play(anim)

func _run_side_loop() -> void:
	var start_y := position.y
	while is_inside_tree():
		play(anim_side_up)
		await _move_to(start_y + distance)
		play(anim_side_idle)
		await get_tree().create_timer(pause_duration).timeout
		play(anim_side_down)
		await _move_to(start_y)
		play(anim_side_idle)
		await get_tree().create_timer(pause_duration).timeout

func _move_to(target_y: float) -> void:
	var tween: Tween = create_tween()
	tween.tween_property(self, "position:y", target_y, duration)
	await tween.finished
