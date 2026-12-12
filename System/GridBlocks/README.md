# GridBlocks: Block Data for the GridMap

GridBlocks is the data layer under the level `GridMap`. It answers one question for the rest of the game: **"what kind of block is in this cell, and what does it do?"** Hyprcore, the player, and the tests all read block properties through here instead of hardcoding them.

> **Files:**
> - **`BlockGridMap.gd`** (`class_name BlockGridMap`, extends `GridMap`) — the grid itself, with per-cell block lookups.
> - **`BlockData.gd`** (`class_name BlockData`, extends `Resource`) — one block type's properties.
> - **`BlockCatalog.gd`** (`class_name BlockCatalog`, extends `Resource`) — a list of `BlockData` resources.

## Core Concepts

### 1. `BlockData` (One Block Type)
A resource describing a single kind of block. Create one per block type in your `BlockCatalog`.

**Info:**
- `block_name` — must match an item name in the `MeshLibrary`, or the block is skipped with a warning.
- `type` — `BLOCK` (terrain/platforms, provides ground support by default), `OBJECT` (classification only), `DECORATION` (visual only, no ground support by default), `SOMETHING` (special classification, no ground support by default).
- `blockpack` — the blockpack this block belongs to; used for organization and filtering in the editor.

**Properties:**
- `solid` (default: `true`)
- `ground_support` — `AUTO` (snap target iff `type == BLOCK`), `ALWAYS` (always a snap target), `NEVER` (never a snap target).
- `visible_from` — `ALL`, `FRONT`, `LEFT`, `RIGHT`, `BACK`, `NONE`. Which sides the block is visible from.
- `slippery` (0.0–1.0, default: 0.0) — scales the player's friction on this floor (`1.0 - slippery`).
- `climbable` (default: `false`) — Cubic can grab and climb this block.
- `breakable` (default: `false`) — reserved for future use; nothing reads it yet.
- `deadly` (default: `false`) — touching it kills Cubic.
- `safe_spawnable` (default: `true`) — whether Cubic may respawn on this block.

**Helpers:**
| Method | Returns | Description |
| :--- | :--- | :--- |
| `is_snap_target()` | `bool` | Whether this block can be a Hyprsnap depth lane (see `ground_support`). |
| `is_safe_floor()` | `bool` | `is_snap_target()` and not `deadly`. |
| `is_safe_spawn()` | `bool` | `safe_spawnable` and not `deadly`. |

### 2. `BlockCatalog` (The List)
A resource holding an `Array[BlockData]`. Assign it to a `BlockGridMap` and the grid builds a lookup from `MeshLibrary` item id → `BlockData` on `_ready()`, matching by `block_name`. A `BlockData` whose name isn't in the `MeshLibrary` is skipped with a warning.

### 3. `BlockGridMap` (The Grid)
A `GridMap` that knows about its blocks. Assign a `block_catalog` in the Inspector.

**Per-cell overrides:** `cell_overide` (`Dictionary[Vector3i, BlockData]`) lets a level override the block data of specific cells. (Yes, the export is spelled `cell_overide` in the code — that's the actual property name.)

**Defaults worth knowing:** a cell whose item has no `BlockData` is treated as a snap target and a safe floor (`data == null` counts as `true`). In other words, plain `GridMap` cells behave like normal solid ground unless a `BlockData` says otherwise.

## Public API

| Method | Returns | Description |
| :--- | :--- | :--- |
| `get_cell_data(cell)` | `BlockData` | The `BlockData` for a cell (`null` for empty cells or items without data). Honors `cell_overide` — an override is returned even for an otherwise empty cell. |
| `get_cell_data_from_global(world_position)` | `BlockData` | Same, from a 3D world position (e.g. a collision point). |
| `is_cell_snap_target(cell)` | `bool` | Whether an occupied cell can be a Hyprsnap lane. |
| `is_cell_safe_floor(cell)` | `bool` | Whether an occupied cell can be a safe floor. |
| `is_cell_safe_spawn(cell)` | `bool` | Whether an occupied cell can be used as a respawn floor. Orthogonal to snap target: a safe-spawn cell is not necessarily a standable snap lane. |
| `is_cell_of_type(cell, type)` | `bool` | Whether the cell's `BlockData` matches a `BlockData.blocktype`. |
| `is_cell_solid(cell)` | `bool` | Whether the cell's data says `solid`. |
| `is_cell_climbable(cell)` | `bool` | Whether the cell's data says `climbable`. |
| `is_cell_deadly(cell)` | `bool` | Whether the cell's data says `deadly`. |
| `get_collision_cell(col)` | `Vector3i` | The cell hit by a `KinematicCollision3D` (nudged into the block along `-normal` by 0.1), or `INVALID_CELL` when the collider isn't this grid. |
| `get_collision_block_data(col)` | `BlockData` | The `BlockData` for the cell hit by a `KinematicCollision3D`. |
| `get_floor_block_data(body)` | `BlockData` | The `BlockData` for the floor block beneath a `CharacterBody3D` (from slide collisions, or the cell 0.6 below as a fallback). |
| `get_wall_block_data(body)` | `BlockData` | The `BlockData` for a wall block touched by a `CharacterBody3D`. |
| `is_touching_deadly(body)` | `bool` | Whether the body is colliding with or standing on any deadly block. |

## Who Uses It

| System | What it reads |
| :--- | :--- |
| `Hyprsnap` | `is_cell_snap_target` — only snap-target cells become depth lanes. |
| `Hyprcore` | `get_block_grid_map()` exposes the `BlockGridMap` to the rest of the game. |
| `PlayerRIP` | `is_touching_deadly` for death checks; `get_cell_data` + `BlockData.is_safe_floor()` / `is_safe_spawn()` for safe respawn spots. |
| `PlayerMovement` | `get_floor_block_data` — the floor's `slippery` value scales friction. |
| `PlayerClimb` | `is_cell_climbable` / `get_wall_block_data` / `get_collision_block_data` — grabbing and staying attached to climbable walls. |
| `Player` | `is_touching_climbable_wall()` — whether a climbable wall is right there. |

## Usage

### Setup
1. Create a `BlockCatalog` resource and fill it with `BlockData` entries. Each `block_name` must match an item in your `MeshLibrary`.
2. Change your level's `GridMap` node to a `BlockGridMap` (or add one) and assign the catalog in the Inspector.
3. Optionally, set per-cell overrides in `cell_overide` for one-off cells that should behave differently from their block type.

### Code Examples

**Reading the block under Cubic:**
```gdscript
var grid = hyprcore.get_block_grid_map()
var floor_data = grid.get_floor_block_data(player)
if floor_data != null and floor_data.deadly:
    print("Standing on something deadly!")
```

**Checking a cell by position:**
```gdscript
var data = grid.get_cell_data_from_global(some_global_position)
if data != null and data.climbable:
    print("That wall can be climbed.")
```

**Overriding a single cell in a level script:**
```gdscript
grid.cell_overide[Vector3i(3, 0, 2)] = my_custom_block_data
```

## Tests
`tests/test_block_grid_map.gd` covers the lookups. Climbing and respawn behavior on top of it is covered by `tests/climb_rotation_regression.gd`, `tests/climb_transition_regression.gd`, and `tests/test_respawn_floor.gd`.

## Internal Notes
- **Lookup Key:** The internal `_data_by_id` dictionary is keyed by `MeshLibrary` item id, not by cell — the catalog is resolved once in `_build_lookup()` at `_ready()`.
- **Override Priority:** `cell_overide` wins over the catalog lookup everywhere, including the occupied-cell helpers (`is_cell_snap_target`, `is_cell_safe_floor`).
- **`INVALID_CELL`:** `Vector3i(2147483647, 2147483647, 2147483647)` is the sentinel for "no cell". Every public method treats it as "no data".
- **`breakable` and `visible_from` are unused by gameplay code right now** — `breakable` is reserved for a future system, and `visible_from` is data-only for now.

---
