# Hyprsnap: the grid/raycast snapping that makes 2D platforming possible on 3D.
# Stateless logic (no scene presence). It operates on a Hyprcore node, which
# supplies the tuning values, direction helpers and active GridMap. Kept apart
# from the rotation code (Hyprcube) so the heavy depth-search math stands alone.
class_name Hyprsnap

# Snaps the body to the nearest valid 2D plane.
# This is the secret sauce: it first tries to snap to a gridmap "lane", and if
# that fails, it falls back to raycasting against level geometry.
#
# `assume_grounded` forces grounded depth priority even when is_on_floor() is stale
# (e.g. right after a respawn teleport), so we don't pick an airborne Z and float.
static func snap_to_grid(core: Hyprcore, body: CharacterBody3D, force_instant: bool = false, assume_grounded: bool = false) -> void:
	if body == null or not body.is_inside_tree():
		return

	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var origin: Vector3 = body.global_position
	# Compute both directions once here so neither snap path queries the camera twice.
	var depth_direction: Vector3 = core.get_depth_direction()
	var horizontal_direction: Vector3 = core.get_screen_horizontal_direction()

	var target_pos: Vector3 = origin
	var has_target: bool = false

	# First, try to find a valid "lane" on the gridmap.
	var grid_snap: Variant = _get_grid_snap_position(core, body, origin, depth_direction, horizontal_direction, assume_grounded)
	if grid_snap != null:
		var grid_depth_offset: Variant = grid_snap.get("depth_offset")
		if grid_depth_offset != null:
			target_pos = origin + depth_direction * (grid_depth_offset as float)
			has_target = true
		elif grid_snap.get("had_floor_candidate", false):
			return

	if not has_target:
		# If grid fails, fall back to raycasting against any solid geometry.
		var hits: Array[Dictionary] = []
		var query := PhysicsRayQueryParameters3D.create(origin, origin, core.collision_mask)
		query.exclude = [body.get_rid()]
		query.hit_from_inside = true

		for v_off in core.vertical_offsets:
			var start: Vector3 = origin + Vector3(0, v_off, 0)
			for dir in [1.0, -1.0]:
				query.from = start
				query.to = start + depth_direction * dir * core.max_distance

				var result: Dictionary = space_state.intersect_ray(query)
				if not result.is_empty():
					hits.append(result)

		if not hits.is_empty():
			var closest_hit: Dictionary = hits[0]
			var min_dist: float = abs(depth_direction.dot(closest_hit["position"] - origin))
			for i in range(1, hits.size()):
				var d: float = abs(depth_direction.dot(hits[i]["position"] - origin))
				if d < min_dist:
					min_dist = d
					closest_hit = hits[i]

			var hit_normal: Vector3 = closest_hit.get("normal", Vector3.ZERO)
			var ray_target: Vector3 = closest_hit["position"] - hit_normal * 0.5
			var snap_distance: float = depth_direction.dot(ray_target - origin)

			target_pos = origin + depth_direction * snap_distance
			has_target = true

	if not has_target:
		return

	var delta: float = body.get_physics_process_delta_time()
	var movement: Vector3

	if force_instant or core.snap_speed <= 0.0:
		movement = target_pos - body.global_position
	else:
		# Use a frame-rate independent lerp for a smooth, snappy feel.
		var current_depth: float = depth_direction.dot(body.global_position)
		var target_depth: float = depth_direction.dot(target_pos)
		var new_depth: float = lerp(current_depth, target_depth, 1.0 - exp(-core.snap_speed * delta))

		if abs(new_depth - target_depth) < 0.001:
			new_depth = target_depth

		movement = depth_direction * (new_depth - current_depth)

	var collision := KinematicCollision3D.new()
	if body.test_move(body.global_transform, movement, collision):
		movement = collision.get_travel()
	body.global_position += movement


# Searches a volume around the player for the best grid cell to snap to.
# "Best" is determined by a scoring system and the current depth priority.
static func _get_grid_snap_position(core: Hyprcore, body: CharacterBody3D, origin: Vector3, depth_direction: Vector3, horizontal_direction: Vector3, assume_grounded: bool = false) -> Variant:
	var active_grid: GridMap = core.get_grid_map()
	if active_grid == null:
		return null
	var block_grid := active_grid as BlockGridMap

	var grounded: bool = assume_grounded or body.is_on_floor()
	var priority: Hyprcore.DepthPriority = core.grounded_depth_priority if grounded else core.airborne_depth_priority

	# Optimization: Work in local space (yay)
	var local_origin: Vector3 = active_grid.to_local(origin)
	var local_horiz_dir: Vector3 = active_grid.global_transform.basis.inverse() * horizontal_direction
	var local_depth_dir: Vector3 = active_grid.global_transform.basis.inverse() * depth_direction
	var cell_size: Vector3 = active_grid.cell_size

	var center_cell: Vector3i = active_grid.local_to_map(local_origin)
	var r_h: int = int(ceil(core.projected_snap_tolerance / min(cell_size.x, cell_size.z))) + 1
	var r_v: int = int(ceil(core.max_floor_snap_height / cell_size.y)) + 2
	var r_d: int = core.search_depth_radius

	# Determine which grid axis (X or Z) is the depth axis.
	var x_is_depth: bool = abs(local_depth_dir.x) > abs(local_depth_dir.z)
	var depth_dir_sign: float = local_depth_dir.x if x_is_depth else local_depth_dir.z
	var depth_center: int = center_cell.x if x_is_depth else center_cell.z
	# Derive the "same lane" tolerance from the grid's actual cell size along the
	# depth axis, instead of a magic constant that only made sense for cell_size ~= 1.0.
	var depth_lane_epsilon: float = (cell_size.x if x_is_depth else cell_size.z) * 0.1

	var had_floor_candidate: bool = false

	# Build the order in which to visit depth slices, based on priority:
	# - NEAREST:    center first, then expand outward (+1, -1, +2, -2, ...)
	# - FRONTMOST:  start from the front and walk backward
	# - BEHINDMOST: start from the back and walk forward (default in air)
	var depth_order: Array[int] = []
	if priority == Hyprcore.DepthPriority.NEAREST:
		depth_order.append(depth_center)
		for i in range(1, r_d + 1):
			depth_order.append(depth_center + i)
			depth_order.append(depth_center - i)
	elif priority == Hyprcore.DepthPriority.FRONTMOST:
		var front: int = depth_center + r_d if depth_dir_sign >= 0.0 else depth_center - r_d
		var step: int  = -1             if depth_dir_sign >= 0.0 else 1
		for i in range(2 * r_d + 1):
			depth_order.append(front + i * step)
	else: # BEHINDMOST
		var back: int = depth_center - r_d if depth_dir_sign >= 0.0 else depth_center + r_d
		var step: int = 1              if depth_dir_sign >= 0.0 else -1
		for i in range(2 * r_d + 1):
			depth_order.append(back + i * step)

	# Scan one depth slice at a time, keeping only candidates with clear destinations and paths.
	for d_val in depth_order:
		var best_depth_offset: float = 0.0
		var best_score: float = INF
		var best_depth_position: float = 0.0
		var best_depth_distance: float = INF
		var has_safe_candidate: bool = false

		for y in range(center_cell.y - r_v, center_cell.y + 2):
			for h in range(-r_h, r_h + 1):
				var cell: Vector3i = Vector3i(d_val, y, center_cell.z + h) if x_is_depth \
								else Vector3i(center_cell.x + h, y, d_val)

				if block_grid != null:
					if not block_grid.is_cell_snap_target(cell):
						continue
				elif active_grid.get_cell_item(cell) == GridMap.INVALID_CELL_ITEM:
					continue

				var local_cell_center: Vector3 = active_grid.map_to_local(cell)
				var cell_top_y: float = local_cell_center.y + cell_size.y * 0.5
				var floor_distance: float = local_origin.y - cell_top_y
				if floor_distance < -0.1 or floor_distance > core.max_floor_snap_height:
					continue

				var horizontal_distance: float = abs(local_horiz_dir.dot(local_cell_center - local_origin))
				if horizontal_distance > core.projected_snap_tolerance:
					continue

				had_floor_candidate = true

				var depth_offset: float = local_depth_dir.dot(local_cell_center - local_origin)
				var depth_distance: float = abs(depth_offset)
				var depth_position: float = local_depth_dir.dot(local_cell_center)
				# Score prioritizes closeness on the 2D plane (horizontal + vertical).
				var score: float = horizontal_distance * 10.0 + floor_distance

				if has_safe_candidate and not _is_better_depth_candidate(priority, score, depth_distance, depth_position, best_score, best_depth_distance, best_depth_position, true, depth_lane_epsilon):
					continue
				if not _is_snap_candidate_safe(core, body, origin, depth_direction, depth_offset):
					continue

				best_score = score
				best_depth_position = depth_position
				best_depth_distance = depth_distance
				best_depth_offset = depth_offset
				has_safe_candidate = true

		if has_safe_candidate:
			return {"had_floor_candidate": true, "depth_offset": best_depth_offset}

	return {"had_floor_candidate": had_floor_candidate, "depth_offset": null}


static func _is_snap_candidate_safe(core: Hyprcore, body: CharacterBody3D, origin: Vector3, depth_direction: Vector3, depth_offset: float) -> bool:
	var target_position: Vector3 = origin + depth_direction * depth_offset
	var movement: Vector3 = target_position - body.global_position
	if not movement.is_zero_approx():
		var collision := KinematicCollision3D.new()
		if body.test_move(body.global_transform, movement, collision):
			var normal: Vector3 = collision.get_normal()
			if normal.y <= 0.5 or absf(movement.dot(normal)) > 0.001:
				return false
			var lifted_transform: Transform3D = body.global_transform
			lifted_transform.origin += Vector3.UP * 0.02
			if body.test_move(lifted_transform, movement):
				return false

	return not _has_body_overlap_at(body, target_position) and _is_candidate_visible(core, body, target_position)


static func _has_body_overlap_at(body: CharacterBody3D, target_position: Vector3) -> bool:
	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var body_transform: Transform3D = body.global_transform
	var target_body_transform: Transform3D = body_transform
	target_body_transform.origin = target_position
	var body_inverse: Transform3D = body_transform.affine_inverse()

	for node in body.find_children("*", "CollisionShape3D", true, false):
		var collision_shape := node as CollisionShape3D
		if collision_shape.disabled or collision_shape.shape == null:
			continue

		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = collision_shape.shape
		query.transform = target_body_transform * body_inverse * collision_shape.global_transform
		query.collision_mask = body.collision_mask
		query.exclude = [body.get_rid()]
		query.margin = 0.0
		query.transform.origin += Vector3.UP * 0.02
		if not space_state.intersect_shape(query, 1).is_empty():
			return true

	return false


static func _is_candidate_visible(core: Hyprcore, body: CharacterBody3D, target_position: Vector3) -> bool:
	var camera: Camera3D = core.get_camera()
	if camera == null:
		return true

	var sample_points: Array[Vector3] = _get_body_visibility_points(body, target_position)
	if sample_points.is_empty():
		sample_points.append(target_position + Vector3.UP * 0.2)

	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(Vector3.ZERO, Vector3.ZERO, core.collision_mask)
	query.exclude = [body.get_rid()]
	for sample_point in sample_points:
		if camera.is_position_behind(sample_point):
			return false
		var screen_position: Vector2 = camera.unproject_position(sample_point)
		query.from = camera.project_ray_origin(screen_position)
		query.to = sample_point
		if not space_state.intersect_ray(query).is_empty():
			return false

	return true


static func _get_body_visibility_points(body: CharacterBody3D, target_position: Vector3) -> Array[Vector3]:
	var points: Array[Vector3] = []
	var body_transform: Transform3D = body.global_transform
	var target_body_transform: Transform3D = body_transform
	target_body_transform.origin = target_position
	var body_inverse: Transform3D = body_transform.affine_inverse()

	for node in body.find_children("*", "CollisionShape3D", true, false):
		var collision_shape := node as CollisionShape3D
		if collision_shape.disabled or collision_shape.shape == null:
			continue

		var shape_transform: Transform3D = target_body_transform * body_inverse * collision_shape.global_transform
		var shape_mesh: ArrayMesh = collision_shape.shape.get_debug_mesh()
		if shape_mesh == null:
			points.append(shape_transform.origin)
			continue

		var bounds: AABB = shape_mesh.get_aabb()
		var min_corner: Vector3 = bounds.position
		var max_corner: Vector3 = bounds.position + bounds.size
		var center: Vector3 = bounds.get_center()
		points.append(shape_transform * center)
		points.append(shape_transform * Vector3(center.x, max_corner.y, center.z))
		for x in [min_corner.x, max_corner.x]:
			for z in [min_corner.z, max_corner.z]:
				points.append(shape_transform * Vector3(x, max_corner.y, z))

	return points


# Decides if a new cell is a better snap target than our current best.
# It strictly enforces the depth priority (front, back, nearest) first, and
# only uses the 2D proximity score as a tie-breaker.
static func _is_better_depth_candidate(
	priority: Hyprcore.DepthPriority,
	score: float,
	depth_distance: float,
	depth_position: float,
	best_score: float,
	best_depth_distance: float,
	best_depth_position: float,
	has_candidate: bool,
	depth_lane_epsilon: float = 0.1
	) -> bool:
	if not has_candidate:
		return true

	match priority:
		Hyprcore.DepthPriority.FRONTMOST:
			if depth_position > best_depth_position + depth_lane_epsilon: return true
			if depth_position < best_depth_position - depth_lane_epsilon: return false
		Hyprcore.DepthPriority.BEHINDMOST:
			if depth_position < best_depth_position - depth_lane_epsilon: return true
			if depth_position > best_depth_position + depth_lane_epsilon: return false
		_: # NEAREST
			if depth_distance < best_depth_distance - depth_lane_epsilon: return true
			if depth_distance > best_depth_distance + depth_lane_epsilon: return false

	# If candidates are in the same depth "lane", pick the one with the better score.
	return score < best_score
