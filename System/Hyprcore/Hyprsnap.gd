# Hyprsnap: the grid/raycast snapping that makes 2D platforming possible on 3D.
# Stateless logic (no scene presence). It operates on a Hyprcore node, which
# supplies the tuning values, direction helpers and active GridMap. Kept apart
# from the rotation code (Hyprcube) so the heavy depth-search math stands alone.
class_name Hyprsnap

const FRONT_SNAP_COLLISION_CLEARANCE: float = 0.02
const EMBEDDED_OVERLAP_INSET: float = 0.004
const FRONT_SNAP_FLOOR_TOLERANCE: float = 0.15
const FALLBACK_DIRECTIONS: Array[float] = [1.0, -1.0]
# Sentinel for `priority_override`: use the core's grounded/airborne depth priority.
const NO_PRIORITY_OVERRIDE: int = -1


# Grid-local geometry shared by both lane searches: which GridMap axis is depth,
# where the body sits, and which cells of a depth slice can be stood on.
class LaneGrid:
	var grid: GridMap
	var block_grid: BlockGridMap
	var local_origin: Vector3
	var center_cell: Vector3i
	var depth_is_x: bool
	var front_sign: int
	var horizontal_radius: int
	var horizontal_tolerance: float
	var lane_tolerance: float
	var local_horizontal: Vector3

	func _init(core: Hyprcore, active_grid: GridMap, origin: Vector3, depth_direction: Vector3, horizontal_direction: Vector3) -> void:
		grid = active_grid
		block_grid = active_grid as BlockGridMap
		# Search in grid-local space so rotated GridMaps still use their own cell axes.
		local_origin = grid.to_local(origin)
		center_cell = grid.local_to_map(local_origin)
		var inverse_grid_basis: Basis = grid.global_transform.basis.inverse()
		var local_depth: Vector3 = inverse_grid_basis * depth_direction
		local_horizontal = inverse_grid_basis * horizontal_direction
		# The larger local component identifies which GridMap axis represents depth.
		depth_is_x = absf(local_depth.x) > absf(local_depth.z)
		front_sign = 1 if (local_depth.x if depth_is_x else local_depth.z) >= 0.0 else -1
		var cell_size: Vector3 = grid.cell_size
		horizontal_tolerance = core.projected_snap_tolerance
		horizontal_radius = int(ceil(horizontal_tolerance / minf(cell_size.x, cell_size.z))) + 1
		# Offsets smaller than one tenth of a cell count as the same depth lane.
		lane_tolerance = (cell_size.x if depth_is_x else cell_size.z) * 0.1

	func center_depth() -> int:
		return center_cell.x if depth_is_x else center_cell.z

	# Only the screen-horizontal projection matters, not the full 3D distance.
	func horizontal_distance(cell_center_local: Vector3) -> float:
		return absf(local_horizontal.dot(cell_center_local - local_origin))

	# Local centers of a slice's snap-target cells within horizontal tolerance (Y outer, horizontal inner).
	func floor_cell_centers(depth_index: int, min_y: int, max_y: int) -> Array[Vector3]:
		var centers: Array[Vector3] = []
		for y in range(min_y, max_y + 1):
			for offset in range(-horizontal_radius, horizontal_radius + 1):
				var cell := Vector3i(depth_index, y, center_cell.z + offset) if depth_is_x \
					else Vector3i(center_cell.x + offset, y, depth_index)
				if block_grid != null:
					if not block_grid.is_cell_snap_target(cell):
						continue
				elif grid.get_cell_item(cell) == GridMap.INVALID_CELL_ITEM:
					continue
				var center: Vector3 = grid.map_to_local(cell)
				if horizontal_distance(center) <= horizontal_tolerance:
					centers.append(center)
		return centers


# Snaps the body to the nearest valid 2D plane.
# This is the secret sauce: it first tries to snap to a gridmap "lane", and if
# that fails, it falls back to raycasting against level geometry.
#
# `assume_grounded` forces grounded depth priority even when is_on_floor() is stale
# (e.g. right after a respawn teleport), so we don't pick an airborne Z and float.
# `priority_override` (a Hyprcore.DepthPriority) replaces the core's priority for this
# single snap only, so one-off snaps (e.g. after a world rotation) can keep the body
# in its current lane without changing the continuous-movement/respawn defaults.
static func snap_to_grid(
	core: Hyprcore,
	body: CharacterBody3D,
	force_instant: bool = false,
	assume_grounded: bool = false,
	priority_override: int = NO_PRIORITY_OVERRIDE
) -> void:
	if core == null or body == null or not body.is_inside_tree():
		return

	var origin: Vector3 = body.global_position
	var depth_direction: Vector3 = core.get_depth_direction()
	var body_shapes: Array[Dictionary] = _collect_body_shapes(body)
	var overlap_query := _make_overlap_query(body)
	var started_embedded: bool = _has_embedded_overlap_at(body, origin, body_shapes, overlap_query)
	# One collision result is shared by every slice test and the final move.
	var collision := KinematicCollision3D.new()

	var target: Variant = null
	var from_grid: bool = false
	var grid_candidate: Variant = _get_grid_snap_position(
		core, body, origin, depth_direction, core.get_screen_horizontal_direction(),
		assume_grounded, body_shapes, started_embedded, overlap_query, priority_override, collision
	)
	if grid_candidate != null and grid_candidate.depth_offset != null:
		target = origin + depth_direction * (grid_candidate.depth_offset as float)
		from_grid = true
	elif grid_candidate != null and grid_candidate.had_floor_candidate:
		# A floor was found but rejected, so raycasting must not bypass its blockers.
		return
	else:
		target = _find_fallback_snap_position(core, body, origin, depth_direction)
	if target == null:
		return

	var movement: Vector3 = _get_snap_movement(core, body, target, depth_direction, force_instant)
	if movement.is_zero_approx():
		return

	# When the body starts embedded inside a block, test_move() stops immediately
	# with zero travel; let validated grid candidates move the body out. Grid candidates
	# reuse the validation's floor-graze retry so a validated path isn't cut short.
	if not (started_embedded and from_grid) and _is_snap_move_blocked(body, movement, collision, from_grid):
		movement = collision.get_travel()
	body.global_position += movement


static func _find_fallback_snap_position(core: Hyprcore, body: CharacterBody3D, origin: Vector3, depth_direction: Vector3) -> Variant:
	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var query := _make_ray_query(core.collision_mask, body)
	query.hit_from_inside = true

	var closest_hit: Dictionary = {}
	var closest_hit_distance: float = INF
	for vertical_offset in core.vertical_offsets:
		var ray_start: Vector3 = origin + Vector3(0.0, vertical_offset, 0.0)
		for direction_sign in FALLBACK_DIRECTIONS:
			query.from = ray_start
			query.to = ray_start + depth_direction * direction_sign * core.max_distance
			var hit: Dictionary = space_state.intersect_ray(query)
			if hit.is_empty() or not _is_fallback_snap_target(hit):
				continue
			var hit_depth_distance: float = absf(depth_direction.dot(hit["position"] - origin))
			if closest_hit.is_empty() or hit_depth_distance < closest_hit_distance:
				closest_hit_distance = hit_depth_distance
				closest_hit = hit

	if closest_hit.is_empty():
		return null
	var ray_target_position: Vector3 = closest_hit["position"] - closest_hit.get("normal", Vector3.ZERO) * 0.5
	return origin + depth_direction * depth_direction.dot(ray_target_position - origin)


static func _get_snap_movement(
	core: Hyprcore,
	body: CharacterBody3D,
	target_position: Vector3,
	depth_direction: Vector3,
	force_instant: bool
) -> Vector3:
	if force_instant or core.snap_speed <= 0.0:
		return target_position - body.global_position

	# Use a frame-rate independent lerp for a smooth, snappy feel.
	var current_depth: float = depth_direction.dot(body.global_position)
	var target_depth: float = depth_direction.dot(target_position)
	var delta: float = body.get_physics_process_delta_time()
	var new_depth: float = lerp(current_depth, target_depth, 1.0 - exp(-core.snap_speed * delta))
	if absf(new_depth - target_depth) < 0.001:
		new_depth = target_depth

	return depth_direction * (new_depth - current_depth)


static func is_body_occluded(
	core: Hyprcore,
	body: CharacterBody3D,
	aim_height: float,
	collision_mask: int = -1,
	ray_query: PhysicsRayQueryParameters3D = null
) -> bool:
	if body == null or not body.is_inside_tree():
		return false

	var camera: Camera3D = core.get_camera() if core != null else null
	if camera == null:
		var viewport: Viewport = body.get_viewport()
		if viewport != null:
			camera = viewport.get_camera_3d()
	if camera == null:
		return false

	var mask: int = collision_mask
	if mask < 0:
		mask = core.collision_mask if core != null else 1
	var query: PhysicsRayQueryParameters3D = ray_query if ray_query != null else _make_ray_query(mask, body)
	query.collision_mask = mask
	var target: Vector3 = body.global_position + Vector3.UP * aim_height
	return _is_point_hidden(camera, body.get_world_3d().direct_space_state, query, target)


static func find_front_visible_depth(core: Hyprcore, body: CharacterBody3D) -> Variant:
	if core == null or body == null or not body.is_inside_tree():
		return null
	var active_grid: GridMap = core.get_grid_map()
	var body_shapes: Array[Dictionary] = _collect_body_shapes(body)
	if active_grid == null or body_shapes.is_empty():
		return null

	# Find the lowest world-space point of every collision shape, including rotated shapes.
	var body_transform: Transform3D = body.global_transform
	var origin: Vector3 = body.global_position
	var feet_world_y: float = INF
	for entry in body_shapes:
		var shape_bounds: AABB = body_transform * (entry["relative_transform"] as Transform3D) * (entry["local_aabb"] as AABB)
		feet_world_y = minf(feet_world_y, shape_bounds.position.y)

	var depth_direction: Vector3 = core.get_depth_direction()
	var lanes := LaneGrid.new(core, active_grid, origin, depth_direction, core.get_screen_horizontal_direction())
	# Floor cells are searched in the GridMap's local Y axis, even when the map is rotated.
	var feet_local_y: float = active_grid.to_local(Vector3(origin.x, feet_world_y, origin.z)).y
	var cell_height: float = maxf(active_grid.cell_size.y, 0.001)
	var min_y: int = floori((feet_local_y - FRONT_SNAP_FLOOR_TOLERANCE) / cell_height) - 1
	var max_y: int = ceili((feet_local_y + FRONT_SNAP_FLOOR_TOLERANCE) / cell_height)
	var overlap_query := _make_overlap_query(body)
	var ray_query := _make_ray_query(core.collision_mask, body)
	var lifted_transform: Transform3D = body_transform.translated(Vector3.UP * FRONT_SNAP_COLLISION_CLEARANCE)

	# Scan from the furthest front lane back toward the player's current lane.
	for i in range(core.search_depth_radius):
		var depth_index: int = _depth_cell_at(
			Hyprcore.DepthPriority.FRONTMOST, lanes.center_depth(), core.search_depth_radius, lanes.front_sign, i
		)
		var last_tested_offset: Variant = null
		for cell_center_local in lanes.floor_cell_centers(depth_index, min_y, max_y):
			# Compare the collision-shape feet with the top face, not the cell center.
			var cell_top_world_y: float = active_grid.to_global(cell_center_local + Vector3.UP * active_grid.cell_size.y * 0.5).y
			if absf(feet_world_y - cell_top_world_y) > FRONT_SNAP_FLOOR_TOLERANCE:
				continue
			var depth_offset: float = depth_direction.dot(active_grid.to_global(cell_center_local) - origin)
			if depth_offset <= lanes.lane_tolerance:
				continue
			# Several floor cells can share a depth lane; test each offset once, even if it gets rejected.
			if last_tested_offset != null and is_equal_approx(depth_offset, last_tested_offset):
				continue
			last_tested_offset = depth_offset

			var movement: Vector3 = depth_direction * depth_offset
			var target: Vector3 = origin + movement
			if _is_destination_free(lanes, body, body_shapes, target, overlap_query) \
					and not body.test_move(lifted_transform, movement) \
					and _is_candidate_visible(core, body, target, body_shapes, depth_direction, ray_query):
				return depth_offset

	return null


static func snap_forward_to_visible(core: Hyprcore, body: CharacterBody3D) -> bool:
	var depth_offset: Variant = find_front_visible_depth(core, body)
	if depth_offset == null:
		return false

	body.global_position += core.get_depth_direction() * (depth_offset as float)
	return true


# Searches a volume around the player for the best grid cell to snap to.
# Depth priority (frontmost, behindmost, nearest) decides first; the 2D score breaks ties.
static func _get_grid_snap_position(
	core: Hyprcore,
	body: CharacterBody3D,
	origin: Vector3,
	depth_direction: Vector3,
	horizontal_direction: Vector3,
	assume_grounded: bool,
	body_shapes: Array[Dictionary],
	started_embedded: bool,
	overlap_query: PhysicsShapeQueryParameters3D,
	priority_override: int = NO_PRIORITY_OVERRIDE,
	collision: KinematicCollision3D = null
) -> Variant:
	var active_grid: GridMap = core.get_grid_map()
	if active_grid == null:
		return null
	if collision == null:
		collision = KinematicCollision3D.new()

	var lanes := LaneGrid.new(core, active_grid, origin, depth_direction, horizontal_direction)
	var ray_query := _make_ray_query(core.collision_mask, body)
	var camera: Camera3D = core.get_camera()
	var grounded: bool = assume_grounded or body.is_on_floor()
	var priority: Hyprcore.DepthPriority = core.grounded_depth_priority if grounded else core.airborne_depth_priority
	if priority_override != NO_PRIORITY_OVERRIDE:
		priority = priority_override as Hyprcore.DepthPriority
	var cell_height: float = active_grid.cell_size.y
	var min_y: int = lanes.center_cell.y - (int(ceil(core.max_floor_snap_height / cell_height)) + 2)
	var had_floor_candidate: bool = false
	var hidden_distance: float = INF
	var hidden_score: float = INF
	var hidden_offset: Variant = null

	# Scan one depth slice at a time in priority order, running safety/visibility once per slice.
	for i in range(2 * core.search_depth_radius + 1):
		var depth_index: int = _depth_cell_at(priority, lanes.center_depth(), core.search_depth_radius, lanes.front_sign, i)
		var best_key: float = -INF
		var best_score: float = INF
		var best_offset: float = 0.0
		for cell_center_local in lanes.floor_cell_centers(depth_index, min_y, lanes.center_cell.y + 1):
			# Signed gap from the body's origin to the cell's top; positive means the floor is below it.
			var floor_gap: float = lanes.local_origin.y - (cell_center_local.y + cell_height * 0.5)
			if floor_gap < -0.1 or floor_gap > core.max_floor_snap_height:
				continue
			had_floor_candidate = true

			var cell_center_world: Vector3 = active_grid.to_global(cell_center_local)
			var depth_offset: float = depth_direction.dot(cell_center_world - origin)
			# Higher key wins: depth position for front/behind, closeness for nearest.
			var key: float = -absf(depth_offset)
			if priority != Hyprcore.DepthPriority.NEAREST:
				key = depth_direction.dot(cell_center_world) * (1.0 if priority == Hyprcore.DepthPriority.FRONTMOST else -1.0)
			# Weight horizontal offset more heavily, then use the floor gap in the 2D score.
			var score: float = lanes.horizontal_distance(cell_center_local) * 10.0 + floor_gap
			if _ranks_higher(key, score, best_key, best_score, lanes.lane_tolerance):
				best_key = key
				best_score = score
				best_offset = depth_offset

		if best_key == -INF:
			continue
		var target: Vector3 = origin + depth_direction * best_offset
		# Targets behind or too close to the camera are discarded, even as hidden fallbacks.
		if camera != null and (camera.is_position_behind(target)
				or depth_direction.dot(camera.global_position - target) < core.min_camera_snap_distance):
			continue
		if not _is_snap_destination_and_path_clear(lanes, body, target, body_shapes, started_embedded, overlap_query, collision):
			continue
		if _is_candidate_visible(core, body, target, body_shapes, depth_direction, ray_query):
			return {"had_floor_candidate": true, "depth_offset": best_offset}
		# Safe but occluded: keep the nearest hidden lane so a hidden player stays on a supported
		# lane. Delta form (not _ranks_higher) keeps the original float comparison bit-exact.
		var hidden_delta: float = absf(best_offset) - hidden_distance
		if hidden_delta < -lanes.lane_tolerance \
				or (absf(hidden_delta) <= lanes.lane_tolerance and best_score < hidden_score):
			hidden_distance = absf(best_offset)
			hidden_score = best_score
			hidden_offset = best_offset

	return {"had_floor_candidate": had_floor_candidate, "depth_offset": hidden_offset}


# Higher key wins; keys within the lane tolerance count as the same lane and fall back to the lower score.
static func _ranks_higher(key: float, score: float, best_key: float, best_score: float, tolerance: float) -> bool:
	if key > best_key + tolerance:
		return true
	if key < best_key - tolerance:
		return false
	return score < best_score


# The i-th depth cell to visit: nearest expands center, +1, -1, +2...; the others walk from one edge.
static func _depth_cell_at(priority: Hyprcore.DepthPriority, center: int, radius: int, front_sign: int, i: int) -> int:
	match priority:
		Hyprcore.DepthPriority.NEAREST:
			var ring: int = (i + 1) >> 1
			return center + ring if (i & 1) == 1 else center - ring
		Hyprcore.DepthPriority.FRONTMOST:
			return center + front_sign * (radius - i)
		_:
			return center - front_sign * (radius - i)


static func _is_snap_destination_and_path_clear(
	lanes: LaneGrid,
	body: CharacterBody3D,
	target_position: Vector3,
	body_shapes: Array[Dictionary],
	started_embedded: bool,
	overlap_query: PhysicsShapeQueryParameters3D,
	collision: KinematicCollision3D
) -> bool:
	if not _is_destination_free(lanes, body, body_shapes, target_position, overlap_query):
		return false
	var movement: Vector3 = target_position - body.global_position
	return started_embedded or movement.is_zero_approx() or not _is_snap_move_blocked(body, movement, collision)


# True when `movement` is blocked; `collision` then holds the blocking contact and travel.
# With `allow_floor_graze`, only a floor contact perpendicular to the movement may be
# retried from slightly higher, so path validation and the final snap move agree.
static func _is_snap_move_blocked(
	body: CharacterBody3D,
	movement: Vector3,
	collision: KinematicCollision3D,
	allow_floor_graze: bool = true
) -> bool:
	if not body.test_move(body.global_transform, movement, collision):
		return false
	if not allow_floor_graze:
		return true
	var normal: Vector3 = collision.get_normal()
	if normal.y <= 0.5 or absf(movement.dot(normal)) > 0.001:
		return true
	return body.test_move(body.global_transform.translated(Vector3.UP * FRONT_SNAP_COLLISION_CLEARANCE), movement, collision)


static func _is_destination_free(
	lanes: LaneGrid,
	body: CharacterBody3D,
	body_shapes: Array[Dictionary],
	target_position: Vector3,
	overlap_query: PhysicsShapeQueryParameters3D
) -> bool:
	return not _is_grid_destination_occupied(lanes.grid, lanes.block_grid, body, body_shapes, target_position) \
		and not _has_shape_overlap_at(body, target_position, FRONT_SNAP_COLLISION_CLEARANCE, body_shapes, overlap_query, 0.0)


static func _make_overlap_query(body: CharacterBody3D) -> PhysicsShapeQueryParameters3D:
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask = body.collision_mask
	query.exclude = [body.get_rid()]
	query.margin = 0.0
	return query


static func _make_ray_query(collision_mask: int, body: CharacterBody3D) -> PhysicsRayQueryParameters3D:
	var query := PhysicsRayQueryParameters3D.create(Vector3.ZERO, Vector3.ZERO, collision_mask)
	query.exclude = [body.get_rid()]
	return query


static func _collect_body_shapes(body: CharacterBody3D) -> Array[Dictionary]:
	var shapes: Array[Dictionary] = []
	var body_inverse: Transform3D = body.global_transform.affine_inverse()
	for node in body.find_children("*", "CollisionShape3D", true, false):
		var collision_shape := node as CollisionShape3D
		if collision_shape.disabled or collision_shape.shape == null:
			continue
		shapes.append({
			"shape": collision_shape.shape,
			"relative_transform": body_inverse * collision_shape.global_transform,
			"local_aabb": _get_shape_local_aabb(collision_shape.shape),
		})
	return shapes


static func _get_shape_local_aabb(shape: Shape3D) -> AABB:
	var size: Vector3
	if shape is BoxShape3D:
		size = (shape as BoxShape3D).size
	elif shape is CapsuleShape3D or shape is CylinderShape3D:
		var radius: float = shape.get("radius")
		var height: float = shape.get("height")
		size = Vector3(radius * 2.0, height, radius * 2.0)
	elif shape is SphereShape3D:
		size = Vector3.ONE * (shape as SphereShape3D).radius * 2.0
	else:
		var debug_mesh: ArrayMesh = shape.get_debug_mesh()
		return debug_mesh.get_aabb() if debug_mesh != null else AABB()
	return AABB(-size * 0.5, size)


static func _is_grid_destination_occupied(
	active_grid: GridMap,
	block_grid: BlockGridMap,
	body: CharacterBody3D,
	body_shapes: Array[Dictionary],
	target_position: Vector3
) -> bool:
	if (active_grid.collision_layer & body.collision_mask) == 0:
		return false

	var target_body_transform: Transform3D = body.global_transform
	target_body_transform.origin = target_position + Vector3.UP * FRONT_SNAP_COLLISION_CLEARANCE
	var body_in_grid: Transform3D = active_grid.global_transform.affine_inverse() * target_body_transform

	for entry in body_shapes:
		var local_aabb: AABB = entry["local_aabb"]
		var shrink: Vector3 = (local_aabb.size * 0.25).min(Vector3.ONE * FRONT_SNAP_COLLISION_CLEARANCE)
		var shrunk_aabb := AABB(local_aabb.position + shrink, local_aabb.size - shrink * 2.0)
		var grid_bounds: AABB = body_in_grid * (entry["relative_transform"] as Transform3D) * shrunk_aabb
		var min_cell: Vector3i = active_grid.local_to_map(grid_bounds.position)
		var max_cell: Vector3i = active_grid.local_to_map(grid_bounds.end)
		for cx in range(min_cell.x, max_cell.x + 1):
			for cy in range(min_cell.y, max_cell.y + 1):
				for cz in range(min_cell.z, max_cell.z + 1):
					var cell := Vector3i(cx, cy, cz)
					if active_grid.get_cell_item(cell) == GridMap.INVALID_CELL_ITEM:
						continue
					# Uncatalogued cells (no data) block like solid ones.
					var data: BlockData = block_grid.get_cell_data(cell) if block_grid != null else null
					if block_grid == null or data == null or data.solid:
						return true

	return false


static func _has_embedded_overlap_at(
	body: CharacterBody3D,
	origin: Vector3,
	body_shapes: Array[Dictionary],
	overlap_query: PhysicsShapeQueryParameters3D
) -> bool:
	return _has_shape_overlap_at(body, origin, 0.0, body_shapes, overlap_query, EMBEDDED_OVERLAP_INSET)


static func _has_shape_overlap_at(
	body: CharacterBody3D,
	position: Vector3,
	lift: float,
	body_shapes: Array[Dictionary],
	overlap_query: PhysicsShapeQueryParameters3D,
	inset: float
) -> bool:
	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var body_transform: Transform3D = body.global_transform
	body_transform.origin = position + Vector3.UP * lift

	for entry in body_shapes:
		var query_shape: Shape3D = entry["shape"]
		if inset > 0.0:
			var inset_shape: Shape3D = _get_inset_shape(entry, inset)
			if inset_shape != null:
				query_shape = inset_shape
		overlap_query.shape = query_shape
		overlap_query.transform = body_transform * (entry["relative_transform"] as Transform3D)
		if not space_state.intersect_shape(overlap_query, 1).is_empty():
			return true

	return false


# Inset shapes are cached on the collected shape entry, so each entry builds at most one.
static func _get_inset_shape(entry: Dictionary, inset: float) -> Shape3D:
	if entry.get("inset", -1.0) != inset:
		entry["inset"] = inset
		entry["inset_shape"] = _create_inset_shape(entry["shape"], inset)
	return entry["inset_shape"]


static func _create_inset_shape(shape: Shape3D, inset: float) -> Shape3D:
	if shape is BoxShape3D:
		var src_box := shape as BoxShape3D
		var inset_box := BoxShape3D.new()
		inset_box.size = (src_box.size - Vector3.ONE * inset * 2.0).max(src_box.size * 0.5)
		return inset_box
	if shape is CapsuleShape3D:
		var src_cap := shape as CapsuleShape3D
		var inset_cap := CapsuleShape3D.new()
		inset_cap.radius = maxf(src_cap.radius - inset, src_cap.radius * 0.5)
		inset_cap.height = maxf(src_cap.height - inset * 2.0, inset_cap.radius * 2.0)
		return inset_cap
	if shape is CylinderShape3D:
		var src_cyl := shape as CylinderShape3D
		var inset_cyl := CylinderShape3D.new()
		inset_cyl.radius = maxf(src_cyl.radius - inset, src_cyl.radius * 0.5)
		inset_cyl.height = maxf(src_cyl.height - inset * 2.0, src_cyl.height * 0.5)
		return inset_cyl
	if shape is SphereShape3D:
		var src_sphere := shape as SphereShape3D
		var inset_sphere := SphereShape3D.new()
		inset_sphere.radius = maxf(src_sphere.radius - inset, src_sphere.radius * 0.5)
		return inset_sphere
	return null


static func _is_candidate_visible(
	core: Hyprcore,
	body: CharacterBody3D,
	target_position: Vector3,
	body_shapes: Array[Dictionary],
	depth_direction: Vector3,
	ray_query: PhysicsRayQueryParameters3D
) -> bool:
	var camera: Camera3D = core.get_camera()
	if camera == null:
		return true
	if depth_direction.dot(camera.global_position - target_position) < core.min_camera_snap_distance:
		return false

	var sample_points: Array[Vector3] = _get_body_visibility_points(body, target_position, body_shapes)
	if sample_points.is_empty():
		sample_points.append(target_position + Vector3.UP * 0.2)

	var space_state: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	for sample_point in sample_points:
		if depth_direction.dot(camera.global_position - sample_point) < core.min_camera_snap_distance:
			return false
		if _is_point_hidden(camera, space_state, ray_query, sample_point):
			return false
	return true


# A point behind the camera counts as hidden; otherwise cast the camera ray toward it.
static func _is_point_hidden(
	camera: Camera3D,
	space_state: PhysicsDirectSpaceState3D,
	query: PhysicsRayQueryParameters3D,
	point: Vector3
) -> bool:
	if camera.is_position_behind(point):
		return true
	query.from = camera.project_ray_origin(camera.unproject_position(point))
	query.to = point
	return not space_state.intersect_ray(query).is_empty()


static func _get_body_visibility_points(body: CharacterBody3D, target_position: Vector3, body_shapes: Array[Dictionary]) -> Array[Vector3]:
	var points: Array[Vector3] = []
	var target_body_transform: Transform3D = body.global_transform
	target_body_transform.origin = target_position

	for entry in body_shapes:
		var shape_transform: Transform3D = target_body_transform * (entry["relative_transform"] as Transform3D)
		var bounds: AABB = entry["local_aabb"]
		if bounds.size.is_zero_approx():
			points.append(shape_transform.origin)
			continue

		var min_corner: Vector3 = bounds.position
		var max_corner: Vector3 = bounds.end
		var center: Vector3 = bounds.get_center()
		points.append(shape_transform * center)
		points.append(shape_transform * Vector3(center.x, max_corner.y, center.z))
		for corner_x in [min_corner.x, max_corner.x]:
			for corner_z in [min_corner.z, max_corner.z]:
				points.append(shape_transform * Vector3(corner_x, max_corner.y, corner_z))

	return points


static func _is_fallback_snap_target(hit: Dictionary) -> bool:
	var block_grid: BlockGridMap = hit.get("collider") as BlockGridMap
	if block_grid == null:
		return true

	var hit_position: Vector3 = hit.get("position", Vector3.ZERO)
	var hit_normal: Vector3 = hit.get("normal", Vector3.ZERO)
	var cell: Vector3i = block_grid.local_to_map(block_grid.to_local(hit_position - hit_normal * 0.1))
	return block_grid.is_cell_snap_target(cell)
