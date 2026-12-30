class_name SunDepthCapture
extends Node3D

## Owns one SubViewport that captures the scene's depth from a sun-aligned
## orthographic camera. The camera looks along the sunlight direction, so its
## image plane is the light plane used by shadow comparison.
##
## The quad lives on a dedicated render layer that only this camera sees, so
## it cannot appear in the gameplay view or pollute other captures.
##
## A debug wireframe mirrors the capture camera's frustum so it can be checked
## against the scene without opening the SubViewport.
##
## Viewports are keyed by the floor body's position in the track's pool, not by
## its element index: the endless track's element index grows without bound while
## there are only [member TrackManager.pool_size] bodies (and viewports) alive.

## Emitted after `slot` has rendered a capture, so its texture holds depth rather
## than an uninitialised render target. Debug UI listens to this to stop showing
## a blank slot as white.
signal chunk_captured(slot: int)

const CAPTURE_SHADER: Shader = preload(
	"res://worlds/scrolling_track/biomes/rural/materials/shaders/sun_depth_capture.gdshader"
)
const CAPTURE_LAYER := 32
const CAPTURE_MASK := 1 << (CAPTURE_LAYER - 1)
## Debug wireframe is on its own layer so the sun camera cannot capture it,
## while the gameplay camera is told to see it.
const DEBUG_LAYER := 24
const DEBUG_MASK := 1 << (DEBUG_LAYER - 1)
const DEBUG_COLOR := Color(1.0, 0.8, 0.2, 0.85)
const DEBUG_ORIGIN_COLOR := Color(1.0, 0.15, 0.1)
const DEBUG_ORIGIN_RADIUS := 1.0
const DEBUG_EDGE_COUNT := 12
## Extra light-space metres around the segment AABB: covers tree height above
## the floor and shadow reach beyond the segment's seam.
const FIT_PADDING := 4.0
const SHADOW_CATCHER_MATERIAL: ShaderMaterial = preload("res://worlds/scrolling_track/biomes/common/materials/shadow_catcher.tres")

@export var tile_size: int = 256
@export var show_debug: bool = true
@export var debug_thickness: float = 2.0
#@export var viewport_container: VBoxContainer = null
## Sun the capture camera is aimed along. Must be assigned in the inspector;
## without it the capture is skipped and an error is reported.
@export var sun_light: DirectionalLight3D = null
@export var biome_director: BiomeDirector = null

var _quad: MeshInstance3D
var _debug_root: Node3D
var _debug_segments: Array[MeshInstance3D] = []
# var _center := Vector3.ZERO
# var _sun := Vector3.FORWARD
# var _basis := Basis.IDENTITY
const FAR: float = 128.0
const NEAR: float = 0.01
var _empty_environment: Environment = Environment.new()
var _empty_compositor: Compositor = Compositor.new()

var viewports: Array[SubViewport] = []
var cameras: Array[Camera3D] = []
## Pool slots whose viewport has rendered at least once. A [SubViewport] with
## [constant SubViewport.UPDATE_DISABLED] never allocates valid contents, and a
## never-rendered render target reads white, so consumers need to know whether a
## texture is real depth or an empty target.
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
	
	for i in biome_director.track.pool_size:
		var viewport: SubViewport = SubViewport.new()
		viewport.size = Vector2i(4*tile_size, tile_size)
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
		# All scene layers plus the capture quad's layer.
		#_camera.cull_mask = SCENE_LAYERS | CAPTURE_MASK
		cameras.append(sun_camera)

		var mesh_node: MeshInstance3D = MeshInstance3D.new()
		mesh_node.mesh = fullscreen_quad
		mesh_node.visibility_range_end = 2.0
		# mesh_node.visible = false
		
		add_child(viewport)
		viewport.add_child(sun_camera)
		sun_camera.add_child(mesh_node)
	
	# Has to be loaded earlier than `BiomeDirector`, because it fires _replenish event
	biome_director.chunk_visibility_changed.connect(_on_chunk_visibility_changed)
	
	
## Captures the floor of `body` into the viewport of the pool slot it occupies.
## The element index in the signal is deliberately ignored: on an endless track it
## grows past [member TrackManager.pool_size], while viewports and cameras exist
## once per pooled body. Indexing them by element index ran off the array as soon
## as the window advanced.
func _on_chunk_visibility_changed(_element_index: int, body: StaticBody3D, _revision: int, visible: bool) -> void:
	if not visible:
		return
	if biome_director == null or biome_director.track == null:
		return
	var slot := biome_director.track.pool_slot_of(body)
	if slot < 0 or slot >= viewports.size():
		return
	var current_viewport := viewports[slot]
	var current_camera := cameras[slot]
	var chunk_aabb: BiomeDirector.TransformAndAABB = BiomeDirector.get_chunk_transform_and_aabb(body)
	# _aim_parallel_to_sun(chunk_aabb.aabb, chunk_aabb.transform, current_camera, current_viewport, sun_light)
	aim_floor(footprint_of(biome_director.track._segment_for(_element_index)), body.global_transform, current_camera, current_viewport, sun_light, 20.0)
	current_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	# From here on the texture is a real depth map; before the first render it is
	# an empty target and reads white in a TextureRect.
	_captured[slot] = true
	chunk_captured.emit(slot)

	var shadow_material := shadow_pass_for(body)
	var sun_view_proj := get_sun_view_proj(current_camera)
	await RenderingServer.frame_post_draw
	if shadow_material != null:
		shadow_material.set_shader_parameter(&"sun_depth", current_viewport.get_texture())
		shadow_material.set_shader_parameter(&"sun_view_proj", sun_view_proj)

static func footprint_of(segment: TrackSegment) -> int:
	if not segment.is_turn():
		return Footprint.STRAIGHT
	return Footprint.TURN_RIGHT if segment.direction > 0 else Footprint.TURN_LEFT

## True once the viewport at `slot` has rendered. Consumers previewing the
## texture should show black until then instead of the empty target's white.
func has_capture(slot: int) -> bool:
	return _captured.has(slot)

## Builds a twelve-edge box that mirrors the capture camera's frustum. Each
## edge is a stretched unit box so the wire has actual thickness and stays
## visible from a distance. The whole rig sits on [constant DEBUG_LAYER].
func _build_debug_wire(_camera: Camera3D) -> void:
	_debug_root = Node3D.new()
	_debug_root.name = "DebugFrustum"
	# Positioned from the capture camera, never from this node.
	_debug_root.top_level = true
	_debug_root.visible = true
	_camera.add_child(_debug_root)

	var edge_mesh := BoxMesh.new()
	edge_mesh.size = Vector3.ONE

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = DEBUG_COLOR
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Debug overlay: show the frustum even through terrain.
	edge_mesh.material = material

	for i in DEBUG_EDGE_COUNT:
		var segment := MeshInstance3D.new()
		segment.name = "Edge%d" % i
		segment.mesh = edge_mesh
		# segment.layers = DEBUG_MASK
		segment.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		segment.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		_debug_root.add_child(segment)
		_debug_segments.append(segment)

	#_layout_debug_wire()
	_build_debug_origin()


## Marks the capture camera's origin with a small red sphere. The rig follows
## the camera transform, so the sphere sits exactly on the camera's position.
func _build_debug_origin() -> void:
	var sphere := SphereMesh.new()
	sphere.radius = DEBUG_ORIGIN_RADIUS
	sphere.height = DEBUG_ORIGIN_RADIUS * 2.0
	sphere.radial_segments = 12
	sphere.rings = 6

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = DEBUG_ORIGIN_COLOR
	material.no_depth_test = true
	sphere.material = material

	var marker := MeshInstance3D.new()
	marker.name = "Origin"
	marker.mesh = sphere
	marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	marker.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_debug_root.add_child(marker)


## Lays the edges out in camera-local space: the near and far planes sit at
## -near and -far, both spanning the orthographic image rectangle.
func _layout_debug_wire(_camera: Camera3D, _viewport: Viewport) -> void:
	var half_size := _frustum_half_size(_camera, _viewport)
	var x := half_size.x
	var y := half_size.y
	var near_z := -NEAR
	var far_z := -FAR
	var corners := PackedVector3Array([
		Vector3(-x, -y, near_z), Vector3(x, -y, near_z),
		Vector3(x, y, near_z), Vector3(-x, y, near_z),
		Vector3(-x, -y, far_z), Vector3(x, -y, far_z),
		Vector3(x, y, far_z), Vector3(-x, y, far_z),
	])
	var edges: Array[Vector2i] = [
		Vector2i(0, 1), Vector2i(1, 2), Vector2i(2, 3), Vector2i(3, 0),
		Vector2i(4, 5), Vector2i(5, 6), Vector2i(6, 7), Vector2i(7, 4),
		Vector2i(0, 4), Vector2i(1, 5), Vector2i(2, 6), Vector2i(3, 7),
	]
	for i in _debug_segments.size():
		var edge := edges[i]
		_set_debug_edge(i, corners[edge.x], corners[edge.y])


## Half-size of the image plane. `_camera.size` is the vertical extent unless
## the camera is configured to keep its width instead.
func _frustum_half_size(_camera: Camera3D, _viewport: Viewport) -> Vector2:
	var half := _camera.size * 0.5
	var aspect := float(_viewport.size.x) / float(_viewport.size.y)
	if _camera.keep_aspect == Camera3D.KEEP_WIDTH:
		return Vector2(half, half / aspect)
	return Vector2(half * aspect, half)


func _set_debug_edge(index: int, from: Vector3, to: Vector3) -> void:
	var axis := to - from
	var length := axis.length()
	var edge_basis: Basis
	if not is_zero_approx(axis.x):
		edge_basis = Basis.from_scale(Vector3(length, debug_thickness, debug_thickness))
	elif not is_zero_approx(axis.y):
		edge_basis = Basis.from_scale(Vector3(debug_thickness, length, debug_thickness))
	else:
		edge_basis = Basis.from_scale(Vector3(debug_thickness, debug_thickness, length))
	_debug_segments[index].transform = Transform3D(edge_basis, (from + to) * 0.5)


## Matches the wire to the camera and makes sure the gameplay camera renders
## its layer (the sun camera never does).
func _update_debug_wire(_camera: Camera3D) -> void:
	if _debug_root == null:
		return
	_debug_root.global_transform = _camera.global_transform
	_debug_root.visible = show_debug
	if not show_debug:
		return
	var view_camera := get_viewport().get_camera_3d()
	if view_camera != null and (view_camera.cull_mask & DEBUG_MASK) == 0:
		view_camera.cull_mask |= DEBUG_MASK


## Aims the viewport camera parallel to the scene's directional light and fits
## its orthographic frustum around `aabb` in light space. Using the AABB's eight
## corners instead of a fixed half extent keeps every texel on the segment and
## its scenery, which is the cheapest way to raise shadow-map density.
##
## `aabb` is the floor mesh's local AABB and `xform` its world transform. Fitting
## the local box and only adding `xform.origin` loses the body's rotation, and a
## turn is rotated by its accumulated heading: on a 100 m segment a 5 degree turn
## already moves the far corner several metres, more than [constant FIT_PADDING],
## so part of the real mesh crossed the near plane and saturated the depth map.
## Multiplying by the full transform first keeps the fitted box around the real
## geometry. The box is padded by [constant FIT_PADDING] to make room for casters
## standing on the floor and for shadows reaching past its edge.
static func _aim_parallel_to_sun(aabb: AABB, xform: Transform3D, _camera: Camera3D, _viewport: Viewport, _sun_node: DirectionalLight3D) -> void:
	var _sun: Vector3 = -_sun_node.global_transform.basis.z.normalized()
	var light_basis := _sun_node.global_transform.basis.orthonormalized()
	# The AABB is authored in the floor mesh's frame; the fit has to happen in
	# world space, rotation and all. The corners are transformed individually
	# rather than fitting `xform * aabb` so a rotated turn keeps its tight fit
	# instead of the wider axis-aligned box that encloses it.
	var center := xform * aabb.get_center()
	var corners := _world_corners(aabb, xform)
	# AABB is a hexagon, and the smallest enclosing rectangle has one edge along
	# one of the three projected world axes. Try those three rolls.
	var right := _best_roll_right(corners, center, light_basis.x, light_basis.y)
	# Camera looks along -Z = sun, so basis.z = -sun. For a right-handed basis
	# y = z x x = (-sun) x right = right x sun. Using sun x right here mirrors
	# the camera and shifts the fitted rectangle toward the top of the tile.
	var up := right.cross(_sun).normalized()
	var basis: Basis = Basis(right, up, -_sun)
	var min_xy := Vector2(INF, INF)
	var max_xy := Vector2(-INF, -INF)
	var min_depth := INF
	var max_depth := -INF
	for corner: Vector3 in corners:
		var offset := corner - center
		var xy := Vector2(offset.dot(right), offset.dot(up))
		var depth := offset.dot(_sun)
		min_xy = min_xy.min(xy)
		max_xy = max_xy.max(xy)
		min_depth = minf(min_depth, depth)
		max_depth = maxf(max_depth, depth)

	var pad := FIT_PADDING
	var center_xy := (min_xy + max_xy) * 0.5
	var half_x := (max_xy.x - min_xy.x) * 0.5 + pad
	var half_y := (max_xy.y - min_xy.y) * 0.5 + pad
	var fitted_center: Vector3 = center + right * center_xy.x + up * center_xy.y

	var origin_depth := min_depth - pad
	var origin: Vector3 = fitted_center + _sun * origin_depth
	var far = max_depth - min_depth + pad * 2.0
	var aspect := float(_viewport.size.x) / float(_viewport.size.y)
	# keep_aspect == KEEP_HEIGHT: size is vertical, horizontal is size * aspect.
	var size := maxf(half_y * 2.0, half_x * 2.0 / aspect)
	_camera.set_orthogonal(size, maxf(NEAR, 0.001), far)
	_camera.global_transform = Transform3D(basis, origin)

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


## Returns the in-plane axis that yields the smallest area bounding rectangle
## when the corners are projected around the sun. The projection is a hexagon
## whose edges come from the three world axes, so one of those three directions
## is always the optimal roll.
static func _best_roll_right(
	corners: Array, center: Vector3, base_right: Vector3, base_up: Vector3
) -> Vector3:
	var best_right := base_right
	var best_area := INF
	for axis: Vector3 in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
		var angle := atan2(axis.dot(base_up), axis.dot(base_right))
		var sine := sin(angle)
		var cosine := cos(angle)
		var right := base_right * cosine + base_up * sine
		var up := base_up * cosine - base_right * sine
		var low := Vector2(INF, INF)
		var high := Vector2(-INF, -INF)
		for corner: Vector3 in corners:
			var offset := corner - center
			var xy := Vector2(offset.dot(right), offset.dot(up))
			low = low.min(xy)
			high = high.max(xy)
		var area := (high.x - low.x) * (high.y - low.y)
		if area < best_area:
			best_area = area
			best_right = right
	return best_right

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


static func _world_corners(aabb: AABB, xform: Transform3D) -> Array:
	var corners := []
	for i in 8:
		corners.append(xform * aabb.get_endpoint(i))
	return corners

func get_sun_view_proj(_camera: Camera3D) -> Projection:
	var view := Projection(_camera.global_transform.affine_inverse())
	return _camera.get_camera_projection() * view


## The captured depth texture. Remains valid until the next capture or free.
func get_texture(_viewport: Viewport) -> Texture2D:
	if _viewport == null:
		return null
	return _viewport.get_texture()
