class_name PlayerClimb
extends Node

enum ClimbMode { NONE, SIDE, BACKGROUND }

signal climb_mode_changed(mode: ClimbMode)

var player: Player
# TODO: Clean the code and optimize it later if possible
@export_group("Climbing")
@export var climb_speed: float = 4.0
@export var climb_jump_power: float = 6.0
@export var drop_down_speed: float = 10.0
@export var debug_climb_mode_changes: bool = false

# Surface tracking — remembers which surface Cubic is attached to
var grab_cell: Vector3i = Vector3i.ZERO
var grab_normal_local: Vector3i = Vector3i.ZERO
var is_climbing: bool = false
var climb_mode: ClimbMode = ClimbMode.NONE
var is_wall_in_front: bool = false
var _transition_collision: KinematicCollision3D = KinematicCollision3D.new()
var _slide_collisions_stale: bool = false
var _side_push_armed: bool = false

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
	for dir: Vector3 in [h_dir, -h_dir]:
		if dir.is_zero_approx():
			continue
		var test_col := KinematicCollision3D.new()
		if _probe_grab_direction(dir.normalized(), 0.1, test_col):
			if _try_grab_collision(grid, test_col):
				return true

	if not depth_dir.is_zero_approx():
		var back_dir: Vector3 = -depth_dir.normalized()
		var back_axis_local: Vector3i = _dominant_grid_axis(grid.global_transform.basis.inverse() * back_dir)
		var depth_probe_distance: float = _get_surface_probe_distance(grid, back_axis_local, back_dir)
		var back_col := KinematicCollision3D.new()
		if _probe_grab_direction(back_dir, depth_probe_distance, back_col):
			if _try_grab_collision(grid, back_col):
				var travel: Vector3 = back_col.get_travel()
				if not travel.is_zero_approx():
					player.global_position += travel
				return true

		var front_col := KinematicCollision3D.new()
		if _probe_grab_direction(depth_dir.normalized(), 0.1, front_col):
			if _try_grab_collision(grid, front_col):
				return true
	return false

func _probe_grab_direction(dir: Vector3, distance: float, collision: KinematicCollision3D) -> bool:
	var motion: Vector3 = dir * distance
	if player.test_move(player.global_transform, motion, collision):
		if collision.get_normal().y <= 0.5:
			return true
		var lifted_transform: Transform3D = player.global_transform
		lifted_transform.origin += Vector3.UP * Hyprsnap.FRONT_SNAP_COLLISION_CLEARANCE
		return player.test_move(lifted_transform, motion, collision)
	return false

func _get_surface_probe_distance(grid: BlockGridMap, axis_local: Vector3i, world_axis: Vector3) -> float:
	var cell_half_extent: float = 0.5 * (
		absf(axis_local.x) * grid.cell_size.x
		+ absf(axis_local.y) * grid.cell_size.y
		+ absf(axis_local.z) * grid.cell_size.z
	)
	var body_half_extent: float = maxf(grid.cell_size.x, grid.cell_size.z) * 0.5
	var collision_shape: CollisionShape3D = player.find_child("CollisionShape3D", true, false) as CollisionShape3D
	if collision_shape != null and collision_shape.shape is BoxShape3D:
		var box: BoxShape3D = collision_shape.shape as BoxShape3D
		var shape_basis: Basis = collision_shape.global_transform.basis.orthonormalized()
		body_half_extent = 0.5 * (
			box.size.x * absf(shape_basis.x.dot(world_axis))
			+ box.size.y * absf(shape_basis.y.dot(world_axis))
			+ box.size.z * absf(shape_basis.z.dot(world_axis))
		)
	return cell_half_extent + body_half_extent + 0.05

func _try_grab_collision(grid: BlockGridMap, collision: KinematicCollision3D) -> bool:
	if collision == null or collision.get_collider() != grid:
		return false
	if absf(collision.get_normal().dot(Vector3.UP)) > 0.5:
		return false
	var block: BlockData = grid.get_collision_block_data(collision)
	if block != null and block.climbable:
		_update_grab_anchor(grid, collision)
		is_climbing = true
		player.velocity = Vector3.ZERO
		player.current_state = Player.State.CLIMBING
		_side_push_armed = false
		_refresh_mode()
		return true
	return false

func get_world_normal() -> Vector3:
	if player == null or player.hyprcore == null or grab_normal_local == Vector3i.ZERO:
		return Vector3.ZERO
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null:
		return Vector3.ZERO
	return (grid.global_transform.basis * Vector3(grab_normal_local)).normalized()

func _update_grab_anchor(grid: BlockGridMap, collision: KinematicCollision3D) -> void:
	grab_cell = grid.get_collision_cell(collision)
	var local_normal: Vector3 = grid.global_transform.basis.inverse() * collision.get_normal()
	grab_normal_local = _dominant_grid_axis(local_normal)

func _dominant_grid_axis(normal: Vector3) -> Vector3i:
	var abs_normal: Vector3 = normal.abs()
	if abs_normal.x >= abs_normal.y and abs_normal.x >= abs_normal.z:
		return Vector3i(1 if normal.x >= 0.0 else -1, 0, 0)
	if abs_normal.y >= abs_normal.z:
		return Vector3i(0, 1 if normal.y >= 0.0 else -1, 0)
	return Vector3i(0, 0, 1 if normal.z >= 0.0 else -1)

func _refresh_mode() -> void:
	if player == null or player.hyprcore == null or grab_normal_local == Vector3i.ZERO:
		is_wall_in_front = false
		_set_climb_mode(ClimbMode.NONE)
		return
	var world_normal: Vector3 = get_world_normal()
	var screen_h: Vector3 = player.hyprcore.get_screen_horizontal_direction()
	var depth_dir: Vector3 = player.hyprcore.get_depth_direction()
	if absf(world_normal.dot(screen_h)) > 0.5:
		is_wall_in_front = false
		_set_climb_mode(ClimbMode.SIDE)
	else:
		# Wall between the camera and Cubic: stays attached, but climbing input is locked.
		is_wall_in_front = world_normal.dot(depth_dir) < -0.5
		_set_climb_mode(ClimbMode.BACKGROUND)

func _set_climb_mode(mode: ClimbMode) -> void:
	if climb_mode == mode:
		return
	_side_push_armed = false
	climb_mode = mode
	climb_mode_changed.emit(climb_mode)
	if debug_climb_mode_changes:
		print("Climb mode changed: ", ClimbMode.keys()[climb_mode])

func on_world_rotated() -> void:
	_slide_collisions_stale = true
	_refresh_mode()
	_snap_to_grabbed_surface()

func _snap_to_grabbed_surface() -> void:
	if player == null or player.hyprcore == null or grab_normal_local == Vector3i.ZERO:
		return
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null or not grid.is_cell_climbable(grab_cell):
		return
	var world_normal: Vector3 = get_world_normal()
	if world_normal.is_zero_approx():
		return
	var collision_shape: CollisionShape3D = player.find_child("CollisionShape3D", true, false) as CollisionShape3D
	if collision_shape == null or collision_shape.shape == null:
		return

	var probe_distance: float = _get_surface_probe_distance(grid, grab_normal_local, world_normal)
	if not player.test_move(player.global_transform, -world_normal * probe_distance, _transition_collision):
		return
	if _transition_collision.get_collider() != grid:
		return
	if _transition_collision.get_normal().dot(world_normal) < 0.5:
		return
	var hit_cell: Vector3i = grid.get_collision_cell(_transition_collision)
	if not _is_same_wall_plane(hit_cell, grab_cell, grab_normal_local):
		return
	if grid.is_cell_climbable(hit_cell):
		grab_cell = hit_cell
		player.global_position += _transition_collision.get_travel()
	elif grid.is_cell_climbable(grab_cell) and _is_box_overlapping_cell_tangential(grid, grab_cell, grab_normal_local):
		player.global_position += _transition_collision.get_travel()

func _is_same_wall_plane(cell_a: Vector3i, cell_b: Vector3i, normal_local: Vector3i) -> bool:
	var delta: Vector3i = cell_a - cell_b
	return delta.x * normal_local.x + delta.y * normal_local.y + delta.z * normal_local.z == 0

func _is_box_overlapping_cell_tangential(grid: BlockGridMap, cell: Vector3i, normal_local: Vector3i) -> bool:
	if player == null:
		return false
	var collision_shape: CollisionShape3D = player.find_child("CollisionShape3D", true, false) as CollisionShape3D
	if collision_shape == null or collision_shape.shape == null:
		return false
	var cell_center_local: Vector3 = grid.map_to_local(cell)
	var shape_center_local: Vector3 = grid.to_local(collision_shape.global_position)
	var half_extents_local: Vector3 = Vector3.ZERO
	if collision_shape.shape is BoxShape3D:
		var box: BoxShape3D = collision_shape.shape as BoxShape3D
		var rel_basis: Basis = (grid.global_transform.basis.inverse() * collision_shape.global_transform.basis).orthonormalized()
		half_extents_local = Vector3(
			0.5 * (absf(rel_basis.x.x) * box.size.x + absf(rel_basis.y.x) * box.size.y + absf(rel_basis.z.x) * box.size.z),
			0.5 * (absf(rel_basis.x.y) * box.size.x + absf(rel_basis.y.y) * box.size.y + absf(rel_basis.z.y) * box.size.z),
			0.5 * (absf(rel_basis.x.z) * box.size.x + absf(rel_basis.y.z) * box.size.y + absf(rel_basis.z.z) * box.size.z)
		)
	else:
		half_extents_local = grid.cell_size * 0.5
	var diff: Vector3 = (shape_center_local - cell_center_local).abs()
	var margin: Vector3 = grid.cell_size * 0.5 + half_extents_local + Vector3(0.02, 0.02, 0.02)
	if normal_local.x == 0 and diff.x > margin.x:
		return false
	if normal_local.y == 0 and diff.y > margin.y:
		return false
	if normal_local.z == 0 and diff.z > margin.z:
		return false
	return true

func _camera_step_local() -> Vector3i:
	if player == null or player.hyprcore == null:
		return Vector3i.ZERO
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null:
		return Vector3i.ZERO
	var camera_direction: Vector3 = player.hyprcore.get_depth_direction()
	if camera_direction.is_zero_approx():
		return Vector3i.ZERO
	var local_direction: Vector3 = grid.global_transform.basis.inverse() * camera_direction
	return _dominant_grid_axis(local_direction)

func _move_to_front_of(block_cell: Vector3i) -> bool:
	if player == null or player.hyprcore == null:
		return false
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null or not grid.is_cell_climbable(block_cell):
		return false
	var step: Vector3i = _camera_step_local()
	if step == Vector3i.ZERO:
		return false
	var front_cell: Vector3i = block_cell + step
	if grid.get_cell_item(front_cell) != GridMap.INVALID_CELL_ITEM:
		return false

	var target_position: Vector3 = grid.to_global(grid.map_to_local(front_cell))
	target_position.y = player.global_position.y
	var target_motion: Vector3 = target_position - player.global_position
	var step_world: Vector3 = (grid.global_transform.basis * Vector3(step)).normalized()
	var depth_motion: Vector3 = step_world * target_motion.dot(step_world)
	if player.test_move(player.global_transform, depth_motion, _transition_collision):
		return false
	var lane_transform: Transform3D = player.global_transform
	lane_transform.origin += depth_motion
	if player.test_move(lane_transform, target_motion - depth_motion, _transition_collision):
		return false

	var target_transform: Transform3D = player.global_transform
	target_transform.origin = target_position
	var cell_size: float = (Vector3(step) * grid.cell_size).length()
	if not player.test_move(target_transform, -step_world * cell_size, _transition_collision):
		return false
	if _transition_collision.get_collider() != grid:
		return false
	var wall_cell: Vector3i = grid.get_collision_cell(_transition_collision)
	if not _is_same_wall_plane(wall_cell, block_cell, step) or not grid.is_cell_climbable(wall_cell):
		return false
	if _transition_collision.get_normal().dot(step_world) < 0.5:
		return false
	target_position += _transition_collision.get_travel()
	player.global_position = target_position
	grab_cell = wall_cell
	grab_normal_local = step
	is_wall_in_front = false
	_set_climb_mode(ClimbMode.BACKGROUND)
	return true

func _has_climbable_contact() -> bool:
	if player == null or player.hyprcore == null:
		return false
	var grid: BlockGridMap = player.hyprcore.get_block_grid_map()
	if grid == null:
		return false
	if not _slide_collisions_stale:
		for i in player.get_slide_collision_count():
			var collision: KinematicCollision3D = player.get_slide_collision(i)
			if collision == null or collision.get_collider() != grid:
				continue
			if absf(collision.get_normal().dot(Vector3.UP)) > 0.5:
				continue
			var block: BlockData = grid.get_collision_block_data(collision)
			if block != null and block.climbable:
				_update_grab_anchor(grid, collision)
				_refresh_mode()
				return true
	_slide_collisions_stale = false
	var world_normal: Vector3 = get_world_normal()
	if not world_normal.is_zero_approx():
		var test_col := KinematicCollision3D.new()
		if player.test_move(player.global_transform, -world_normal * 0.15, test_col):
			if test_col.get_collider() == grid and absf(test_col.get_normal().dot(Vector3.UP)) <= 0.5:
				var block: BlockData = grid.get_collision_block_data(test_col)
				if block != null and block.climbable:
					_update_grab_anchor(grid, test_col)
					_refresh_mode()
					return true
				if test_col.get_normal().dot(world_normal) >= 0.5 and grid.is_cell_climbable(grab_cell):
					var hit_cell: Vector3i = grid.get_collision_cell(test_col)
					if _is_same_wall_plane(hit_cell, grab_cell, grab_normal_local) and _is_box_overlapping_cell_tangential(grid, grab_cell, grab_normal_local):
						_refresh_mode()
						return true
	return false

func update_climb_movement(_delta: float) -> void:
	if not is_climbing:
		return
	if not _has_climbable_contact():
		release("none")
		return

	# Wall in front of Cubic: hold on, but lock climbing movement.
	if is_wall_in_front:
		player.velocity = Vector3.ZERO
		return

	# Read vertical climbing input from the shared movement actions.
	var vertical_input: float = Input.get_axis(&"move_down", &"move_up")
	player.velocity = Vector3.UP * vertical_input * climb_speed

	# Only background surfaces allow horizontal climbing.
	var h_dir: Vector3 = player.movement.get_screen_horizontal_dir()
	var horizontal_input: float = Input.get_axis(&"move_left", &"move_right")
	if climb_mode == ClimbMode.BACKGROUND:
		player.velocity += h_dir * horizontal_input * climb_speed
	elif climb_mode == ClimbMode.SIDE:
		var push_direction: Vector3 = h_dir * horizontal_input
		var pushing_toward_wall: bool = horizontal_input != 0.0 and push_direction.dot(-get_world_normal()) > 0.5
		if not pushing_toward_wall:
			_side_push_armed = true
		elif _side_push_armed:
			_side_push_armed = false
			_try_side_to_background()

func _try_side_to_background() -> bool:
	var step: Vector3i = _camera_step_local()
	if step == Vector3i.ZERO:
		return false
	var block_cell: Vector3i = grab_cell
	if _move_to_front_of(block_cell):
		return true
	return false

func release(direction: String = "jump") -> void:
	is_climbing = false
	_slide_collisions_stale = false
	_side_push_armed = false
	grab_cell = Vector3i.ZERO
	grab_normal_local = Vector3i.ZERO
	is_wall_in_front = false
	_set_climb_mode(ClimbMode.NONE)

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
