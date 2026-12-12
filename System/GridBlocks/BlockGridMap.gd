class_name BlockGridMap
extends GridMap

@export var block_catalog: BlockCatalog

# OPTIONAL: Override the block data for specific cells in the level
@export var cell_overide: Dictionary[Vector3i, BlockData] = {}

const INVALID_CELL: Vector3i = Vector3i(2147483647, 2147483647, 2147483647)

var _data_by_id: Dictionary[int, BlockData] = {}
var _snap_target_by_id: Dictionary[int, bool] = {}

func _ready() -> void:
	_build_lookup()

func _build_lookup() -> void:
	_data_by_id.clear()
	_snap_target_by_id.clear()
	if block_catalog == null or mesh_library == null:
		return
	for data: BlockData in block_catalog.blocks:
		if data == null:
			continue
		if data.block_name.is_empty():
			continue
		var item_id: int = mesh_library.find_item_by_name(data.block_name)
		if item_id != INVALID_CELL_ITEM:
			_data_by_id[item_id] = data
			_snap_target_by_id[item_id] = data.is_snap_target()
		else:
			push_warning("BlockData with name '%s' not found in MeshLibrary" % data.block_name)

## Returns BlockData from a cell position in the gridmap (Vector3i)
func get_cell_data(cell: Vector3i) -> BlockData:
	if cell == INVALID_CELL:
		return null
	if cell_overide.has(cell):
		return cell_overide[cell]
	var item_id: int = get_cell_item(cell)
	if item_id == INVALID_CELL_ITEM:
		return null
	return _data_by_id.get(item_id, null)

## Returns whether an occupied cell can be used as a snap target.
func is_cell_snap_target(cell: Vector3i) -> bool:
	if cell == INVALID_CELL:
		return false
	var item_id: int = get_cell_item(cell)
	if item_id == INVALID_CELL_ITEM:
		return false
	if not cell_overide.is_empty() and cell_overide.has(cell):
		var override_data: BlockData = cell_overide[cell]
		return override_data == null or override_data.is_snap_target()
	return _snap_target_by_id.get(item_id, true)

## Returns whether an occupied cell can be used as a safe floor.
func is_cell_safe_floor(cell: Vector3i) -> bool:
	return is_cell_snap_target(cell) and not is_cell_deadly(cell)

## Returns whether an occupied cell can be used as a respawn floor.
func is_cell_safe_spawn(cell: Vector3i) -> bool:
	if cell == INVALID_CELL or get_cell_item(cell) == INVALID_CELL_ITEM:
		return false
	var data: BlockData = get_cell_data(cell)
	return data == null or data.is_safe_spawn()

## Returns whether a cell's BlockData matches the given type.
func is_cell_of_type(cell: Vector3i, type: BlockData.blocktype) -> bool:
	var data: BlockData = get_cell_data(cell)
	return data != null and data.type == type

## Returns BlockData from a global position in 3D (Example: Colision Point)
func get_cell_data_from_global(world_position: Vector3) -> BlockData:
	var cell: Vector3i = local_to_map(to_local(world_position))
	return get_cell_data(cell)

func is_cell_solid(cell: Vector3i) -> bool:
	var data: BlockData = get_cell_data(cell)
	return data != null and data.solid
func is_cell_climbable(cell: Vector3i) -> bool:
	var data: BlockData = get_cell_data(cell)
	return data != null and data.climbable
func is_cell_deadly(cell: Vector3i) -> bool:
	var data: BlockData = get_cell_data(cell)
	return data != null and data.deadly

## Returns the cell hit by a KinematicCollision3D, or INVALID_CELL if the collider is not this grid.
func get_collision_cell(col: KinematicCollision3D) -> Vector3i:
	if col == null or col.get_collider() != self:
		return INVALID_CELL
	var hit_point: Vector3 = col.get_position() - col.get_normal() * 0.1
	return local_to_map(to_local(hit_point))

## Returns BlockData for the cell hit by a KinematicCollision3D (nudging into the block along -normal).
func get_collision_block_data(col: KinematicCollision3D) -> BlockData:
	if col == null or col.get_collider() != self:
		return null
	return get_cell_data(get_collision_cell(col))

## Returns BlockData for the floor block beneath a CharacterBody3D (or null if none).
func get_floor_block_data(body: CharacterBody3D) -> BlockData:
	if body == null:
		return null
	var saw_floor_collision: bool = false
	for i in body.get_slide_collision_count():
		var col: KinematicCollision3D = body.get_slide_collision(i)
		if col != null and col.get_normal().y > 0.5:
			saw_floor_collision = true
			var data: BlockData = get_collision_block_data(col)
			if data != null:
				return data
	if saw_floor_collision or not body.is_on_floor():
		return null
	var below_pos: Vector3 = body.global_position - Vector3(0.0, 0.6, 0.0)
	return get_cell_data_from_global(below_pos)

## Returns BlockData for a wall block touched by a CharacterBody3D (or null if none).
func get_wall_block_data(body: CharacterBody3D) -> BlockData:
	if body == null:
		return null
	for i in body.get_slide_collision_count():
		var col: KinematicCollision3D = body.get_slide_collision(i)
		if col != null and absf(col.get_normal().y) <= 0.5:
			var data: BlockData = get_collision_block_data(col)
			if data != null:
				return data
	return null

## Returns true if the CharacterBody3D is colliding with or standing on any deadly block.
func is_touching_deadly(body: CharacterBody3D) -> bool:
	if body == null:
		return false
	var saw_floor: bool = false
	for i in body.get_slide_collision_count():
		var col: KinematicCollision3D = body.get_slide_collision(i)
		if col == null:
			continue
		if col.get_normal().y > 0.5:
			saw_floor = true
		if col.get_collider() != self:
			continue
		var data: BlockData = get_cell_data(get_collision_cell(col))
		if data != null and data.deadly:
			return true
	if body.is_on_floor() and not saw_floor:
		var floor_data: BlockData = get_cell_data_from_global(body.global_position - Vector3(0.0, 0.6, 0.0))
		if floor_data != null and floor_data.deadly:
			return true
	return false
