# PlayerMovement.gd - Handles horizontal movement, friction, gravity, and jumping/coyote-time for Cubic.
extends Node
class_name PlayerMovement

var player: Player

# Internal variables for jumping/movement
var coyote_timer: float = 0.0
var jump_timer: float = 0.0
var jump_buffer_timer: float = 0.0
var is_preparing_jump: bool = false
var _cached_h_dir: Vector3 = Vector3.ZERO

func _ready() -> void:
	player = get_parent() as Player
	update_cached_directions()

func update_cached_directions() -> void:
	_cached_h_dir = _compute_screen_horizontal_dir()

func _compute_screen_horizontal_dir() -> Vector3:
	var cam: Camera3D = null
	if player.hyprcore != null:
		cam = player.hyprcore.get_camera()
	if cam == null:
		cam = player.get_viewport().get_camera_3d()
	if not cam: return Vector3.RIGHT

	var screen_right: Vector3 = cam.global_transform.basis.x
	screen_right.y = 0
	screen_right = screen_right.normalized()

	var local_x: Vector3 = player.global_transform.basis.x
	var local_z: Vector3 = player.global_transform.basis.z

	if abs(local_x.dot(screen_right)) > abs(local_z.dot(screen_right)):
		return local_x * sign(local_x.dot(screen_right))
	else:
		return local_z * sign(local_z.dot(screen_right))

func get_screen_horizontal_dir() -> Vector3:
	if _cached_h_dir == Vector3.ZERO:
		update_cached_directions()
	return _cached_h_dir

func update_coyote_time(delta: float) -> void:
	if player.is_on_floor():
		coyote_timer = player.coyote_time
	else:
		coyote_timer -= delta

func update_jump_buffer(delta: float) -> void:
	if Input.is_action_just_pressed(&"jump"):
		jump_buffer_timer = player.jump_buffer_time
	else:
		jump_buffer_timer -= delta

func handle_horizontal_movement(move_dir: Vector3, input_h: float, delta: float) -> void:
	var current_h_vel: float = player.velocity.dot(move_dir)

	if input_h != 0:
		current_h_vel = move_toward(current_h_vel, input_h * player.speed, player.acceleration * delta)
	else:
		current_h_vel = move_toward(current_h_vel, 0.0, player.friction * _get_friction_multiplier() * delta)

	player.velocity = (move_dir * current_h_vel) + (Vector3.UP * player.velocity.y)

func apply_friction(move_dir: Vector3, delta: float) -> void:
	var current_h_vel: float = player.velocity.dot(move_dir)

	current_h_vel = move_toward(current_h_vel, 0.0, player.friction * _get_friction_multiplier() * delta)
	player.velocity = (move_dir * current_h_vel) + (Vector3.UP * player.velocity.y)

func _get_friction_multiplier() -> float:
	if not player.is_on_floor() or player.hyprcore == null:
		return 1.0
	var block_grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if block_grid == null:
		return 1.0
	var floor_data: BlockData = block_grid.get_floor_block_data(player)
	if floor_data == null:
		return 1.0
	return 1.0 - clampf(floor_data.slippery, 0.0, 0.95)

func apply_gravity(delta: float) -> void:
	player.velocity.y -= player.gravity * delta
	# Clamp fall speed so move_and_slide() can't tunnel through thin colliders
	# during long falls.
	player.velocity.y = max(player.velocity.y, -player.terminal_fall_speed)

func process_jump(delta: float) -> bool:
	var did_jump: bool = false
	
	if is_preparing_jump:
		jump_timer -= delta
		if jump_timer <= 0:
			player.velocity.y = player.jump_power
			is_preparing_jump = false
			did_jump = true
			jump_buffer_timer = 0.0
	
	# Only allow a jump if the buffer is active AND we are either on the floor or in coyote time
	elif jump_buffer_timer > 0.0 and coyote_timer > 0.0:
		if player.jump_delay <= 0.0:
			player.velocity.y = player.jump_power
			coyote_timer = 0.0
			jump_buffer_timer = 0.0
			did_jump = true
		else:
			is_preparing_jump = true
			jump_timer = player.jump_delay
			coyote_timer = 0.0
			# We don't reset buffer here, we let it be consumed by is_preparing_jump
			
	return did_jump

func handle_variable_jump() -> void:
	if Input.is_action_just_released(&"jump") and player.velocity.y > 0.0:
		player.velocity.y *= player.jump_cut_multiplier
