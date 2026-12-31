class_name SunDepthCapture
extends Node3D

## Owns one [SubViewport] per track pool slot, each with a sun-aligned
## orthographic camera that captures the scene's depth moments. The camera looks
## along the sunlight direction, so its image plane is the light plane used by
## shadow comparison.
##
## Each capture renders a fullscreen quad inside its own [SubViewport] that turns
## the depth buffer into variance shadow map moments for the floor's shadow pass.
##
## Viewports are keyed by the floor body's position in the track's pool, not by
## its element index: the endless track's element index grows without bound while
## there are only [member TrackManager.pool_size] bodies (and viewports) alive.

## Emitted after `slot` has rendered a capture, so its texture holds depth
## moments rather than an uninitialised render target. Debug UI listens to this
## to stop showing a blank slot as white.
signal chunk_captured(slot: int)

const CAPTURE_SHADER: Shader = preload(
	"res://worlds/scrolling_track/biomes/rural/materials/shaders/sun_depth_capture.gdshader"
)
## Extra light-space metres around the segment footprint: covers shadows
## reaching past the segment's edge.
const FIT_PADDING := 4.0
## Conservative upper bound for scenery height above a track segment's floor.
const SHADOW_CASTER_HEIGHT := 20.0
const SHADOW_CATCHER_MATERIAL: ShaderMaterial = preload(
	"res://worlds/scrolling_track/biomes/common/materials/shadow_catcher.tres"
)

@export var tile_size: int = 256
## Sun the capture camera is aimed along. Must be assigned in the inspector;
## without it the capture is skipped and an error is reported.
@export var sun_light: DirectionalLight3D = null
@export var biome_director: BiomeDirector = null

const NEAR: float = 0.01
var _empty_environment: Environment = Environment.new()
var _empty_compositor: Compositor = Compositor.new()

var viewports: Array[SubViewport] = []
var cameras: Array[Camera3D] = []
## Pool slots whose viewport has rendered at least once. A [SubViewport] with
## [constant SubViewport.UPDATE_DISABLED] never allocates valid contents, and a
## never-rendered render target reads white, so consumers need to know whether a
## texture holds real moments or is an empty target.
var _captured: Dictionary = {}
var _shadow_passes: Array[ShaderMaterial] = []


func _ready() -> void:
	var material := ShaderMaterial.new()
	material.shader = CAPTURE_SHADER
	var fullscreen_quad: QuadMesh = QuadMesh.new()
	fullscreen_quad.material = material
	
	_empty_environment.resource_name = "Empty environment for shadow capture"
	_empty_environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_empty_compositor.resource_name = "Empty compositor for shadow capture"
	
	for _slot in biome_director.track.pool_size:
		var viewport: SubViewport = SubViewport.new()
		viewport.size = Vector2i(3*tile_size, tile_size)
		viewport.use_hdr_2d = true
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		viewports.append(viewport)

		var sun_camera: Camera3D = Camera3D.new()
		sun_camera.name = "SunCamera"
		# Each capture teleports this camera to a new chunk; it never moves
		# continuously. With physics interpolation on (the project setting), a
		# freshly created camera's first render interpolates from its identity
		# transform, so the first capture comes out as if taken from the world
		# origin. A second payload is only correct because by then the previous
		# transform has caught up. The capture needs the exact aimed transform.
		sun_camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		sun_camera.environment = _empty_environment
		sun_camera.compositor = _empty_compositor
		cameras.append(sun_camera)

		var mesh_node: MeshInstance3D = MeshInstance3D.new()
		mesh_node.mesh = fullscreen_quad
		mesh_node.visibility_range_end = 2.0

		add_child(viewport)
		viewport.add_child(sun_camera)
		sun_camera.add_child(mesh_node)
	
	# Has to be loaded earlier than `BiomeDirector`, because it fires _replenish event
	biome_director.chunk_visibility_changed.connect(_on_chunk_visibility_changed)
	
	
## Captures the floor of `body` into the viewport of the pool slot it occupies.
## The element index chooses the segment footprint; viewports, cameras and shadow
## passes are keyed by pool slot because on an endless track the element index
## grows past [member TrackManager.pool_size] while only the pooled bodies exist.
func _on_chunk_visibility_changed(element_index: int, body: StaticBody3D, visible: bool) -> void:
	if not visible:
		return
	if biome_director == null or biome_director.track == null:
		return
	var slot := biome_director.track.pool_slot_of(body)
	if slot < 0 or slot >= viewports.size():
		return
	var current_viewport := viewports[slot]
	var current_camera := cameras[slot]
	aim_floor(
		footprint_of(biome_director.track._segment_for(element_index)),
		body.global_transform,
		current_camera,
		current_viewport,
		sun_light,
		SHADOW_CASTER_HEIGHT,
	)
	current_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	# From here on the texture holds valid moments; before the first render it is
	# an empty target and reads white in a TextureRect.
	_captured[slot] = true
	chunk_captured.emit(slot)

	var shadow_material := shadow_pass_for(body)
	var sun_view_proj := get_sun_view_proj(current_camera)
	await RenderingServer.frame_post_draw
	if shadow_material != null:
		shadow_material.set_shader_parameter(&"sun_moments", current_viewport.get_texture())
		shadow_material.set_shader_parameter(&"sun_view_proj", sun_view_proj)

static func footprint_of(segment: TrackSegment) -> int:
	if not segment.is_turn():
		return Footprint.STRAIGHT
	return Footprint.TURN_RIGHT if segment.direction > 0 else Footprint.TURN_LEFT

## True once the viewport at `slot` has rendered. Consumers previewing the
## texture should show black until then instead of the empty target's white.
func has_capture(slot: int) -> bool:
	return _captured.has(slot)

enum Footprint {
	STRAIGHT,
	TURN_LEFT,
	TURN_RIGHT,
}

# (center_x, center_z, half_x, half_z) in segment-local XZ.
# Right turn is the mirrored left-turn AABB, so its center_x flips sign.
const FOOTPRINTS: Array[Vector4] = [
	Vector4(0.0, -50.0, 100.0, 50.0),
	Vector4(-2.0928955, -56.651558, 102.0928955, 56.651558),
	Vector4(2.0928955, -56.651558, 102.0928955, 56.651558),
	]


static func aim_floor(
		footprint_index: int,
		body_xform: Transform3D,
		camera: Camera3D,
		viewport: Viewport,
		sun_node: DirectionalLight3D,
		caster_height: float = 0.0,
		) -> void:
	var fp: Vector4 = FOOTPRINTS[footprint_index]
	var sun := -sun_node.global_transform.basis.z.normalized()

	# Use the body transform (no right-turn mirror scale).
	var u := (body_xform.basis.x * Vector3(1.0, 0.0, 1.0)).normalized()
	var v := (body_xform.basis.z * Vector3(1.0, 0.0, 1.0)).normalized()

	var half_height := caster_height * 0.5
	var center := (
			body_xform.origin
			+ u * fp.x
			+ v * fp.y
			+ Vector3.UP * half_height
	)

	# Roll: keep the track-width axis along the 2048 px texture width.
	var right := (u - sun * u.dot(sun)).normalized()
	var up := right.cross(sun).normalized()
	var aspect := float(viewport.size.x) / float(viewport.size.y)

	var half_w := fp.z * absf(u.dot(right)) + fp.w * absf(v.dot(right))
	var half_h := fp.z * absf(u.dot(up)) + fp.w * absf(v.dot(up))
	var depth_half := fp.z * absf(u.dot(sun)) + fp.w * absf(v.dot(sun))

	if half_height > 0.0:
		var y := Vector3.UP
		half_w += half_height * absf(y.dot(right))
		half_h += half_height * absf(y.dot(up))
		depth_half += half_height * absf(y.dot(sun))

	var pad := FIT_PADDING
	var size := maxf(2.0 * (half_h + pad), 2.0 * (half_w + pad) / aspect)
	var origin := center - sun * (depth_half + pad)

	camera.set_orthogonal(size, maxf(NEAR, 0.001), 2.0 * (depth_half + pad))
	camera.global_transform = Transform3D(Basis(right, up, -sun), origin)


func shadow_pass_for(body: StaticBody3D) -> ShaderMaterial:
	if biome_director == null or biome_director.track == null:
		return null
	var slot := biome_director.track.pool_slot_of(body)
	if slot < 0:
		return null
	while _shadow_passes.size() <= slot:
		_shadow_passes.append(null)
	if _shadow_passes[slot] == null:
		_shadow_passes[slot] = SHADOW_CATCHER_MATERIAL.duplicate() as ShaderMaterial
	return _shadow_passes[slot]


func get_sun_view_proj(_camera: Camera3D) -> Projection:
	var view := Projection(_camera.global_transform.affine_inverse())
	return _camera.get_camera_projection() * view
