class_name PlayerClimb
extends Node

var player: Player

@export_group("Climbing")
@export var climb_speed: float = 4.0
@export var climb_jump_power: float = 6.0
@export var drop_down_speed: float = 10.0

# Surface tracking — remembers which surface Cubic is attached to
var grab_normal: Vector3 = Vector3.ZERO
var grab_position: Vector3 = Vector3.ZERO
var is_climbing: bool = false

func _ready() -> void:
	player = get_parent() as Player

func can_grab_side() -> bool:
	return player != null and player.is_touching_climbable_wall()
func grab() -> bool:
	if player == null or player.hyprcore == null:
		return false
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null:
		return false
	for i in player.get_slide_collision_count():
		var collision: KinematicCollision3D = player.get_slide_collision(i)
		if _try_grab_collision(grid, collision):
			return true

	var h_dir: Vector3 = player.movement.get_screen_horizontal_dir() if player.movement != null else Vector3.RIGHT
	var depth_dir: Vector3 = player.hyprcore.get_depth_direction()
	for dir: Vector3 in [h_dir, -h_dir, depth_dir, -depth_dir]:
		if dir.is_zero_approx():
			continue
		var test_col := KinematicCollision3D.new()
		if player.test_move(player.global_transform, dir.normalized() * 0.1, test_col):
			if _try_grab_collision(grid, test_col):
				return true
	return false

func _try_grab_collision(grid: BlockGridMap, collision: KinematicCollision3D) -> bool:
	if collision == null or collision.get_collider() != grid:
		return false
	if absf(collision.get_normal().dot(Vector3.UP)) > 0.5:
		return false
	var block: BlockData = grid.get_collision_block_data(collision)
	if block != null and block.climbable:
		grab_normal = collision.get_normal()
		grab_position = collision.get_position()
		is_climbing = true
		player.velocity = Vector3.ZERO
		player.current_state = Player.State.CLIMBING
		return true
	return false

func _has_climbable_contact() -> bool:
	if player == null or player.hyprcore == null:
		return false
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null:
		return false
	for i in player.get_slide_collision_count():
		var collision: KinematicCollision3D = player.get_slide_collision(i)
		if collision == null or collision.get_collider() != grid:
			continue
		if absf(collision.get_normal().dot(Vector3.UP)) > 0.5:
			continue
		var block: BlockData = grid.get_collision_block_data(collision)
		if block != null and block.climbable:
			return true
	if not grab_normal.is_zero_approx():
		var test_col := KinematicCollision3D.new()
		if player.test_move(player.global_transform, -grab_normal.normalized() * 0.15, test_col):
			if test_col.get_collider() == grid and absf(test_col.get_normal().dot(Vector3.UP)) <= 0.5:
				var block: BlockData = grid.get_collision_block_data(test_col)
				if block != null and block.climbable:
					return true
	return false

func update_climb_movement(_delta: float) -> void:
	if not is_climbing:
		return
	if not _has_climbable_contact():
		release("none")
		return

	# Read vertical climbing input from the shared movement actions.
	var vertical_input: float = Input.get_axis(&"move_down", &"move_up")
	player.velocity = Vector3.UP * vertical_input * climb_speed

	# Background surfaces are perpendicular to the screen's horizontal direction.
	var h_dir: Vector3 = player.movement.get_screen_horizontal_dir()
	if absf(grab_normal.dot(h_dir)) < 0.5:
		var horizontal_input: float = Input.get_axis(&"move_left", &"move_right")
		player.velocity += h_dir * horizontal_input * climb_speed

func release(direction: String = "jump") -> void:
	is_climbing = false
	grab_normal = Vector3.ZERO
	grab_position = Vector3.ZERO

	if player == null:
		return

	if direction == "jump":
		# Give an upward push to jump off
		player.velocity.y = climb_jump_power
	elif direction == "drop":
		# Push straight down
		player.velocity = Vector3.DOWN * drop_down_speed

	# Return to AIR state so gravity and normal physics take over again
	if player.current_state != Player.State.DEAD and player.current_state != Player.State.ROTATING:
		player.current_state = Player.State.AIR
