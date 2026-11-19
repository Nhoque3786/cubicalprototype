class_name BlockData
extends Resource

@export_group("Block Properties") # Propreties for what the block does ingame
@export var block_name: String = ""
@export var solid: bool = true
@export_range(0.0, 1.0, 0.05) var slippery: float = 0.0
@export var climbable: bool = false
@export var breakable: bool = false
@export var deadly: bool = false

