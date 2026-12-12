# PlayerRIP.gd - Handles death checks, safe ground recording, and respawning for Cubic.
extends Node
class_name PlayerRIP

var player: Player

var _last_safe_position: Vector3 = Vector3.ZERO
var _last_safe_cell: Vector3i = BlockGridMap.INVALID_CELL
var _has_safe_position: bool = false
var _last_safe_side: Hyprcore.WorldSide = Hyprcore.WorldSide.NORTH
var _grounded_timer: float = 0.0
var _is_dead: bool = false

func _ready() -> void:
	player = get_parent() as Player
	if player == null:
		return
	var spawn: Variant = _compute_safe_position()
	if spawn != null:
		_last_safe_position = spawn
		if player.hyprcore != null:
			_last_safe_side = player.hyprcore.current_side
		_has_safe_position = true

func _get_level_node() -> Node3D:
	if player.hyprcore != null:
		return player.hyprcore.level_node
	return null

func is_dead() -> bool:
	return _is_dead

func check_death() -> bool:
	if _is_dead:
		return true

	if player.global_position.y < player.death_y_threshold:
		trigger_death()
		return true

	if player.hyprcore != null:
		var block_grid: BlockGridMap = player.hyprcore.get_block_grid_map()
		if block_grid != null and block_grid.is_touching_deadly(player):
			trigger_death()
			return true
	return false

func update_safe_position(is_on_floor_now: bool, delta: float) -> void:
	if not is_on_floor_now:
		_grounded_timer = 0.0
		return

	_grounded_timer += delta
	if _grounded_timer < player.safe_ground_time:
		return

	var grid: GridMap = player.hyprcore.get_grid_map() if player.hyprcore != null else null
	if _has_safe_position and grid != null and player.hyprcore != null \
			and not player.hyprcore.is_rotating and not player.hidden_after_rotation \
			and _last_safe_side == player.hyprcore.current_side \
			and _last_safe_cell != BlockGridMap.INVALID_CELL:
		var current_cell: Vector3i = grid.local_to_map(grid.to_local(player.global_position))
		if current_cell == _last_safe_cell:
			return

	if not _is_spot_visible():
		return  # hidden from the camera -> never a respawn point, keep the previous safe spot

	var safe: Variant = _compute_safe_position()
	if safe == null:
		return  # no solid block centered beneath us -> keep the previous safe spot

	_last_safe_position = safe
	if player.hyprcore != null:
		_last_safe_side = player.hyprcore.current_side
	if grid != null:
		_last_safe_cell = grid.local_to_map(grid.to_local(player.global_position))
	_has_safe_position = true


func _compute_safe_position() -> Variant:
	var level_node: Node3D = _get_level_node()
	var grid: GridMap = null
	if player.hyprcore != null:
		grid = player.hyprcore.get_grid_map()

	# No grid to snap against: just store the raw position (level-local if we can).
	if grid == null:
		if level_node != null:
			return level_node.to_local(player.global_position)
		return player.global_position

	var local_in_grid: Vector3 = grid.to_local(player.global_position)
	var floor_cell: Variant = _find_floor_cell(grid, local_in_grid)
	if floor_cell == null:
		return null

	var cell: Vector3i = floor_cell
	if grid is BlockGridMap:
		var block_grid: BlockGridMap = grid as BlockGridMap
		var data: BlockData = block_grid.get_cell_data(cell)
		if data != null and (not data.is_safe_floor() or not data.is_safe_spawn()):
			return null
	var cell_size: Vector3 = grid.cell_size
	# Center horizontally on the block; keep our actual standing height.
	local_in_grid.x = (float(cell.x) + 0.5) * cell_size.x
	local_in_grid.z = (float(cell.z) + 0.5) * cell_size.z

	var world_centered: Vector3 = grid.to_global(local_in_grid)
	if level_node != null:
		return level_node.to_local(world_centered)
	return world_centered

# Spawn selection only trusts spots the camera can see. This is checked on its own
# (not just via the temporary post-rotation hidden state), and never mid-rotation.
func _is_spot_visible() -> bool:
	if player.hyprcore != null and player.hyprcore.is_rotating:
		return false
	if player.hidden_after_rotation:
		return false
	return not player.is_occluded()

# Searches down for the nearest support cell (or any occupied cell on a plain GridMap),
# returning null if a deadly cell comes first or no support is within reach.
func _find_floor_cell(grid: GridMap, local_in_grid: Vector3) -> Variant:
	var start_cell: Vector3i = grid.local_to_map(local_in_grid)
	var cell_size_y: float = max(grid.cell_size.y, 0.001)
	var search_down: int = 4
	if player.hyprcore != null:
		search_down = int(ceil(player.hyprcore.max_floor_snap_height / cell_size_y)) + 2

	var block_grid: BlockGridMap = grid as BlockGridMap
	for dy in range(0, search_down + 1):
		var c: Vector3i = Vector3i(start_cell.x, start_cell.y - dy, start_cell.z)
		if grid.get_cell_item(c) == GridMap.INVALID_CELL_ITEM:
			continue
		if block_grid == null:
			return c
		var data: BlockData = block_grid.get_cell_data(c)
		if data == null:
			return c
		if data.deadly:
			return null
		if data.is_snap_target():
			return c
	return null

func trigger_death() -> void:
	if _is_dead:
		return
	_is_dead = true
	if player.climb != null and player.climb.is_climbing:
		player.climb.release("none")
	player.current_state = Player.State.DEAD
	player.velocity = Vector3.ZERO
	player.died.emit()
	_play_death_sequence()

func _play_death_sequence() -> void:
	var death_anim: StringName = &"Death_fall"
	if player.animated_sprite and player.animated_sprite.sprite_frames and not player.animated_sprite.sprite_frames.has_animation(death_anim):
		death_anim = &"death_fall"
	if player.animated_sprite and player.animated_sprite.sprite_frames and player.animated_sprite.sprite_frames.has_animation(death_anim):
		player.animated_sprite.sprite_frames.set_animation_loop(death_anim, false)
		player.animated_sprite.speed_scale = 1.0
		player.animated_sprite.play(death_anim)

		var done := [false]
		var mark_done := func(): done[0] = true

		player.animated_sprite.animation_finished.connect(mark_done, CONNECT_ONE_SHOT)
		get_tree().create_timer(1.5).timeout.connect(mark_done, CONNECT_ONE_SHOT)

		while not done[0]:
			await get_tree().process_frame

		if player.animated_sprite.animation_finished.is_connected(mark_done):
			player.animated_sprite.animation_finished.disconnect(mark_done)

	await get_tree().create_timer(player.death_freeze_duration).timeout

	_respawn()

func _respawn() -> void:
	# Restore the perspective Cubic had safe ground on FIRST, so the level-local
	# safe position resolves to the correct global spot for that orientation.
	var side_changed: bool = false
	if _has_safe_position and player.hyprcore != null:
		side_changed = player.hyprcore.current_side != _last_safe_side
		player.hyprcore.set_world_side_instant(_last_safe_side)
		if side_changed:
			player._align_to_world()
			if player.movement != null:
				player.movement.update_cached_directions()

	if _has_safe_position:
		var level_node: Node3D = _get_level_node()
		if level_node != null:
			# Convert the level-local safe spot back to where the platform is NOW,
			# accounting for any world rotations that happened since it was saved.
			player.global_position = level_node.to_global(_last_safe_position)
		else:
			player.global_position = _last_safe_position

	# Wait one physics step after an instant perspective switch so PhysicsServer3D
	# syncs the rotated GridMap colliders before snap_to_grid() queries them.
	if side_changed and is_inside_tree():
		await get_tree().physics_frame
		if not is_inside_tree() or not is_instance_valid(player):
			return

	player.velocity = Vector3.ZERO
	_grounded_timer = 0.0
	_last_safe_cell = BlockGridMap.INVALID_CELL
	_is_dead = false
	player.current_state = Player.State.IDLE

	# Snap to grid immediately so Cubic locks onto the platform's depth (Z) the
	# instant he respawns. We force grounded depth priority because is_on_floor()
	# is still stale right after the teleport; without it the snap would assume
	# airborne priority and float Cubic onto the wrong plane.
	if player.hyprcore != null:
		player.hyprcore.snap_to_grid(player, true, true)

	player.respawned.emit()
