# Cubic (player)'s internals.
# Adapted for the new Hyprcore system.
extends CharacterBody3D
class_name Player

enum State { IDLE, MOVING, AIR, ROTATING, CLIMBING, GRABBING, DEAD }

@warning_ignore("unused_signal")
signal died
@warning_ignore("unused_signal")
signal respawned

@export_group("References")
@export var hyprcore: Hyprcore

@export_group("Movement")
# TODO: add a way for levels to control these variables
@export var speed: float = 6.0
@export var acceleration: float = 60.0
@export var friction: float = 50.0
@export var jump_power: float = 8.0
@export var gravity: float = 24.0
@export var jump_delay: float = 0.03
@export var coyote_time: float = 0.15
@export var jump_buffer_time: float = 0.12
@export var jump_cut_multiplier: float = 0.4
@export var terminal_fall_speed: float = 40.0

@export_group("Visuals")
@export var animated_sprite: AnimatedSprite3D

@export_group("Death & Respawn")
@export var death_y_threshold: float = -10.0
@export var death_freeze_duration: float = 0.6
@export var safe_ground_time: float = 0.3

var current_state: State = State.IDLE
var hidden_after_rotation: bool = false

# Components
var movement: PlayerMovement
var climb: PlayerClimb
var rip: PlayerRIP
var animator: PlayerAnimator
var ghost: PlayerGhost
var max_fall_speed: float = 0.0
var _occlusion_ray_query: PhysicsRayQueryParameters3D
var _occlusion_cache_frame: int = -1
var _occlusion_cache_pos: Vector3 = Vector3.INF
var _occlusion_cache_mask: int = -1
var _occlusion_cache_value: bool = false
var _occlusion_check_token: int = 0
var _occlusion_check_pending: bool = false

func _ready() -> void:
	add_to_group(&"player")

	if hyprcore == null:
		hyprcore = get_tree().get_first_node_in_group(&"hyprcore") as Hyprcore

	if hyprcore:
		hyprcore.rotation_finished.connect(_on_rotation_finished)
		hyprcore.rotation_started.connect(_clear_hidden_after_rotation)
	respawned.connect(_clear_hidden_after_rotation)

	if not animated_sprite:
		animated_sprite = find_child("AnimatedSprite3D", true, false) as AnimatedSprite3D

	# If no animator exists, try to find it or create it
	animator = find_child("PlayerAnimator", true, false) as PlayerAnimator
	if animator == null and animated_sprite != null:
		animator = PlayerAnimator.new()
		animator.name = "PlayerAnimator"
		animator.animated_sprite = animated_sprite
		add_child(animator)
	if animator:
		animator.reference_walk_speed = speed

	# If no movement component exists, try to find it or create it
	movement = find_child("PlayerMovement", true, false) as PlayerMovement
	if movement == null:
		movement = PlayerMovement.new()
		movement.name = "PlayerMovement"
		add_child(movement)
	climb = find_child("PlayerClimb", false, false) as PlayerClimb
	if climb == null:
		climb = PlayerClimb.new()
		climb.name = "PlayerClimb"
		add_child(climb)

	# If no RIP component exists, try to find it or create it
	rip = find_child("PlayerRIP", true, false) as PlayerRIP
	if rip == null:
		rip = PlayerRIP.new()
		rip.name = "PlayerRIP"
		add_child(rip)

	# If no Ghost component exists, try to find it or create it
	ghost = find_child("PlayerGhost", true, false) as PlayerGhost
	if ghost == null:
		ghost = PlayerGhost.new()
		ghost.name = "PlayerGhost"
		add_child(ghost)

	# Keep the collision box world-aligned: depth (thin axis) always faces the
	# camera, regardless of how the level is rotated underneath us.
	_align_to_world()
	_occlusion_ray_query = PhysicsRayQueryParameters3D.create(Vector3.ZERO, Vector3.ZERO, 1)
	_occlusion_ray_query.exclude = [get_rid()]

func _physics_process(delta: float) -> void:
	if rip.is_dead():
		return

	var h_dir: Vector3 = movement.get_screen_horizontal_dir()
	_update_state(h_dir)
	var was_on_floor: bool = is_on_floor()

	movement.update_coyote_time(delta)
	movement.update_jump_buffer(delta)

	var input_h: float = Input.get_axis(&"move_left", &"move_right")
	var did_jump: bool = false
	if current_state != State.CLIMBING and current_state != State.ROTATING and Input.is_action_just_pressed(&"move_up"):
		climb.grab()

	match current_state:
		State.ROTATING:
			movement.apply_friction(h_dir, delta)
		State.CLIMBING:
			if hyprcore != null and hyprcore.is_rotating:
				velocity = Vector3.ZERO
			else:
				# Try to grab if not already climbing
				if not climb.is_climbing:
					climb.grab()
				if climb.is_climbing:
					climb.update_climb_movement(delta)
				if not climb.is_climbing:
					# Lost contact or failed to grab — fall back to AIR physics
					current_state = State.AIR
					movement.apply_gravity(delta)
					movement.handle_horizontal_movement(h_dir, input_h, delta)
				else:
					# Check for jump off
					if Input.is_action_just_pressed(&"jump"):
						climb.release("jump")
						movement.jump_buffer_timer = 0.0
						movement.coyote_timer = 0.0
					# Check for drop down
					elif Input.is_action_just_pressed(&"climb_drop"):
						climb.release("drop")
						movement.jump_buffer_timer = 0.0
						movement.coyote_timer = 0.0
		_: # Ground states (IDLE, MOVING) and AIR
			movement.handle_horizontal_movement(h_dir, input_h, delta)
			movement.apply_gravity(delta)
			did_jump = movement.process_jump(delta)
			movement.handle_variable_jump()

	move_and_slide()
	if rip.check_death():
		return
	var is_on_floor_now: bool = is_on_floor()
	var just_landed: bool = not was_on_floor and is_on_floor_now

	if not is_on_floor_now:
		max_fall_speed = max(max_fall_speed, abs(min(velocity.y, 0.0)))

	rip.update_safe_position(is_on_floor_now, delta)

	var is_moving: bool = velocity.length_squared() > 0.01
	if climb.is_climbing:
		hidden_after_rotation = false
	if hyprcore and not hyprcore.is_rotating and not climb.is_climbing:
		if is_moving or just_landed or did_jump:
			hyprcore.snap_to_grid(self)
		if hidden_after_rotation and is_on_floor_now and not _occlusion_check_pending:
			if not is_occluded():
				if is_moving or just_landed:
					hyprcore.snap_forward_to_visible(self)
				hidden_after_rotation = false

	if animator:
		var h_vel: float = velocity.dot(h_dir)
		var anim_input_h: float = 0.0 if current_state == State.ROTATING else input_h
		animator.update_animation(h_vel, velocity.y, is_on_floor_now, anim_input_h, did_jump, just_landed, max_fall_speed, delta)

	if just_landed:
		max_fall_speed = 0.0

func _update_state(h_dir: Vector3) -> void:
	if current_state == State.DEAD:
		return

	if hyprcore and hyprcore.is_rotating:
		if climb and climb.is_climbing:
			velocity = Vector3.ZERO
			current_state = State.CLIMBING
		else:
			current_state = State.ROTATING
		return

	# Preserve CLIMBING state — don't overwrite it with AIR/MOVING/IDLE
	if current_state == State.CLIMBING:
		return

	if not is_on_floor():
		current_state = State.AIR
	else:
		var h_speed: float = abs(velocity.dot(h_dir))
		if h_speed > 0.1:
			current_state = State.MOVING
		else:
			current_state = State.IDLE

func _on_rotation_finished() -> void:
	_cancel_pending_occlusion_check()
	_invalidate_occlusion_cache()
	var was_climbing: bool = climb != null and climb.is_climbing
	# The level (our parent) just spun; cancel the inherited rotation so the
	# thin side of the collision box keeps facing the camera.
	_align_to_world()
	if movement:
		movement.update_cached_directions()
	if was_climbing:
		hidden_after_rotation = false
		climb.on_world_rotated()
	elif hyprcore:
		# assume_grounded: is_on_floor() is stale right after a rotation
		# (we haven't run a physics step at the new position yet), so we
		# force grounded depth priority to avoid floating onto the wrong plane.
		# NEAREST: FRONTMOST would pick the first valid front lane, which after a
		# quarter turn can be a floor edge away from the wall Cubic stood against.
		hyprcore.snap_to_grid(self, true, true, Hyprcore.DepthPriority.NEAREST)
		_evaluate_occlusion_after_physics_frame()

# The rotated GridMap colliders may not be synced in PhysicsServer3D yet, so a
# raycast right now could still see the pre-rotation layout. Stay hidden in the
# meantime (blocks safe-spot registration and the reveal snap) and evaluate after
# one physics step, like PlayerRIP._respawn does.
func _evaluate_occlusion_after_physics_frame() -> void:
	if not is_inside_tree():
		hidden_after_rotation = false
		return
	hidden_after_rotation = true
	_occlusion_check_pending = true
	var token: int = _occlusion_check_token
	await get_tree().physics_frame
	# A newer rotation/respawn owns the state now.
	if token != _occlusion_check_token:
		return
	_occlusion_check_pending = false
	# Dead or out of the tree: stay hidden; respawned/the reveal check clears it.
	if not is_inside_tree() or (rip != null and rip.is_dead()):
		return
	if climb != null and climb.is_climbing:
		hidden_after_rotation = false
		return
	_invalidate_occlusion_cache()
	hidden_after_rotation = is_occluded()

func is_occluded() -> bool:
	if not is_inside_tree():
		return false
	var core: Hyprcore = hyprcore if is_instance_valid(hyprcore) else null
	var ghost_comp: PlayerGhost = ghost if is_instance_valid(ghost) else null
	var aim_height: float = ghost_comp.aim_height if ghost_comp != null else 0.2
	var occluder_mask: int = ghost_comp.occluder_mask if ghost_comp != null else (core.collision_mask if core != null else 1)
	var frame: int = Engine.get_physics_frames()
	if frame == _occlusion_cache_frame and occluder_mask == _occlusion_cache_mask and global_position.is_equal_approx(_occlusion_cache_pos):
		return _occlusion_cache_value
	_occlusion_cache_frame = frame
	_occlusion_cache_pos = global_position
	_occlusion_cache_mask = occluder_mask
	_occlusion_cache_value = Hyprsnap.is_body_occluded(core, self, aim_height, occluder_mask, _occlusion_ray_query)
	return _occlusion_cache_value

func _invalidate_occlusion_cache() -> void:
	_occlusion_cache_frame = -1

func _cancel_pending_occlusion_check() -> void:
	_occlusion_check_token += 1
	_occlusion_check_pending = false

func _clear_hidden_after_rotation() -> void:
	_cancel_pending_occlusion_check()
	hidden_after_rotation = false
	_invalidate_occlusion_cache()

# Force the body upright/world-aligned. Position still follows the level (so Cubic
# arcs along with the spin), but the collider never rotates into the depth axis.
func _align_to_world() -> void:
	global_rotation = Vector3.ZERO

func is_touching_climbable_wall() -> bool:
	if hyprcore == null:
		return false
	var block_grid: BlockGridMap = hyprcore.get_block_grid_map()
	if block_grid == null:
		return false
	var wall_data: BlockData = block_grid.get_wall_block_data(self)
	return wall_data != null and wall_data.climbable
