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

@export var tile_size: int = 256
@export var near: float = 0.01
@export var show_debug: bool = true
@export var debug_thickness: float = 2.0
@export var viewport_container: VBoxContainer = null
## Sun the capture camera is aimed along. Must be assigned in the inspector;
## without it the capture is skipped and an error is reported.
@export var sun_light: DirectionalLight3D = null
@export var biome_director: BiomeDirector = null

# var _viewport: SubViewport
# var _camera: Camera3D
var _quad: MeshInstance3D
var _debug_root: Node3D
var _debug_segments: Array[MeshInstance3D] = []
# var _center := Vector3.ZERO
var _sun := Vector3.FORWARD
# var _basis := Basis.IDENTITY
var _far: float = 128.0


func _ready() -> void:
	# Has to be loaded earlier that `BiomeDirector`, because it fires _replenish event
	biome_director.floor_decorated.connect(_on_floor_decorated)
	
	
func _on_floor_decorated(element_index: int, body: StaticBody3D) -> void:
	if element_index > 2:
		return
	var _viewport = SubViewport.new()
	_viewport.name = "SunDepthViewport@" + str(element_index)
	_viewport.size = Vector2i(4*tile_size, tile_size)
	_viewport.use_hdr_2d = true
	# One-shot render; re-arm with UPDATE_ONCE when the capture must refresh.
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(_viewport)

	var _camera = Camera3D.new()
	_camera.name = "SunCamera"
	_camera.environment = Environment.new()
	_camera.environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_camera.compositor = Compositor.new()
	# All scene layers plus the capture quad's layer.
	#_camera.cull_mask = SCENE_LAYERS | CAPTURE_MASK
	_viewport.add_child(_camera)

	#_build_debug_wire(_camera)
	var chunk_aabb = biome_director.get_chunk_transform_and_aabb(body)
	_aim_parallel_to_sun(chunk_aabb.aabb, chunk_aabb.transform, _camera, _viewport)
	biome_director.connect_shadow_cache(body, _viewport.get_texture(), get_sun_view_proj(_camera))

	var material := ShaderMaterial.new()
	material.shader = CAPTURE_SHADER
	var fullscreen_quad: QuadMesh = QuadMesh.new()
	fullscreen_quad.material = material
	var mesh_node: MeshInstance3D = MeshInstance3D.new()
	mesh_node.mesh = fullscreen_quad
	_camera.add_child(mesh_node)

	if element_index < 3:
		var texture_rect := viewport_container.get_node("TextureRect%d" % (element_index + 1))
		texture_rect.texture = _viewport.get_texture()
	# (viewport_container as TextureRect).texture = get_texture()
	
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
	var near_z := -near
	var far_z := -_far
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
## `aabb` must be in world space. It is padded by [constant FIT_PADDING] to make
## room for casters standing on the floor and for shadows reaching past its edge.
func _aim_parallel_to_sun(aabb: AABB, _transform: Transform3D, _camera: Camera3D, _viewport: Viewport) -> void:
	var light := sun_light
	if light == null:
		push_error("Unable to find the main light.")
		return
	_sun = -light.global_transform.basis.z.normalized()
	var light_basis := light.global_transform.basis.orthonormalized()
	# The light's roll is arbitrary. Around the sun axis, the projection of an
	# AABB is a hexagon, and the smallest enclosing rectangle has one edge along
	# one of the three projected world axes. Try those three rolls.
	var right := _best_roll_right(aabb, light_basis.x, light_basis.y)
	# Camera looks along -Z = sun, so basis.z = -sun. For a right-handed basis
	# y = z x x = (-sun) x right = right x sun. Using sun x right here mirrors
	# the camera and shifts the fitted rectangle toward the top of the tile.
	var up := right.cross(_sun).normalized()
	var _basis: Basis = Basis(right, up, -_sun)
	var min_xy := Vector2(INF, INF)
	var max_xy := Vector2(-INF, -INF)
	var min_depth := INF
	var max_depth := -INF
	for corner: Vector3 in _aabb_corners(aabb):
		var offset := corner - aabb.get_center()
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
	var _center: Vector3 = aabb.get_center() + right * center_xy.x + up * center_xy.y

	var origin_depth := min_depth - pad
	var origin: Vector3 = _center + _sun * origin_depth
	_far = max_depth - min_depth + pad * 2.0
	var aspect := float(_viewport.size.x) / float(_viewport.size.y)
	# keep_aspect == KEEP_HEIGHT: size is vertical, horizontal is size * aspect.
	var size := maxf(half_y * 2.0, half_x * 2.0 / aspect)
	_camera.set_orthogonal(size, maxf(near, 0.001), _far)
	_camera.global_transform = Transform3D(_basis, origin)
	_camera.global_transform.origin += _transform.origin
	#_layout_debug_wire()
	#_update_debug_wire()


## Returns the in-plane axis that yields the smallest area bounding rectangle
## when the AABB corners are projected around the sun. The projection is a
## hexagon whose edges come from the three world axes, so one of those three
## directions is always the optimal roll.
static func _best_roll_right(
	aabb: AABB, base_right: Vector3, base_up: Vector3
) -> Vector3:
	var corners := _aabb_corners(aabb)
	var center := aabb.get_center()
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


static func _aabb_corners(aabb: AABB) -> Array:
	return range(8).map(func(x): return aabb.get_endpoint(x))

func get_sun_view_proj(_camera: Camera3D) -> Projection:
	var view := Projection(_camera.global_transform.affine_inverse())
	return _camera.get_camera_projection() * view


## The captured depth texture. Remains valid until the next capture or free.
func get_texture(_viewport: Viewport) -> Texture2D:
	if _viewport == null:
		return null
	return _viewport.get_texture()
