@tool
extends CharacterBody3D
class_name NPCController

## Non-player counterpart to ThirdPersonController. Keeps the character setup
## (mesh from PlayerData, spring bones, animation tree, face morphs) but has no
## input handling, no movement and no camera. Put it on a character prefab with
## an idle-driven AnimationTree and the character simply stands in place.

@export var player_data: PlayerData:
	set(value):
		player_data = value
		_update_character_mesh()

@onready var skeleton: Node3D = get_node_or_null("Skeleton3D")
@onready var animation_tree: AnimationTree = get_node_or_null("AnimationTree")
@onready var morph_controller: MorphController = get_node_or_null("MorphController")

# Animation trees copied from the player prefab still test `is_sprinting`.
# It never changes here, and `velocity` stays at zero because nothing calls
# move_and_slide(), so those trees settle on their idle state.
var is_sprinting: bool = false

func _ready() -> void:
	_update_character_mesh()

func _update_character_mesh() -> void:
	if not player_data or not player_data.character:
		return
	var old: Node3D = get_node_or_null("Skeleton3D")
	if not old:
		return
	for child in old.get_children():
		if child is MeshInstance3D:
			old.remove_child(child)
			child.queue_free()
	var new_mesh: Node3D = player_data.character.instantiate()
	old.replace_by(new_mesh)
	old.queue_free()
	skeleton = new_mesh

	if player_data.spring_bone_settings:
		for child in skeleton.get_children():
			if child is SpringBoneSimulator3D:
				player_data.spring_bone_settings.apply_to(child)
				break
	if animation_tree:
		animation_tree.set_active(false)
		animation_tree.set_active(true)
	if morph_controller:
		morph_controller.wake()
