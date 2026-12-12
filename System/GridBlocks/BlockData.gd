class_name BlockData
extends Resource

@export_group("Info")
@export var block_name: String = ""
enum blocktype {
	BLOCK, # Terrain and platforms; provides ground support by default.
	OBJECT, # Classification only; this type does not imply interaction.
	DECORATION, # Visual classification; does not provide ground support by default.
	SOMETHING # Special classification; does not provide ground support by default.
}
@export var type: blocktype = blocktype.BLOCK # Type defines the default ground support category.
@export var blockpack: String = "" # The name of the blockpack this block belongs to. Used for organization and filtering in the editor.
@export_group("Properties")
@export var solid: bool = true
enum GroundSupport { AUTO, ALWAYS, NEVER }
@export var ground_support: GroundSupport = GroundSupport.AUTO
enum VisibleFrom { ALL, FRONT, LEFT, RIGHT, BACK, NONE }
@export var visible_from: VisibleFrom = VisibleFrom.ALL # Determines which sides of the block are visible.
# Gameplay specific properties
@export_range(0.0, 1.0, 0.05) var slippery: float = 0.0
@export var climbable: bool = false
@export var breakable: bool = false
@export var deadly: bool = false
@export var safe_spawnable: bool = true

func is_snap_target() -> bool:
	match ground_support:
		GroundSupport.ALWAYS: return true
		GroundSupport.NEVER: return false
		GroundSupport.AUTO:
			return type == blocktype.BLOCK
	return false

func is_safe_floor() -> bool:
	return is_snap_target() and not deadly

func is_safe_spawn() -> bool:
	return safe_spawnable and not deadly